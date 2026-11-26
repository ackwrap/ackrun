//go:build windows && with_gvisor

package acktier

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"path/filepath"
	"slices"
	"sync"
	"testing"
	"time"

	"github.com/ackwrap/acktier/pkg/acknet"
	"github.com/ackwrap/acktier/pkg/types"
	tun "github.com/sagernet/sing-tun"
	"github.com/sagernet/sing-tun/gtcpip/checksum"
	"github.com/sagernet/sing-tun/gtcpip/header"
)

func TestAckTierSwitchesDeviceWithCore(t *testing.T) {
	manager := NewManager("node.json")
	card := newMemoryCard()
	var events []string
	manager.openCore = func(options tun.Options) (*sharedTUN, error) {
		events = append(events, "open-core")
		return &sharedTUN{WinTun: card, options: options}, nil
	}
	manager.startSession = func(_ context.Context, _ Config, statePath string, shared *sharedTUN) (*meshSession, error) {
		if statePath != "node.json" {
			t.Fatal("device switch changed the node identity path")
		}
		mode, name := "standalone", standaloneName
		if shared != nil {
			mode, name = "shared", shared.options.Name
		} else if slices.Contains(events, "open-core") {
			select {
			case <-card.closed:
			default:
				t.Fatal("starting a standalone device while the core card is open")
			}
		}
		events = append(events, "start-"+mode)
		return &meshSession{
			mode: mode, name: name,
			close: func() error {
				events = append(events, "close-"+mode)
				return nil
			},
		}, nil
	}
	ctx := t.Context()
	status, err := manager.Start(ctx, Config{}, false)
	if err != nil || status.Mode != "standalone" || status.InterfaceName != standaloneName {
		t.Fatalf("start with Mixed: %+v, %v", status, err)
	}
	if _, err := manager.OpenCoreTUN(tun.Options{}, false); !errors.Is(err, ErrBeforeDevice) {
		t.Fatalf("incompatible TUN start should leave standalone mesh running: %v", err)
	}
	device, err := manager.OpenCoreTUN(tun.Options{Name: "shared-test"}, true)
	if err != nil {
		t.Fatal(err)
	}
	if err := device.Start(); err != nil {
		t.Fatal(err)
	}
	manager.Reconcile(ctx, true)
	if status := manager.Status(); status.Mode != "shared" || status.InterfaceName != "shared-test" {
		t.Fatalf("switch to TUN: %+v", status)
	}
	if err := device.Close(); err != nil {
		t.Fatal(err)
	}
	manager.Reconcile(ctx, false)
	if status := manager.Status(); status.Mode != "standalone" {
		t.Fatalf("switch back to Mixed: %+v", status)
	}
	if err := manager.Stop(); err != nil {
		t.Fatal(err)
	}
	manager.Reconcile(ctx, false)
	want := []string{"start-standalone", "close-standalone", "open-core", "start-shared", "close-shared", "start-standalone", "close-standalone"}
	if !slices.Equal(events, want) {
		t.Fatalf("device lifecycle: %v, want %v", events, want)
	}
}

func TestAckTierAndSingBoxSharePacketDevice(t *testing.T) {
	ctx := t.Context()
	card := newMemoryCard()
	peerTransport := loopbackUDP(t)
	control := testControl(t)
	peer := &acknet.Server{
		Hostname: "peer", ControlURL: control.URL, CustomUDPConn: peerTransport, DisableDefaultBind: true,
	}
	t.Cleanup(func() { _ = peer.Close() })
	upCtx, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	peerMap, err := peer.Up(upCtx)
	if err != nil {
		t.Fatal(err)
	}
	cfg := Config{ServerURL: control.URL, Hostname: "desktop", UDPListen: "127.0.0.1:0"}
	const name = "shared-test"
	var aliases meshAddresses
	manager := NewManager(filepath.Join(t.TempDir(), "node.json"))
	manager.openCore = func(options tun.Options) (*sharedTUN, error) {
		return &sharedTUN{
			WinTun: card, options: options,
			addAliases: func(addresses meshAddresses) (func() error, error) {
				aliases = addresses
				return func() error { aliases = meshAddresses{}; return nil }, nil
			},
		}, nil
	}
	startProxy(t, ctx, manager)
	if status := manager.Status(); status.Status != "stopped" {
		t.Fatalf("starting sing-box enabled AckTier: %+v", status)
	}
	status, err := manager.Start(upCtx, cfg, true)
	if err != nil {
		t.Fatal(err)
	}
	if status.Mode != "shared" || status.InterfaceName != name {
		t.Fatalf("unexpected shared interface: %+v", status)
	}
	if aliases.ipv4 != netip.MustParsePrefix("100.64.0.2/10") || aliases.ipv6 != netip.MustParsePrefix("fd7a:115c:a1e0::2/48") {
		t.Fatalf("unexpected AckTier address aliases %+v", aliases)
	}
	if ip, err := peer.Resolve(upCtx, "desktop"); err != nil || ip != aliases.ipv4.Addr() {
		t.Fatalf("peer did not receive updated map: IP %v, error %v", ip, err)
	}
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
		{aliases.ipv4.Addr(), peerMap.Self.IPv4},
		{aliases.ipv6.Addr(), peerMap.Self.IPv6},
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

	if err := manager.Stop(); err != nil {
		t.Fatal(err)
	}
	if aliases != (meshAddresses{}) || manager.Status().Status != "stopped" {
		t.Fatal("stopping AckTier left the shared mesh active")
	}
	exchangeUDP(t, card, echo, regularSource, regularTarget, "after-acktier-close")
	t.Log("closing the logical AckTier device left sing-box forwarding")
}

func testControl(t *testing.T) *httptest.Server {
	t.Helper()
	peers := map[string]types.PeerNode{
		"desktop": {
			ID: 1, Name: "desktop", Online: true,
			IPv4: netip.MustParseAddr("100.64.0.2"), IPv6: netip.MustParseAddr("fd7a:115c:a1e0::2"),
		},
		"peer": {
			ID: 2, Name: "peer", Online: true,
			IPv4: netip.MustParseAddr("100.64.0.3"), IPv6: netip.MustParseAddr("fd7a:115c:a1e0::3"),
		},
	}
	var mu sync.Mutex
	var notify sync.Once
	registered := make(chan struct{})
	getMap := func(name string, revision uint64) types.NetMap {
		nm := types.NetMap{Revision: revision, Self: peers[name]}
		for other, peer := range peers {
			if other != name && peer.NodeKey != (types.PublicKey{}) {
				nm.Peers = append(nm.Peers, peer)
			}
		}
		return nm
	}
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
			self.Endpoints = []types.Endpoint{{
				Proto: types.ProtoUDP,
				Addr:  netip.AddrPortFrom(netip.MustParseAddr("127.0.0.1"), req.TransportPorts[types.ProtoUDP]).String(),
			}}
			peers[req.Hostname] = self
			nm := getMap(req.Hostname, 1)
			if len(nm.Peers) == 1 {
				notify.Do(func() { close(registered) })
			}
			_ = json.NewEncoder(w).Encode(types.RegisterResponse{NodeToken: "test-token", NetMap: nm})
		case "/api/v1/node/map/stream":
			w.WriteHeader(http.StatusOK)
			w.(http.Flusher).Flush()
			select {
			case <-registered:
			case <-r.Context().Done():
				return
			}
			mu.Lock()
			for name, self := range peers {
				if self.NodeKey.String() == r.URL.Query().Get("nodeKey") {
					nm := getMap(name, 2)
					_ = json.NewEncoder(w).Encode(types.MapStreamEvent{Type: "netmap", NetMap: &nm})
					break
				}
			}
			mu.Unlock()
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
