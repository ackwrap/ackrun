package service

import (
	"bytes"
	"encoding/binary"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/ackwrap/acktier/pkg/client"
	"github.com/gorilla/websocket"
	"github.com/sagernet/sing-box/option"
	tun "github.com/sagernet/sing-tun"

	"github.com/ackwrap/ackrun/internal/acktier"
	"github.com/ackwrap/ackrun/internal/paths"
)

type fakeHostPipePair struct {
	fd       int
	inbound  *inMemoryPacketQueue // OS kernel -> Go mux
	outbound *inMemoryPacketQueue // Go mux -> OS kernel
	closed   atomic.Bool
}

func (p *fakeHostPipePair) ReadPacket(buf []byte) (int, error) {
	return p.inbound.read(buf)
}

func (p *fakeHostPipePair) WritePacket(pkt []byte) error {
	return p.outbound.write(pkt)
}

func (p *fakeHostPipePair) Close() error {
	p.closed.Store(true)
	p.inbound.close()
	p.outbound.close()
	return nil
}

type fakePacketMobileVPN struct {
	mu           sync.Mutex
	nextFD       int
	currentFD    int
	lastSettings MobileTunnelSettings
	hasSettings  bool
	history      []MobileTunnelSettings
	pipes        map[int]*fakeHostPipePair
	openCalls    atomic.Int32
	rejectProxy  atomic.Bool
	failPipe     atomic.Bool
	closeCalls   atomic.Int32
	protectCalls atomic.Int32
}

func newFakePacketMobileVPN() *fakePacketMobileVPN {
	return &fakePacketMobileVPN{
		nextFD:    100,
		currentFD: -1,
		pipes:     make(map[int]*fakeHostPipePair),
	}
}

func (v *fakePacketMobileVPN) Open(settings MobileTunnelSettings) (int, error) {
	v.openCalls.Add(1)
	if !settings.SplitOnly && v.rejectProxy.Load() {
		return -1, errors.New("synthetic proxy tunnel rejection")
	}
	v.mu.Lock()
	defer v.mu.Unlock()
	v.history = append(v.history, cloneTunnelSettings(settings))
	if v.hasSettings && v.currentFD >= 0 && tunnelSettingsEqual(settings, v.lastSettings) {
		return v.currentFD, nil
	}
	v.nextFD++
	fd := v.nextFD
	v.currentFD = fd
	v.lastSettings = cloneTunnelSettings(settings)
	v.hasSettings = true
	v.pipes[fd] = &fakeHostPipePair{
		fd:       fd,
		inbound:  newInMemoryPacketQueue(256),
		outbound: newInMemoryPacketQueue(256),
	}
	return fd, nil
}

func (v *fakePacketMobileVPN) OpenPacketPipe(fd int) (mobilePacketPipe, error) {
	v.mu.Lock()
	defer v.mu.Unlock()
	if v.failPipe.Swap(false) {
		return nil, errors.New("synthetic pipe failure")
	}
	return v.pipes[fd], nil
}

func (v *fakePacketMobileVPN) Protect(int) error {
	v.protectCalls.Add(1)
	return nil
}

func (v *fakePacketMobileVPN) Close() error {
	v.closeCalls.Add(1)
	v.mu.Lock()
	defer v.mu.Unlock()
	if pipe := v.pipes[v.currentFD]; pipe != nil {
		_ = pipe.Close()
	}
	v.currentFD = -1
	v.hasSettings = false
	return nil
}

func (v *fakePacketMobileVPN) activePipe(t *testing.T) *fakeHostPipePair {
	t.Helper()
	v.mu.Lock()
	defer v.mu.Unlock()
	pipe := v.pipes[v.currentFD]
	if pipe == nil {
		t.Fatalf("no active host pipe for fd %d", v.currentFD)
	}
	return pipe
}

func (v *fakePacketMobileVPN) latestSettings(t *testing.T) MobileTunnelSettings {
	t.Helper()
	v.mu.Lock()
	defer v.mu.Unlock()
	if len(v.history) == 0 {
		t.Fatal("Open was not called")
	}
	return cloneTunnelSettings(v.history[len(v.history)-1])
}

func buildTestIPv4Packet(src, dst string, payload []byte) []byte {
	s := netip.MustParseAddr(src).As4()
	d := netip.MustParseAddr(dst).As4()
	pkt := make([]byte, 20+len(payload))
	pkt[0] = 0x45
	binary.BigEndian.PutUint16(pkt[2:4], uint16(len(pkt)))
	pkt[8] = 64
	pkt[9] = 17
	copy(pkt[12:16], s[:])
	copy(pkt[16:20], d[:])
	copy(pkt[20:], payload)
	return pkt
}

func buildTestIPv6Packet(src, dst string, payload []byte) []byte {
	s := netip.MustParseAddr(src).As16()
	d := netip.MustParseAddr(dst).As16()
	pkt := make([]byte, 40+len(payload))
	pkt[0] = 0x60
	binary.BigEndian.PutUint16(pkt[4:6], uint16(len(payload)))
	pkt[6] = 17
	pkt[7] = 64
	copy(pkt[8:24], s[:])
	copy(pkt[24:40], d[:])
	copy(pkt[40:], payload)
	return pkt
}

func readWithTimeout(t *testing.T, label string, readFn func([]byte) (int, error)) []byte {
	t.Helper()
	type res struct {
		data []byte
		err  error
	}
	ch := make(chan res, 1)
	go func() {
		buf := make([]byte, 2048)
		n, err := readFn(buf)
		var out []byte
		if n > 0 {
			out = bytes.Clone(buf[:n])
		}
		ch <- res{data: out, err: err}
	}()
	select {
	case r := <-ch:
		if r.err != nil {
			t.Fatalf("%s read failed: %v", label, r.err)
		}
		return r.data
	case <-time.After(3 * time.Second):
		t.Fatalf("timed out waiting for %s packet", label)
		return nil
	}
}

func TestPacketTunnelNativeRoutes(t *testing.T) {
	p := netip.MustParsePrefix
	opts := &tun.Options{
		AutoRoute: true, MTU: 1500,
		Inet4Address:             []netip.Prefix{p("172.19.0.1/30")},
		Inet6Address:             []netip.Prefix{p("fdfe::1/126")},
		Inet4RouteExcludeAddress: []netip.Prefix{p("169.254.0.0/16"), p("10.0.0.0/8")},
		Inet6RouteExcludeAddress: []netip.Prefix{p("fe80::/10")},
	}
	settings, err := mobileTunnelSettings(opts, true)
	if err != nil {
		t.Fatal(err)
	}
	data, err := json.Marshal(settings)
	if err != nil {
		t.Fatal(err)
	}
	var wire struct {
		Routes   []string `json:"routes"`
		Excluded []string `json:"exclude_routes"`
	}
	if err := json.Unmarshal(data, &wire); err != nil {
		t.Fatal(err)
	}
	if !slices.Equal(wire.Routes, []string{"0.0.0.0/0", "::/0"}) ||
		!slices.Equal(wire.Excluded, []string{"169.254.0.0/16", "10.0.0.0/8", "fe80::/10"}) {
		t.Fatalf("unexpected iOS routes: %+v", wire)
	}
	android, err := mobileTunnelSettings(opts, false)
	if err != nil {
		t.Fatal(err)
	}
	expected, err := opts.BuildAutoRouteRanges(true)
	if err != nil || !slices.Equal(android.Routes, expected) || len(android.ExcludeRoutes) != 0 {
		t.Fatalf("changed Android route ranges: %v", err)
	}
	opts.Inet4RouteAddress = []netip.Prefix{p("192.0.2.0/24")}
	explicit, err := mobileTunnelSettings(opts, true)
	if err != nil || !slices.Equal(explicit.Routes, []netip.Prefix{p("192.0.2.0/24"), p("::/0")}) {
		t.Fatalf("explicit IPv4 routes were widened: %v, %v", explicit.Routes, err)
	}
	opts.Inet6Address = nil
	single, err := mobileTunnelSettings(opts, true)
	if err != nil || !slices.Equal(single.Routes, opts.Inet4RouteAddress) || !slices.Equal(single.ExcludeRoutes, opts.Inet4RouteExcludeAddress) {
		t.Fatalf("unexpected IPv4-only routes: %+v, %v", single, err)
	}

	vpn := newFakePacketMobileVPN()
	session := newMobileVPNSession(vpn)
	defer session.closeTunnel(true)
	if _, err := session.openTunnel(settings); err != nil {
		t.Fatal(err)
	}
	changed := cloneTunnelSettings(settings)
	changed.ExcludeRoutes[0] = p("198.51.100.0/24")
	if tunnelSettingsEqual(settings, changed) || settings.ExcludeRoutes[0] != p("169.254.0.0/16") {
		t.Fatal("an exclusion-only change was lost")
	}
	mesh, err := session.newAckTierPacketDevice()
	if err != nil {
		t.Fatal(err)
	}
	defer mesh.Close()
	if err := mesh.Configure(p("10.42.0.1/32"), netip.Prefix{}, []netip.Prefix{p("10.77.77.0/24")}); err != nil {
		t.Fatal(err)
	}
	merged := vpn.latestSettings(t)
	excluded := func(ip string) bool {
		return slices.ContainsFunc(merged.ExcludeRoutes, func(prefix netip.Prefix) bool {
			return prefix.Contains(netip.MustParseAddr(ip))
		})
	}
	if excluded("10.42.0.1") || excluded("10.77.77.2") || !excluded("10.42.0.2") || !excluded("fe80::2") {
		t.Fatal("overlapping mesh routes changed unrelated exclusions")
	}
	if err := mesh.Close(); err != nil || !tunnelSettingsEqual(settings, vpn.latestSettings(t)) {
		t.Fatalf("did not restore original exclusions after mesh detach: %v", err)
	}
}

func TestMobileAckTierOnlyDNSFollowsNetwork(t *testing.T) {
	physical := &fakeMobileVPN{}
	vpn := struct {
		*fakePacketMobileVPN
		mobileNetworkSource
	}{newFakePacketMobileVPN(), physical}
	session := newMobileVPNSession(vpn)
	defer session.closeTunnel(true)
	mesh, err := session.newAckTierPacketDevice()
	if err != nil {
		t.Fatal(err)
	}
	defer mesh.Close()
	if err := mesh.Configure(netip.MustParsePrefix("100.64.0.1/32"), netip.Prefix{}, nil); err != nil {
		t.Fatal(err)
	}
	if _, err := session.openTunnel(MobileTunnelSettings{MTU: 1500}); err != nil {
		t.Fatal(err)
	}
	wifi := MobileNetwork{Index: 7, Transport: "wifi", DNS: []string{"192.0.2.1"}}
	cellular := MobileNetwork{Index: 12, Transport: "cellular", DNS: []string{"2001:db8::53", "192.0.2.2"}}
	session.storeNetworksDNS([]MobileNetwork{wifi})
	if !slices.Equal(session.upstreamDNSServers(), wifi.DNS) {
		t.Fatal("active proxy lost the monitor's DNS snapshot")
	}
	if err := session.closeTunnel(false); err != nil {
		t.Fatal(err)
	}
	if !session.open.Load() || !vpn.latestSettings(t).SplitOnly {
		t.Fatal("expected AckTier to retain the split tunnel")
	}
	physical.networks = []MobileNetwork{cellular, wifi}
	if !slices.Equal(session.upstreamDNSServers(), cellular.DNS) {
		t.Fatal("AckTier-only DNS included the previous Wi-Fi network")
	}
	physical.networks = nil
	if len(session.upstreamDNSServers()) != 0 {
		t.Fatal("AckTier-only DNS retained an offline network")
	}
	physical.networks = []MobileNetwork{cellular}
	if _, err := session.openTunnel(MobileTunnelSettings{MTU: 1500}); err != nil {
		t.Fatal(err)
	}
	if !slices.Equal(session.upstreamDNSServers(), cellular.DNS) {
		t.Fatal("reopening the proxy restored DNS from the previous network")
	}
	if err := session.closeTunnel(false); err != nil {
		t.Fatal(err)
	}
	// A short-lived node probe may refresh the shared cache while only
	// AckTier is running. It won't stay around for the next handover.
	session.storeNetworksDNS(physical.networks)
	physical.networks = []MobileNetwork{{Transport: "ethernet"}, wifi, cellular}
	if !slices.Equal(session.upstreamDNSServers(), wifi.DNS) {
		t.Fatal("AckTier-only DNS kept a temporary probe's snapshot")
	}
}

func TestMobileAckTierMuxTransitionsAndL3Demux(t *testing.T) {
	vpn := newFakePacketMobileVPN()
	session := newMobileVPNSession(vpn)
	setActiveMobileVPNSession(session)
	t.Cleanup(func() { clearActiveMobileVPNSession(session) })

	// Closed before any consumer attaches: Protect is a no-op.
	if err := protectMobileControlSocket(77); err != nil {
		t.Fatal(err)
	}
	if vpn.protectCalls.Load() != 0 {
		t.Fatalf("protect called while closed: %d", vpn.protectCalls.Load())
	}

	// 1. Start AckTier ONLY (split-tunnel mode).
	ackDev, err := session.newAckTierPacketDevice()
	if err != nil {
		t.Fatal(err)
	}
	if ackDev.Name() != acktier.InterfaceName || ackDev.MTU() != 9000 {
		t.Fatalf("unexpected device metadata: name=%q mtu=%d", ackDev.Name(), ackDev.MTU())
	}

	// Empty routes fallback check + default route stripping check:
	selfV4 := netip.MustParsePrefix("100.64.0.1/32")
	selfV6 := netip.MustParsePrefix("fd7a:115c:a1e0::1/128")
	if err := ackDev.Configure(selfV4, selfV6, []netip.Prefix{
		netip.MustParsePrefix("0.0.0.0/0"),
		netip.MustParsePrefix("::/0"),
	}); err != nil {
		t.Fatal(err)
	}
	fallbackSettings := vpn.latestSettings(t)
	if !fallbackSettings.SplitOnly || fallbackSettings.MTU != 1280 || len(fallbackSettings.DNS) != 0 {
		t.Fatalf("expected split-only MTU 1280 without global DNS, got %+v", fallbackSettings)
	}
	if !slices.Equal(fallbackSettings.Routes, []netip.Prefix{selfV4, selfV6}) {
		t.Fatalf("expected host-prefix fallback without default routes, got %v", fallbackSettings.Routes)
	}

	// Configure full AckTier split routes (CGNAT, custom private overlay, MagicDNS, IPv6 ULA).
	meshRoutes := []netip.Prefix{
		netip.MustParsePrefix("100.64.0.0/10"),
		netip.MustParsePrefix("10.77.77.0/24"),
		netip.MustParsePrefix("100.100.100.100/32"),
		netip.MustParsePrefix("fd7a:115c:a1e0::/48"),
		netip.MustParsePrefix("0.0.0.0/0"), // must be stripped!
	}
	if err := ackDev.Configure(selfV4, selfV6, meshRoutes); err != nil {
		t.Fatal(err)
	}
	splitSettings := vpn.latestSettings(t)
	if !splitSettings.SplitOnly || splitSettings.MTU != 1280 || len(splitSettings.DNS) != 0 {
		t.Fatalf("unexpected AckTier-only settings: %+v", splitSettings)
	}
	for _, r := range splitSettings.Routes {
		if r.Bits() == 0 {
			t.Fatalf("default route leaked into AckTier-only split tunnel: %v", splitSettings.Routes)
		}
	}

	// Protect(fd) MUST be active in AckTier-only mode!
	if err := protectMobileControlSocket(77); err != nil {
		t.Fatal(err)
	}
	if vpn.protectCalls.Load() != 1 {
		t.Fatalf("protectCalls in AckTier-only mode = %d, want 1", vpn.protectCalls.Load())
	}

	pipe1 := vpn.activePipe(t)
	splitPkt := buildTestIPv4Packet("100.64.0.1", "100.64.0.9", []byte("split-only"))
	if err := pipe1.inbound.write(splitPkt); err != nil {
		t.Fatal(err)
	}
	if got := readWithTimeout(t, "AckTier split", ackDev.ReadPacket); !bytes.Equal(got, splitPkt) {
		t.Fatal("AckTier split packet mismatch")
	}

	// 2. Start sing-box while AckTier stays active (hot fd rotation + merged settings).
	platform := newMobilePlatform(vpn, session)
	singAddrV4 := netip.MustParsePrefix("172.31.255.1/30")
	singAddrV6 := netip.MustParsePrefix("fdfe:dcba:9876::1/126")
	singOpts := &tun.Options{
		Name:         "tun0",
		MTU:          9000,
		AutoRoute:    true,
		Inet4Address: []netip.Prefix{singAddrV4},
		Inet6Address: []netip.Prefix{singAddrV6},
		Inet4RouteExcludeAddress: []netip.Prefix{
			netip.MustParsePrefix("10.0.0.0/8"), // excludes RFC1918, yet 10.77.77.0/24 must still enter tun0!
		},
	}
	svc := &SingboxService{mobileSession: session}
	vpn.rejectProxy.Store(true)
	if _, err := platform.OpenInterface(singOpts, option.TunPlatformOptions{}); err == nil {
		t.Fatal("rejected proxy tunnel reported success")
	}
	if err := svc.CheckMobileProxyTunnel(); !errors.Is(err, ErrVPNNoTunnel) {
		t.Fatalf("rejected proxy still marked active: %v", err)
	}
	if vpn.activePipe(t) != pipe1 || pipe1.closed.Load() || vpn.closeCalls.Load() != 0 {
		t.Fatal("proxy rejection replaced or closed the mesh tunnel")
	}
	if err := pipe1.inbound.write(splitPkt); err != nil {
		t.Fatal(err)
	}
	if got := readWithTimeout(t, "mesh after proxy rejection", ackDev.ReadPacket); !bytes.Equal(got, splitPkt) {
		t.Fatal("mesh stopped delivering packets after proxy rejection")
	}
	vpn.rejectProxy.Store(false)
	singTUN, err := platform.OpenInterface(singOpts, option.TunPlatformOptions{})
	if err != nil {
		t.Fatal(err)
	}
	if err := svc.CheckMobileProxyTunnel(); err != nil {
		t.Fatalf("combined tunnel after retry: %v", err)
	}

	if !pipe1.closed.Load() {
		t.Fatal("replaced host pipe was not closed on hot fd rotation")
	}
	mergedSettings := vpn.latestSettings(t)
	if mergedSettings.SplitOnly || mergedSettings.MTU != 9000 || len(mergedSettings.DNS) == 0 {
		t.Fatalf("unexpected merged settings: %+v", mergedSettings)
	}
	// sing-box addresses MUST remain first for sing-tun System stack!
	if len(mergedSettings.Addresses) < 4 || mergedSettings.Addresses[0] != singAddrV4 || mergedSettings.Addresses[1] != singAddrV6 {
		t.Fatalf("sing-box addresses were not kept first: %v", mergedSettings.Addresses)
	}
	if !slices.Contains(mergedSettings.Addresses, selfV4) || !slices.Contains(mergedSettings.Addresses, selfV6) {
		t.Fatalf("AckTier addresses missing from merged tunnel: %v", mergedSettings.Addresses)
	}
	for _, wantRoute := range []netip.Prefix{
		netip.MustParsePrefix("100.64.0.0/10"),
		netip.MustParsePrefix("10.77.77.0/24"),
		netip.MustParsePrefix("100.100.100.100/32"),
		netip.MustParsePrefix("fd7a:115c:a1e0::/48"),
		selfV4,
		selfV6,
	} {
		if !slices.Contains(mergedSettings.Routes, wantRoute) {
			t.Fatalf("missing AckTier route %s in merged routes: %v", wantRoute, mergedSettings.Routes)
		}
	}

	// Verify Protect(fd) remains active in sing-box + AckTier mode.
	if err := protectMobileControlSocket(88); err != nil {
		t.Fatal(err)
	}
	if vpn.protectCalls.Load() != 2 {
		t.Fatalf("protectCalls in merged mode = %d, want 2", vpn.protectCalls.Load())
	}

	// Verify L3 IPv4 & IPv6 demuxing across all required destination classes!
	pipe2 := vpn.activePipe(t)
	for _, tc := range []struct {
		name      string
		pkt       []byte
		toAckTier bool
	}{
		{"CGNAT peer", buildTestIPv4Packet("100.64.0.1", "100.64.0.42", []byte("cgnat")), true},
		{"private overlay peer", buildTestIPv4Packet("100.64.0.1", "10.77.77.8", []byte("private-mesh")), true},
		{"MagicDNS", buildTestIPv4Packet("172.31.255.1", "100.100.100.100", []byte("magicdns")), true},
		{"AckTier IPv6 ULA", buildTestIPv6Packet("fd7a:115c:a1e0::1", "fd7a:115c:a1e0::99", []byte("ula6")), true},
		{"WAN IPv4", buildTestIPv4Packet("172.31.255.1", "1.1.1.1", []byte("wan4")), false},
		{"System stack NAT return", buildTestIPv4Packet("172.31.255.2", "172.31.255.1", []byte("nat")), false},
		{"WAN IPv6", buildTestIPv6Packet("fdfe:dcba:9876::1", "2606:4700:4700::1111", []byte("wan6")), false},
	} {
		if err := pipe2.inbound.write(tc.pkt); err != nil {
			t.Fatalf("%s inject failed: %v", tc.name, err)
		}
		var got []byte
		if tc.toAckTier {
			got = readWithTimeout(t, tc.name+" -> AckTier", ackDev.ReadPacket)
		} else {
			got = readWithTimeout(t, tc.name+" -> sing-box", singTUN.Read)
		}
		if !bytes.Equal(got, tc.pkt) {
			t.Fatalf("%s demux payload mismatch", tc.name)
		}
	}

	// Verify outbound writes from BOTH AckTier and sing-box merge into the active host TUN!
	ackOut := buildTestIPv4Packet("100.64.0.42", "100.64.0.1", []byte("from-acktier"))
	if err := ackDev.WritePacket(ackOut); err != nil {
		t.Fatal(err)
	}
	if got := readWithTimeout(t, "host outbound from AckTier", pipe2.outbound.read); !bytes.Equal(got, ackOut) {
		t.Fatal("host outbound missed AckTier packet")
	}

	singOut := buildTestIPv4Packet("1.1.1.1", "172.31.255.1", []byte("from-singbox"))
	if _, err := singTUN.Write(singOut); err != nil {
		t.Fatal(err)
	}
	if got := readWithTimeout(t, "host outbound from sing-box", pipe2.outbound.read); !bytes.Equal(got, singOut) {
		t.Fatal("host outbound missed sing-box packet")
	}

	// Hot-rotate fd again via AckTier Configure while sing-box stays live!
	updatedRoutes := append(slices.Clone(meshRoutes[:4]), netip.MustParsePrefix("10.88.0.0/16"))
	if err := ackDev.Configure(selfV4, selfV6, updatedRoutes); err != nil {
		t.Fatal(err)
	}
	pipe3 := vpn.activePipe(t)
	if pipe3.fd == pipe2.fd || !pipe2.closed.Load() {
		t.Fatal("expected hot fd rotation on AckTier route update")
	}
	newMeshPkt := buildTestIPv4Packet("100.64.0.1", "10.88.1.2", []byte("new-subnet"))
	stillSingPkt := buildTestIPv4Packet("172.31.255.1", "8.8.8.8", []byte("still-sing"))
	if err := pipe3.inbound.write(newMeshPkt); err != nil {
		t.Fatal(err)
	}
	if err := pipe3.inbound.write(stillSingPkt); err != nil {
		t.Fatal(err)
	}
	if got := readWithTimeout(t, "updated subnet -> AckTier", ackDev.ReadPacket); !bytes.Equal(got, newMeshPkt) {
		t.Fatal("updated route did not demux to AckTier")
	}
	if got := readWithTimeout(t, "WAN after rotation -> sing-box", singTUN.Read); !bytes.Equal(got, stillSingPkt) {
		t.Fatal("sing-box lost traffic across hot fd rotation")
	}

	// 3. Stop sing-box: MUST downgrade back to AckTier-only split tunnel WITHOUT calling host.Close()!
	_ = singTUN.Close()
	if err := platform.closeTunnel(); err != nil {
		t.Fatal(err)
	}
	if vpn.closeCalls.Load() != 0 {
		t.Fatalf("stopping sing-box closed host tunnel while AckTier was active: closeCalls=%d", vpn.closeCalls.Load())
	}
	downgraded := vpn.latestSettings(t)
	if !downgraded.SplitOnly || downgraded.MTU != 1280 || len(downgraded.DNS) != 0 {
		t.Fatalf("expected downgrade to AckTier-only split tunnel, got %+v", downgraded)
	}
	if err := protectMobileControlSocket(99); err != nil {
		t.Fatal(err)
	}
	if vpn.protectCalls.Load() != 3 {
		t.Fatalf("protectCalls after downgrade = %d, want 3", vpn.protectCalls.Load())
	}
	pipe4 := vpn.activePipe(t)
	postStopPkt := buildTestIPv4Packet("100.64.0.1", "100.64.0.7", []byte("after-sing-stop"))
	if err := pipe4.inbound.write(postStopPkt); err != nil {
		t.Fatal(err)
	}
	if got := readWithTimeout(t, "AckTier after sing-box stop", ackDev.ReadPacket); !bytes.Equal(got, postStopPkt) {
		t.Fatal("AckTier stopped receiving packets after sing-box stopped")
	}

	// 4. Stop AckTier: host.Close() MUST now be called and ReadPacket returns io.EOF.
	if err := ackDev.Close(); err != nil {
		t.Fatal(err)
	}
	if vpn.closeCalls.Load() != 1 || session.open.Load() {
		t.Fatalf("after AckTier close: closeCalls=%d open=%t, want 1/false", vpn.closeCalls.Load(), session.open.Load())
	}
	buf := make([]byte, 64)
	if _, err := ackDev.ReadPacket(buf); err != io.EOF {
		t.Fatalf("ReadPacket after Close = %v, want io.EOF", err)
	}
	if err := protectMobileControlSocket(101); err != nil {
		t.Fatal(err)
	}
	if vpn.protectCalls.Load() != 3 {
		t.Fatalf("protect called after full tunnel teardown: %d", vpn.protectCalls.Load())
	}
}

func testLoopbackRendezvous(t *testing.T) string {
	t.Helper()
	upgrader := websocket.Upgrader{Subprotocols: []string{"mqtt"}}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		conn, err := upgrader.Upgrade(w, r, nil)
		if err != nil {
			return
		}
		defer conn.Close()
		for {
			_, frame, err := conn.ReadMessage()
			if err != nil || len(frame) < 2 {
				return
			}
			switch frame[0] >> 4 {
			case 1:
				err = conn.WriteMessage(websocket.BinaryMessage, []byte{0x20, 2, 0, 0})
			case 8:
				i := 2
				for frame[i-1]&0x80 != 0 {
					i++
				}
				ack := []byte{0x90, 2, frame[i], frame[i+1]}
				for i += 2; i < len(frame); {
					i += 3 + int(frame[i])*256 + int(frame[i+1])
					ack = append(ack, 0)
					ack[1]++
				}
				err = conn.WriteMessage(websocket.BinaryMessage, ack)
			case 12:
				err = conn.WriteMessage(websocket.BinaryMessage, []byte{0xd0, 0})
			}
			if err != nil {
				return
			}
		}
	}))
	t.Cleanup(srv.Close)
	return "ws" + strings.TrimPrefix(srv.URL, "http") + "/mqtt"
}

func TestSingboxServiceMobileVPNWiresAckTierCustomPacketDevice(t *testing.T) {
	relay := testLoopbackRendezvous(t)
	p := paths.ForDataDir(filepath.Join(t.TempDir(), "mobile-acktier"))
	if err := p.EnsureDirs(); err != nil {
		t.Fatal(err)
	}
	vpn := newFakePacketMobileVPN()
	svc := NewSingboxService(p, NewRealtimeService(), NewCoreLogService(), nil)
	svc.SetMobileVPN(vpn)
	t.Cleanup(func() {
		_ = svc.StopAckTier()
		clearActiveMobileVPNSession(svc.mobileSession)
	})

	status, err := svc.StartAckTierP2P(t.Context(), acktier.P2PStart{
		Init: &client.DecentralizedInitRequest{Relays: []string{relay}, AutoIPv6: true},
	}, "mobile-admin", false)
	if err != nil {
		t.Fatalf("StartAckTierP2P over MobileVPN failed: %v", err)
	}
	if status.Status != "running" || status.P2P == nil || !status.P2P.IsAdmin || status.IPv4 == "" || status.IPv6 == "" {
		t.Fatalf("unexpected mobile P2P status: %+v", status)
	}
	if vpn.openCalls.Load() == 0 || vpn.closeCalls.Load() != 0 {
		t.Fatalf("MobileVPN tunnel was not opened by AckTier Configure: open=%d close=%d", vpn.openCalls.Load(), vpn.closeCalls.Load())
	}
	if err := svc.CheckMobileProxyTunnel(); !errors.Is(err, ErrVPNNoTunnel) {
		t.Fatalf("mesh-only tunnel was counted as a proxy tunnel: %v", err)
	}
	split := vpn.latestSettings(t)
	if !split.SplitOnly || split.MTU != 1280 || len(split.DNS) != 0 {
		t.Fatalf("expected split-only tunnel settings from live AckTier P2P node, got %+v", split)
	}

	// SuspendAckTier stops the live session and closes the OS tunnel while preserving .acktier-resume!
	if err := svc.SuspendAckTier(); err != nil {
		t.Fatal(err)
	}
	if vpn.closeCalls.Load() != 1 {
		t.Fatalf("SuspendAckTier did not release OS tunnel: closeCalls=%d", vpn.closeCalls.Load())
	}
	// Keep a real core auto-start in its configuration hook until the
	// saved mesh is back. No external network or OS tunnel is involved.
	if err := os.WriteFile(p.ConfigPath, []byte("{}"), 0600); err != nil {
		t.Fatal(err)
	}
	entered, release := make(chan struct{}), make(chan struct{})
	unblock := sync.OnceFunc(func() { close(release) })
	defer unblock()
	failure := errors.New("synthetic core startup failure")
	svc.SetStartHooks(func() error {
		close(entered)
		<-release
		return failure
	}, nil)
	coreDone := make(chan error, 1)
	go func() { coreDone <- svc.StartIfConfigured(true) }()
	select {
	case <-entered:
	case err := <-coreDone:
		t.Fatalf("auto-start skipped configuration hook: %v", err)
	case <-time.After(5 * time.Second):
		t.Fatal("core startup did not reach configuration hook")
	}
	meshDone := make(chan struct{})
	go func() {
		defer close(meshDone)
		svc.ResumeAckTier(t.Context())
	}()
	select {
	case <-meshDone:
		if svc.AckTierStatus().Status != "running" || !vpn.latestSettings(t).SplitOnly {
			t.Fatal("mesh did not recover independently")
		}
	case <-time.After(10 * time.Second):
		unblock()
		t.Fatal("mesh waited on core startup")
	}
	unblock()
	if err := <-coreDone; !errors.Is(err, failure) {
		t.Fatalf("core failure was hidden: %v", err)
	}
	if svc.AckTierStatus().Status != "running" || vpn.closeCalls.Load() != 1 || !vpn.latestSettings(t).SplitOnly {
		t.Fatal("failed core startup disrupted the restored mesh")
	}
}

func TestMobileHostPipeFailureRollback(t *testing.T) {
	vpn := newFakePacketMobileVPN()
	session := newMobileVPNSession(vpn)
	vpn.failPipe.Store(true)
	if _, err := session.openTunnel(MobileTunnelSettings{MTU: 1500}); err == nil {
		t.Fatal("expected failed open")
	}
	if session.open.Load() || session.hasActiveSettings || session.lastHostFD != -1 || vpn.closeCalls.Load() != 1 {
		t.Fatal("failed first open left a host tunnel")
	}
	device, err := session.newAckTierPacketDevice()
	if err != nil {
		t.Fatal(err)
	}
	defer device.Close()
	self := netip.MustParsePrefix("192.0.2.7/32")
	if err := device.Configure(self, netip.Prefix{}, nil); err != nil {
		t.Fatal(err)
	}
	before := vpn.latestSettings(t)
	vpn.failPipe.Store(true)
	if _, err := session.openTunnel(MobileTunnelSettings{MTU: 1500}); err == nil {
		t.Fatal("expected failed proxy attach")
	}
	if !session.open.Load() || session.singboxActive || !before.SplitOnly || !tunnelSettingsEqual(before, vpn.latestSettings(t)) {
		t.Fatal("mesh-only tunnel not restored")
	}
	pipe := vpn.activePipe(t)
	pkt := buildTestIPv4Packet("192.0.2.8", "192.0.2.7", []byte("ok"))
	if err := pipe.inbound.write(pkt); err != nil {
		t.Fatal(err)
	}
	got := readWithTimeout(t, "restored mesh", device.ReadPacket)
	if !slices.Equal(got, pkt) {
		t.Fatal("restored mesh dropped packet")
	}
}
