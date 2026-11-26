//go:build with_gvisor

package sharedtun

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"sync"
	"testing"
	"time"

	"github.com/ackwrap/acktier/pkg/acknet"
	"github.com/ackwrap/acktier/pkg/client"
	"github.com/ackwrap/acktier/pkg/types"
	tun "github.com/sagernet/sing-tun"
	"github.com/sagernet/sing-tun/gtcpip/checksum"
	"github.com/sagernet/sing-tun/gtcpip/header"
)

func TestAckTierAndSingBoxSharePacketDevice(t *testing.T) {
	const mtu = 1280
	ctx := t.Context()
	card := newMemoryCard()
	shared := newSharedTUN(card, "shared-test", mtu)
	t.Cleanup(func() { _ = shared.Close() })
	transport, peerTransport := loopbackUDP(t), loopbackUDP(t)
	control := testControl(t, transport, peerTransport)

	node, err := client.NewNode(client.NodeConfig{
		TUNMode: client.TUNCustom, CustomTUN: shared.mesh, MTU: mtu, CustomUDPConn: transport,
	})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = node.Close() })
	peer := &acknet.Server{
		Hostname: "peer", ControlURL: control.URL, CustomUDPConn: peerTransport, DisableDefaultBind: true,
	}
	t.Cleanup(func() { _ = peer.Close() })
	upCtx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	up := client.UpOptions{ServerURL: control.URL, Hostname: "desktop", RelayMode: types.RelayModeOff}
	if _, err := node.Up(upCtx, up); err != nil {
		t.Fatal(err)
	}
	peerMap, err := peer.Up(upCtx)
	if err != nil {
		t.Fatal(err)
	}
	// The first registration assigns the desktop an address; the second
	// includes the now-registered peer in its control map.
	localMap, err := node.Up(upCtx, up)
	if err != nil {
		t.Fatal(err)
	}
	startProxy(t, ctx, shared)
	if card.starts != 1 {
		t.Fatalf("started the shared NIC %d times", card.starts)
	}

	echo := loopbackUDP(t)
	regularSource := netip.MustParseAddrPort("172.31.255.1:32000")
	regularTarget := netip.AddrPortFrom(netip.MustParseAddr("203.0.113.10"), udpPort(echo))
	exchangeUDP(t, card, echo, regularSource, regularTarget, "via-sing-box")
	t.Log("sing-box forwarded ordinary UDP through the shared device")

	peerEcho, err := peer.ListenPacket("udp", ":0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = peerEcho.Close() })
	for _, addresses := range [][2]netip.Addr{
		{localMap.Self.IPv4, peerMap.Self.IPv4},
		{localMap.Self.IPv6, peerMap.Self.IPv6},
	} {
		local := netip.AddrPortFrom(addresses[0], 32001)
		target := netip.AddrPortFrom(addresses[1], udpPort(peerEcho))
		exchangeUDP(t, card, peerEcho, local, target, "via-acktier")
		// Unsolicited peer traffic to a separate host port also reaches
		// the card. There is no proxy listener for that port.
		hostPort := netip.AddrPortFrom(addresses[0], 32002)
		if _, err := peerEcho.WriteTo([]byte("from-peer"), net.UDPAddrFromAddrPort(hostPort)); err != nil {
			t.Fatal(err)
		}
		expectPacket(t, card, target, hostPort, "from-peer")
	}
	t.Log("AckTier carried IPv4 and IPv6 in both directions on the same device")

	if err := node.Close(); err != nil {
		t.Fatal(err)
	}
	exchangeUDP(t, card, echo, regularSource, regularTarget, "after-acktier-close")
	t.Log("closing the logical AckTier device left sing-box forwarding")
}

func testControl(t *testing.T, desktop, peer net.PacketConn) *httptest.Server {
	t.Helper()
	peers := map[string]types.PeerNode{
		"desktop": {
			ID: 1, Name: "desktop", Online: true,
			IPv4: netip.MustParseAddr("100.64.0.2"), IPv6: netip.MustParseAddr("fd7a:115c:a1e0::2"),
			Endpoints: []types.Endpoint{{Proto: types.ProtoUDP, Addr: desktop.LocalAddr().String()}},
		},
		"peer": {
			ID: 2, Name: "peer", Online: true,
			IPv4: netip.MustParseAddr("100.64.0.3"), IPv6: netip.MustParseAddr("fd7a:115c:a1e0::3"),
			Endpoints: []types.Endpoint{{Proto: types.ProtoUDP, Addr: peer.LocalAddr().String()}},
		},
	}
	var mu sync.Mutex
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/api/v1/node/register":
			var req types.RegisterRequest
			if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
				http.Error(w, "invalid synthetic registration", http.StatusBadRequest)
				return
			}
			mu.Lock()
			defer mu.Unlock()
			self, ok := peers[req.Hostname]
			if !ok {
				http.NotFound(w, r)
				return
			}
			self.NodeKey, self.MachineKey = req.NodeKey, req.MachineKey
			peers[req.Hostname] = self
			nm := types.NetMap{Revision: 1, Self: self}
			for name, peer := range peers {
				if name != req.Hostname && peer.NodeKey != (types.PublicKey{}) {
					nm.Peers = append(nm.Peers, peer)
				}
			}
			_ = json.NewEncoder(w).Encode(types.RegisterResponse{NodeToken: "test-token", NetMap: nm})
		case "/api/v1/node/map/stream":
			w.WriteHeader(http.StatusOK)
			w.(http.Flusher).Flush()
			<-r.Context().Done()
		case "/api/v1/node/heartbeat":
			w.WriteHeader(http.StatusNoContent)
		default:
			http.NotFound(w, r)
		}
	}))
	t.Cleanup(server.Close)
	return server
}

func loopbackUDP(t *testing.T) net.PacketConn {
	t.Helper()
	conn, err := net.ListenPacket("udp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = conn.Close() })
	return conn
}

func udpPort(conn net.PacketConn) uint16 { return uint16(conn.LocalAddr().(*net.UDPAddr).Port) }

func exchangeUDP(t *testing.T, card *memoryCard, echo net.PacketConn, source, target netip.AddrPort, payload string) {
	t.Helper()
	card.toCore <- udpPacket(source, target, payload)
	if err := echo.SetReadDeadline(time.Now().Add(5 * time.Second)); err != nil {
		t.Fatal(err)
	}
	var data [128]byte
	n, replyTo, err := echo.ReadFrom(data[:])
	if err != nil {
		t.Fatalf("%s: forward %s to %s: %v", payload, source, target, err)
	}
	if string(data[:n]) != payload {
		t.Fatalf("forwarded payload = %q, want %q", data[:n], payload)
	}
	if _, err := echo.WriteTo(data[:n], replyTo); err != nil {
		t.Fatal(err)
	}
	expectPacket(t, card, target, source, payload)
}

func expectPacket(t *testing.T, card *memoryCard, source, target netip.AddrPort, payload string) {
	t.Helper()
	timer := time.NewTimer(5 * time.Second)
	defer timer.Stop()
	select {
	case packet := <-card.toHost:
		src, dst := packetAddresses(packet)
		offset := header.IPv4MinimumSize
		if src.Is6() {
			offset = header.IPv6MinimumSize
		}
		if len(packet) < offset+header.UDPMinimumSize {
			t.Fatalf("short packet from %v to %v", src, dst)
		}
		udp := header.UDP(packet[offset:])
		if netip.AddrPortFrom(src, udp.SourcePort()) != source || netip.AddrPortFrom(dst, udp.DestinationPort()) != target || string(udp.Payload()) != payload {
			t.Fatalf("unexpected packet from %v:%d to %v:%d with %q", src, udp.SourcePort(), dst, udp.DestinationPort(), udp.Payload())
		}
	case <-timer.C:
		t.Fatalf("no packet from %s to %s with %q on shared device", source, target, payload)
	}
}

func udpPacket(source, target netip.AddrPort, payload string) []byte {
	offset := header.IPv4MinimumSize
	if source.Addr().Is6() {
		offset = header.IPv6MinimumSize
	}
	packet := make([]byte, offset+header.UDPMinimumSize+len(payload))
	udp := header.UDP(packet[offset:])
	udp.Encode(&header.UDPFields{SrcPort: source.Port(), DstPort: target.Port(), Length: uint16(len(udp))})
	copy(udp.Payload(), payload)
	pseudo := header.PseudoHeaderChecksum(header.UDPProtocolNumber, source.Addr().AsSlice(), target.Addr().AsSlice(), uint16(len(udp)))
	udp.SetChecksum(^checksum.Checksum(udp, pseudo))
	if source.Addr().Is4() {
		ip := header.IPv4(packet)
		ip.Encode(&header.IPv4Fields{TotalLength: uint16(len(packet)), TTL: 64, Protocol: uint8(header.UDPProtocolNumber), SrcAddr: source.Addr(), DstAddr: target.Addr()})
		ip.SetChecksum(^ip.CalculateChecksum())
	} else {
		header.IPv6(packet).Encode(&header.IPv6Fields{
			PayloadLength: uint16(len(udp)), HopLimit: 64, TransportProtocol: header.UDPProtocolNumber,
			SrcAddr: source.Addr(), DstAddr: target.Addr(),
		})
	}
	return packet
}

// memoryCard models ownership of a single driver session. Clearing released
// packets catches accidental sharing of Wintun's buffers with the mesh.
type memoryCard struct {
	toCore chan []byte
	toHost chan []byte
	closed chan struct{}
	close  sync.Once
	starts int
}

func newMemoryCard() *memoryCard {
	return &memoryCard{
		toCore: make(chan []byte, 4),
		toHost: make(chan []byte, 4),
		closed: make(chan struct{}),
	}
}

func (c *memoryCard) Name() (string, error)                { return "shared-test", nil }
func (c *memoryCard) UpdateRouteOptions(tun.Options) error { return nil }
func (c *memoryCard) Start() error {
	c.starts++
	return nil
}
func (c *memoryCard) Close() error {
	c.close.Do(func() { close(c.closed) })
	return nil
}
func (c *memoryCard) ReadPacket() ([]byte, func(), error) {
	select {
	case <-c.closed:
		return nil, nil, io.EOF
	case packet := <-c.toCore:
		return packet, func() { clear(packet) }, nil
	}
}
func (c *memoryCard) Read(buf []byte) (int, error) {
	packet, release, err := c.ReadPacket()
	if err != nil {
		return 0, err
	}
	defer release()
	return copy(buf, packet), nil
}
func (c *memoryCard) Write(packet []byte) (int, error) {
	select {
	case <-c.closed:
		return 0, io.ErrClosedPipe
	case c.toHost <- bytes.Clone(packet):
		return len(packet), nil
	}
}
