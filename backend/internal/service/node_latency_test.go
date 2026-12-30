package service

import (
	"context"
	"errors"
	"net"
	"strings"
	"testing"
	"time"

	"github.com/ackwrap/ackrun/internal/model"
)

func TestUsesUDPTransport(t *testing.T) {
	for _, nodeType := range []string{"hysteria", "hysteria2", "tsubasa", "tuic", "wireguard", " TUIC "} {
		if !usesUDPTransport(nodeType) {
			t.Fatalf("expected %q to use UDP transport", nodeType)
		}
	}
	for _, nodeType := range []string{"vmess", "vless", "trojan", "shadowsocks", "socks"} {
		if usesUDPTransport(nodeType) {
			t.Fatalf("expected %q to keep TCPing", nodeType)
		}
	}
}

func TestURLTestNodeUsesCoreProbe(t *testing.T) {
	node := model.Node{UID: "1234567890abcdef", Name: "UDP Test", Type: "hysteria2"}
	tag := buildNodeOutboundTags([]model.Node{node})[node.UID]
	svc := &NodeService{probeDelay: func(outboundTag, testURL string) (int, error) {
		if outboundTag != tag || testURL != "https://www.gstatic.com/generate_204" {
			t.Fatalf("unexpected probe: tag %q, URL %q", outboundTag, testURL)
		}
		return 42, nil
	}}
	result, _ := svc.urlTestNode(node, tag)
	if !result.Success || result.LatencyMS != 42 || result.Error != "" {
		t.Fatalf("unexpected result: %+v", result)
	}
}

func TestURLTestNodeReportsMissingActiveOutbound(t *testing.T) {
	node := model.Node{UID: "udp-node", Name: "UDP Test", Type: "tuic"}
	svc := &NodeService{probeDelay: func(string, string) (int, error) {
		return 0, ErrCoreOutboundNotFound
	}}
	result, _ := svc.urlTestNode(node, "udp-test")
	if result.Success || !strings.Contains(result.Error, "not loaded in the running configuration") {
		t.Fatalf("unexpected result: %+v", result)
	}
}

func TestTCPingNodeRecordsSubMillisecondSuccess(t *testing.T) {
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	address := listener.Addr().(*net.TCPAddr)

	result := (&NodeService{}).tcpingNode(model.Node{
		UID:        "local-node",
		Server:     address.IP.String(),
		ServerPort: address.Port,
	})
	if !result.Success || result.LatencyMS < 1 {
		t.Fatalf("local TCPing result = %+v, want successful positive latency", result)
	}
}

func TestTCPingNodeUsesResolvedAddress(t *testing.T) {
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	go func() {
		conn, acceptErr := listener.Accept()
		if acceptErr == nil {
			_ = conn.Close()
		}
	}()
	port := listener.Addr().(*net.TCPAddr).Port
	svc := &NodeService{
		resolveTCPing: func(context.Context, string) ([]net.IP, error) {
			return []net.IP{net.ParseIP("127.0.0.1")}, nil
		},
	}
	result := svc.tcpingNode(model.Node{UID: "resolved", Server: "not-resolved.invalid", ServerPort: port})
	if !result.Success || result.LatencyMS < 1 {
		t.Fatalf("resolved TCPing result = %+v, want success", result)
	}
}

func TestElapsedLatencyMilliseconds(t *testing.T) {
	tests := []struct {
		name    string
		elapsed time.Duration
		want    int
	}{
		{name: "zero", elapsed: 0, want: 1},
		{name: "sub millisecond", elapsed: 999 * time.Microsecond, want: 1},
		{name: "one millisecond", elapsed: time.Millisecond, want: 1},
		{name: "multiple milliseconds", elapsed: 42 * time.Millisecond, want: 42},
	}
	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			if got := elapsedLatencyMilliseconds(test.elapsed); got != test.want {
				t.Fatalf("elapsedLatencyMilliseconds(%s) = %d, want %d", test.elapsed, got, test.want)
			}
		})
	}
}

func TestTCPingInterruptedBatchKeepsPreviousResults(t *testing.T) {
	db, err := openTestStoreErr(t)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	sub, err := db.CreateSubscription(&model.SubscriptionRequest{Name: "fixture", URL: "https://test.invalid/sub"})
	if err != nil {
		t.Fatal(err)
	}
	if err = db.UpsertSubscriptionNodes(sub.ID, []model.ParsedNode{
		{Name: "one", UID: "one", Type: "tuic", Server: "127.0.0.1", ServerPort: 9001, RawJSON: `{}`},
		{Name: "two", UID: "two", Type: "tuic", Server: "127.0.0.1", ServerPort: 9002, RawJSON: `{}`},
	}); err != nil {
		t.Fatal(err)
	}
	ids := []string{"one", "two"}
	for _, id := range ids {
		if err = db.UpdateNodeTCPing(id, 33, "available"); err != nil {
			t.Fatal(err)
		}
	}
	svc := NewNodeService(db)
	count := 0
	svc.SetCoreDelayProbe(func(string, string) (int, error) {
		count++
		if count == 1 {
			return 99, nil
		}
		return 0, ErrCoreNotReady
	})
	if _, err := svc.TCPing(ids); !errors.Is(err, ErrCoreNotReady) || count != 2 {
		t.Fatalf("interrupted batch: %v", err)
	}
	nodes, err := db.ListNodesByUIDs(ids)
	if err != nil || len(nodes) != 2 {
		t.Fatal("missing nodes")
	}
	for _, node := range nodes {
		if node.LatencyMS != 33 || node.Status != "available" {
			t.Fatal("partial result saved")
		}
	}
}
