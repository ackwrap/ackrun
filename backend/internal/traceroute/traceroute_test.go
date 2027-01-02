package traceroute

import (
	"context"
	"encoding/binary"
	"net"
	"net/http"
	"net/http/httptest"
	"runtime"
	"testing"
	"time"

	"golang.org/x/net/icmp"
	"golang.org/x/net/ipv4"
	"golang.org/x/net/ipv6"
)

func TestNormalizedOptionsUsesDefaults(t *testing.T) {
	options := normalizedOptions(Options{})
	if options.Queries != DefaultQueries || options.MaxHops != DefaultMaxHops {
		t.Fatalf("unexpected count defaults: %+v", options)
	}
	if options.Timeout != DefaultTimeout || options.RDNSTimeout != DefaultRDNSTimeout {
		t.Fatalf("unexpected timeout defaults: %+v", options)
	}
	if options.GeoProvider != DefaultGeoProvider {
		t.Fatalf("unexpected Geo provider default: %+v", options)
	}
}

func TestNormalizedOptionsKeepsValues(t *testing.T) {
	options := normalizedOptions(Options{
		Queries:       1,
		MaxHops:       8,
		Timeout:       2 * time.Second,
		ProbeInterval: 10 * time.Millisecond,
		TTLInterval:   20 * time.Millisecond,
		RDNSTimeout:   30 * time.Millisecond,
	})
	if options.Queries != 1 || options.MaxHops != 8 || options.Timeout != 2*time.Second {
		t.Fatalf("options were replaced: %+v", options)
	}
}

func TestEmbeddedIPv4EchoSequence(t *testing.T) {
	destination := net.ParseIP("203.0.113.10").To4()
	packet := make([]byte, 28)
	packet[0] = 0x45
	packet[9] = 1
	copy(packet[16:20], destination)
	packet[20] = byte(8)
	binary.BigEndian.PutUint16(packet[24:26], 4321)
	binary.BigEndian.PutUint16(packet[26:28], 77)

	seq, ok := embeddedEchoSequence(packet, true, destination, 4321)
	if !ok || seq != 77 {
		t.Fatalf("unexpected embedded echo result: seq=%d ok=%v", seq, ok)
	}
}

func TestCanonicalIP(t *testing.T) {
	if got := canonicalIP(net.ParseIP("192.0.2.1")); len(got) != net.IPv4len {
		t.Fatalf("expected canonical IPv4, got %v", got)
	}
	if got := canonicalIP(net.ParseIP("2001:db8::1")); len(got) != net.IPv6len {
		t.Fatalf("expected canonical IPv6, got %v", got)
	}
}

func TestResolveTargetIPDoesNotNeedDNS(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	ip, err := ResolveTarget(ctx, "203.0.113.7")
	if err != nil || ip.String() != "203.0.113.7" {
		t.Fatalf("ResolveTarget() = %v, %v", ip, err)
	}
}

func TestResolveTargetWithAliDoH(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		if request.URL.Query().Get("name") != "node.example" || request.URL.Query().Get("type") != "1" {
			t.Fatalf("unexpected AliDNS query: %s", request.URL.RawQuery)
		}
		writer.Header().Set("Content-Type", "application/dns-json")
		_, _ = writer.Write([]byte(`{"Status":0,"Answer":[{"type":5,"data":"alias.example."},{"type":1,"data":"203.0.113.9"}]}`))
	}))
	defer server.Close()

	ip, err := resolveTargetWithAliDoH(context.Background(), server.Client(), server.URL, "node.example", 1)
	if err != nil {
		t.Fatal(err)
	}
	if ip == nil || ip.String() != "203.0.113.9" {
		t.Fatalf("unexpected resolved IP: %v", ip)
	}
}

func TestNextEchoIDIsUnique(t *testing.T) {
	first := nextEchoID()
	second := nextEchoID()
	if first <= 0 || first > 0xffff || second <= 0 || second > 0xffff || first == second {
		t.Fatalf("unexpected echo IDs: %d %d", first, second)
	}
}

func TestMobileICMPLoopback(t *testing.T) {
	if runtime.GOOS != "android" && runtime.GOOS != "ios" {
		t.Skip("requires the mobile datagram transport")
	}
	for _, addr := range []string{"127.0.0.1", "::1"} {
		t.Run(addr, func(t *testing.T) {
			dst := canonicalIP(net.ParseIP(addr))
			options := DefaultOptions()
			protected := false
			options.ProtectSocket = func(fd int) error {
				protected = fd >= 0
				return nil
			}
			p, err := newICMPProber(dst, options)
			if err != nil {
				t.Fatal(err)
			}
			defer p.Close()
			if runtime.GOOS == "android" && !protected {
				t.Fatal("probe socket missed the VPN protection callback")
			}
			for ttl := 1; ttl <= 2; ttl++ {
				hop, err := p.ProbeTTL(t.Context(), ttl, 3)
				if err != nil || !hop.Reached() {
					t.Fatalf("TTL %d: no loopback reply, err=%v", ttl, err)
				}
			}
		})
	}
}

func TestTraceICMPResponses(t *testing.T) {
	for _, v4 := range []bool{true, false} {
		p := &icmpProber{ipv4: v4, echoID: 413, protocol: 58, echoReplyType: ipv6.ICMPTypeEchoReply, dstIP: net.ParseIP("2001:db8::1")}
		router := net.ParseIP("2001:db8::2")
		var exceeded icmp.Type = ipv6.ICMPTypeTimeExceeded
		packet := make([]byte, 40+8)
		packet[0], packet[6], packet[40] = 0x60, 58, byte(ipv6.ICMPTypeEchoRequest)
		copy(packet[24:40], p.dstIP)
		if v4 {
			p.protocol, p.echoReplyType, p.dstIP = 1, ipv4.ICMPTypeEchoReply, net.ParseIP("192.0.2.1").To4()
			router = net.ParseIP("192.0.2.2")
			exceeded = ipv4.ICMPTypeTimeExceeded
			packet = make([]byte, 20+8)
			packet[0], packet[9], packet[20] = 0x45, 1, byte(ipv4.ICMPTypeEcho)
			copy(packet[16:20], p.dstIP)
		}
		binary.BigEndian.PutUint16(packet[len(packet)-4:], uint16(p.echoID))
		binary.BigEndian.PutUint16(packet[len(packet)-2:], 13)
		hop, err := (&icmp.Message{Type: exceeded, Body: &icmp.TimeExceeded{Data: packet}}).Marshal(nil)
		if err != nil {
			t.Fatal(err)
		}
		reply, ok, _ := p.decodeReply(hop, router)
		if !ok || reply.reached || reply.seq != 13 || !reply.ip.Equal(router) {
			t.Fatal("lost intermediate hop")
		}
		echo, err := (&icmp.Message{Type: p.echoReplyType, Body: &icmp.Echo{ID: p.echoID, Seq: 14}}).Marshal(nil)
		if err != nil {
			t.Fatal(err)
		}
		if _, ok, _ := p.decodeReply(echo, router); ok {
			t.Fatal("an unrelated echo completed the trace")
		}
		reply, ok, _ = p.decodeReply(echo, p.dstIP)
		if !ok || !reply.reached || reply.seq != 14 {
			t.Fatal("lost destination reply")
		}
		p.echoID++
		if _, ok, _ := p.decodeReply(hop, router); ok {
			t.Fatal("accepted another probe's TTL error")
		}
	}
}
