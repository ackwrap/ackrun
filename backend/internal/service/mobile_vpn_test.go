package service

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"net"
	"net/netip"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"syscall"
	"testing"
	"time"

	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/paths"
	"github.com/ackwrap/ackrun/internal/store"
	mdns "github.com/miekg/dns"
	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/common/dialer"
	C "github.com/sagernet/sing-box/constant"
	"github.com/sagernet/sing-box/dns"
	"github.com/sagernet/sing-box/dns/transport"
	"github.com/sagernet/sing-box/log"
	"github.com/sagernet/sing-box/option"
	boxroute "github.com/sagernet/sing-box/route"
	tun "github.com/sagernet/sing-tun"
	"github.com/sagernet/sing/common/control"
	M "github.com/sagernet/sing/common/metadata"
	N "github.com/sagernet/sing/common/network"
	singservice "github.com/sagernet/sing/service"
)

type fakeMobileVPN struct {
	openCalls    atomic.Int32
	closeCalls   atomic.Int32
	protectCalls atomic.Int32
	failOpen     atomic.Bool
	networks     []MobileNetwork
}

type packetTunnelTestHost struct{ fakeMobileVPN }

func (*packetTunnelTestHost) HasPacketTunnelPath() bool { return true }

func TestPacketTunnelMemoryProtection(t *testing.T) {
	var options option.Options
	for _, host := range []MobileVPN{nil, new(fakeMobileVPN), new(androidTestHost)} {
		newMobilePlatform(host, nil).configurePacketTunnelMemory(&options)
		if len(options.Services) != 0 {
			t.Fatal("memory protection must be limited to the iOS packet tunnel")
		}
	}
	platform := newMobilePlatform(new(packetTunnelTestHost), nil)
	platform.configurePacketTunnelMemory(&options)
	platform.configurePacketTunnelMemory(&options)
	if len(options.Services) != 1 || options.Services[0].Type != C.TypeOOMKiller {
		t.Fatal("expected one pressure monitor for the packet tunnel")
	}
	monitor := options.Services[0].Options.(*option.OOMKillerServiceOptions)
	if !monitor.KillerDisabled {
		t.Fatal("memory reclamation must not reset the network")
	}
	custom := &option.OOMKillerServiceOptions{MemoryLimitOverride: 12345}
	options.Services[0].Options = custom
	platform.configurePacketTunnelMemory(&options)
	if len(options.Services) != 1 || options.Services[0].Options != custom {
		t.Fatal("an existing memory policy must be preserved")
	}
}

type androidTestHost struct {
	fakeMobileVPN
	current atomic.Pointer[[]MobileNetwork]
	pending atomic.Bool
	deny    atomic.Bool
}

func (h *androidTestHost) MobileNetworks() ([]MobileNetwork, error) {
	if h.pending.Swap(false) {
		return []MobileNetwork{{Transport: "cellular"}}, nil
	}
	return *h.current.Load(), nil
}

func (h *androidTestHost) Protect(fd int) error {
	if h.deny.Load() {
		return errors.New("socket protection denied")
	}
	return h.fakeMobileVPN.Protect(fd)
}

// Exercise the Android platform hook with the pinned dialer on the host OS.
type androidTestPlatform struct{ *mobilePlatform }

func (*androidTestPlatform) UsePlatformAutoDetectInterfaceControl() bool { return true }

func TestAndroidPendingLinkIsNotNetworkLoss(t *testing.T) {
	host := &fakeMobileVPN{networks: []MobileNetwork{{Name: "wlan0", Index: 7, NAT64Prefix: netip.MustParsePrefix("2001:db8::/96")}}}
	platform := newMobilePlatform(host, nil)
	platform.network = emptyInterfaceTable{}
	monitor := &mobileNetworkMonitor{platform: platform, logger: log.NewNOPFactory().Logger()}
	monitor.refresh()
	platform.needsIPv6.Store(true)
	host.networks = []MobileNetwork{{Name: "rmnet0", Transport: "cellular"}}
	monitor.refresh()
	if monitor.nat64Prefix.IsValid() || platform.needsIPv6.Load() {
		t.Fatal("unresolved replacement link kept the previous translator")
	}
	if iface := monitor.DefaultInterface(); iface == nil || iface.Index != 7 {
		t.Fatal("unresolved index must not publish a false network loss or a placeholder interface")
	}
	host.networks = []MobileNetwork{}
	monitor.refresh()
	if monitor.DefaultInterface() != nil {
		t.Fatal("confirmed network loss retained a stale interface")
	}
}

func TestAndroidMobileNetworkHandover(t *testing.T) {
	host := new(androidTestHost)
	host.current.Store(&[]MobileNetwork{{Name: "wlan0", Index: 7, DNS: []string{"192.0.2.1"}}})
	session := newMobileVPNSession(host)
	session.open.Store(true)
	setActiveMobileVPNSession(session)
	defer clearActiveMobileVPNSession(session)
	platform := &androidTestPlatform{newMobilePlatform(host, session)}
	ctx := singservice.ContextWith[adapter.PlatformInterface](t.Context(), platform)
	logger := log.NewNOPFactory().Logger()
	manager, err := boxroute.NewNetworkManager(ctx, logger, option.RouteOptions{AutoDetectInterface: true}, option.DNSOptions{})
	if err != nil {
		t.Fatal(err)
	}
	ctx = singservice.ContextWith[adapter.NetworkManager](ctx, manager)
	if err := platform.Initialize(manager); err != nil {
		t.Fatal(err)
	}
	scope := adapter.NewScope(ctx, logger)
	defer scope.Close()
	if err := manager.Start(adapter.StartStateInitialize, scope); err != nil {
		t.Fatal(err)
	}
	d, err := dialer.NewDefault(ctx, option.DialerOptions{})
	if err != nil {
		t.Fatal(err)
	}
	waitFor := func(index int) {
		t.Helper()
		deadline := time.Now().Add(1500 * time.Millisecond)
		for {
			iface := manager.InterfaceMonitor().DefaultInterface()
			available := manager.NetworkInterfaces()
			if index == 0 && iface == nil && len(available) == 0 ||
				index > 0 && iface != nil && iface.Index == index && len(available) == 1 && available[0].Index == index {
				return
			}
			if time.Now().After(deadline) {
				t.Fatalf("network did not switch to index %d before the polling interval", index)
			}
			time.Sleep(5 * time.Millisecond)
		}
	}
	waitFor(7)
	host.current.Store(&[]MobileNetwork{{Name: "rmnet0", Index: 12, Transport: "cellular", DNS: []string{"192.0.2.2"}}, {Name: "pending"}})
	host.pending.Store(true)
	NotifyMobileNetworkChanged()
	waitFor(12)
	if dns := activeMobileDNSServers(); len(dns) != 1 || dns[0] != "192.0.2.2" {
		t.Fatal("network handover retained old DNS")
	}
	host.current.Store(&[]MobileNetwork{})
	NotifyMobileNetworkChanged()
	waitFor(0)
	host.current.Store(&[]MobileNetwork{{Name: "wlan0", Index: 15}})
	NotifyMobileNetworkChanged()
	waitFor(15)

	server, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1)})
	if err != nil {
		t.Fatal(err)
	}
	defer server.Close()
	addr := M.SocksaddrFromNet(server.LocalAddr())
	conn, err := d.DialContext(ctx, "udp", addr)
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	if _, err = conn.Write([]byte("ok")); err != nil {
		t.Fatal(err)
	}
	_ = server.SetReadDeadline(time.Now().Add(time.Second))
	var buf [8]byte
	if n, _, err := server.ReadFromUDP(buf[:]); err != nil || string(buf[:n]) != "ok" || host.protectCalls.Load() == 0 {
		t.Fatalf("recovered UDP traffic did not use socket protection: %v", err)
	}
	host.deny.Store(true)
	if denied, err := d.DialContext(ctx, "udp", addr); err == nil {
		denied.Close()
		t.Fatal("dial succeeded after socket protection failed")
	}
}

func TestAndroidDNSUsesCurrentNAT64Prefix(t *testing.T) {
	host := new(fakeMobileVPN)
	// Same JSON as AckwrapVpnService.networkSnapshot(), in preference order.
	if err := json.Unmarshal([]byte(`[
		{"index":12,"name":"rmnet0","nat64_prefix":"2001:db8:1::/96"},
		{"index":7,"name":"wlan0","nat64_prefix":"2001:db8:2::/96"}
	]`), &host.networks); err != nil {
		t.Fatal(err)
	}
	platform := newMobilePlatform(host, nil)
	platform.network = emptyInterfaceTable{}
	platform.CreateDefaultInterfaceMonitor(log.NewNOPFactory().Logger())
	monitor := platform.monitor
	monitor.refresh()
	if platform.UsePlatformAutoDetectInterfaceControl() {
		for _, route := range []option.RouteOptions{{}, {DefaultNetworkStrategy: new(option.NetworkStrategy)}} {
			path := newMobilePlatform(host, nil)
			ctx := singservice.ContextWith[adapter.PlatformInterface](t.Context(), path)
			path.configureRoute(&option.Options{Route: &route})
			network, err := boxroute.NewNetworkManager(ctx, log.NewNOPFactory().Logger(), route, option.DNSOptions{})
			if err != nil {
				t.Fatal(err)
			}
			withNetwork := singservice.ContextWith[adapter.NetworkManager](ctx, network)
			if path.mobileDNSPath(withNetwork) != (route.DefaultNetworkStrategy == nil) {
				t.Fatal("Android DNS must only translate on the default path")
			}
		}
	}
	server := M.ParseSocksaddr("192.0.2.53:1053")
	var got M.Socksaddr
	var protocol string
	retry := func(network string, dst M.Socksaddr) (net.Conn, error) {
		protocol, got = network, dst
		a, b := net.Pipe()
		b.Close()
		return a, nil
	}
	d := &packetTunnelDNSDialer{unreachableIPv4{err: syscall.ENETUNREACH, retry: retry}, platform, platform.synthesizeIPv6}
	check := func(network string, dst M.Socksaddr, want string) {
		t.Helper()
		got = M.Socksaddr{}
		conn, err := d.DialContext(t.Context(), network, dst)
		if conn != nil {
			conn.Close()
		}
		if want == "" {
			if !errors.Is(err, syscall.ENETUNREACH) || got.IsValid() {
				t.Fatalf("unexpected DNS fallback %v: %v", got, err)
			}
			return
		}
		if err != nil || protocol != network || got != M.ParseSocksaddr(want) || !platform.needsIPv6.Load() {
			t.Fatalf("DNS retry used %s %v: %v", protocol, got, err)
		}
	}
	check("udp", server, "[2001:db8:1::c000:235]:1053")
	check("tcp", server, "[2001:db8:1::c000:235]:1053")
	check("udp", M.ParseSocksaddr("127.0.0.1:53"), "")
	check("udp", M.ParseSocksaddr("192.168.1.1:53"), "")
	node := &packetTunnelNodeResolver{nodeLookup{}, platform, "node.test", platform.synthesizeIPv6}
	if addrs, err := node.Lookup(t.Context(), "node.test", adapter.DNSQueryOptions{}); err != nil ||
		len(addrs) != 2 || addrs[0] != netip.MustParseAddr("2001:db8:1::c000:214") || !addrs[1].Is4() {
		t.Fatalf("IPv4-only node did not follow DNS onto the current link: %v, %v", addrs, err)
	}

	// LinkProperties can rotate the prefix without changing any interface.
	host.networks[0].NAT64Prefix = netip.MustParsePrefix("2001:db8:3::/96")
	monitor.refresh()
	if platform.needsIPv6.Load() {
		t.Fatal("kept the previous network's preferred address family")
	}
	check("udp", server, "[2001:db8:3::c000:235]:1053")
	for _, prefix := range []netip.Prefix{{}, netip.MustParsePrefix("2001:db8::/64"), netip.MustParsePrefix("::ffff:0:0/96")} {
		host.networks[0].NAT64Prefix = prefix
		monitor.refresh()
		check("udp", server, "")
	}
	check("udp", M.ParseSocksaddr("223.5.5.5:53"), "[2400:3200::1]:53")
	host.networks = []MobileNetwork{}
	monitor.refresh()
	if platform.needsIPv6.Load() || platform.synthesizeIPv6(server.Addr).IsValid() {
		t.Fatal("offline monitor retained a stale translator")
	}
}

type unreachableIPv4 struct {
	N.Dialer
	err   error
	retry func(string, M.Socksaddr) (net.Conn, error)
}

func (d unreachableIPv4) DialContext(ctx context.Context, network string, dst M.Socksaddr) (net.Conn, error) {
	if dst.Addr.Is4() {
		return nil, &net.OpError{Op: "dial", Net: network, Err: d.err}
	}
	if d.retry != nil {
		return d.retry(network, dst)
	}
	if !dst.Addr.IsLoopback() {
		return nil, errors.New("unexpected DNS address")
	}
	return (&net.Dialer{}).DialContext(ctx, network, dst.String())
}

type nodeLookup struct {
	adapter.DNSRouter
	answers []netip.Addr
}

func (n nodeLookup) Lookup(context.Context, string, adapter.DNSQueryOptions) ([]netip.Addr, error) {
	if n.answers != nil {
		return n.answers, nil
	}
	return []netip.Addr{netip.MustParseAddr("192.0.2.20")}, nil
}

type emptyInterfaceTable struct{ adapter.NetworkManager }

func (emptyInterfaceTable) UpdateInterfaces() error { return nil }

// Loopback normally skips interface binding. Simulate a cellular link on
// which the kernel rejects an explicit bind but can route default sockets.
type staleCellularLink struct{ adapter.NetworkManager }

func (m staleCellularLink) AutoDetectInterfaceFunc() control.Func {
	return func(_, _ string, _ syscall.RawConn) error {
		if m.InterfaceMonitor().DefaultInterface().Index != 0 {
			return syscall.ENETUNREACH
		}
		return nil
	}
}

type changingPacketTunnelHost struct{ androidTestHost }

func (*changingPacketTunnelHost) HasPacketTunnelPath() bool { return true }

func TestPacketTunnelLatePath(t *testing.T) {
	host := new(changingPacketTunnelHost)
	host.current.Store(&[]MobileNetwork{})
	session := newMobileVPNSession(host)
	setActiveMobileVPNSession(session)
	defer clearActiveMobileVPNSession(session)
	platform := newMobilePlatform(host, session)
	platform.network = emptyInterfaceTable{}
	monitor := &mobileNetworkMonitor{platform: platform, logger: log.NewNOPFactory().Logger()}
	if err := monitor.Start(); err != nil {
		t.Fatal(err)
	}
	defer monitor.Close()
	if monitor.DefaultInterface().Index != 0 {
		t.Fatal("expected Darwin default route before the first path")
	}
	for _, index := range []int{9, 0, 12} {
		platform.needsIPv6.Store(true)
		networks := []MobileNetwork{}
		if index > 0 {
			networks = append(networks, MobileNetwork{Name: "pdp_ip0", Index: index, Transport: "cellular"})
		}
		host.current.Store(&networks)
		NotifyMobileNetworkChanged()
		deadline := time.Now().Add(time.Second)
		for monitor.DefaultInterface().Index != index {
			if time.Now().After(deadline) {
				t.Fatal("path callback did not wake the Packet Tunnel before the next poll")
			}
			time.Sleep(time.Millisecond)
		}
		if platform.needsIPv6.Load() {
			t.Fatal("kept previous network's address family after a path change")
		}
	}
}

func TestPacketTunnelMissingPath(t *testing.T) {
	ctx, cancel := context.WithTimeout(t.Context(), 5*time.Second)
	defer cancel()
	host := new(packetTunnelTestHost)
	host.networks = []MobileNetwork{}
	platform := newMobilePlatform(host, nil)
	ctx = singservice.ContextWith[adapter.PlatformInterface](ctx, platform)
	options := option.RouteOptions{AutoDetectInterface: true}
	platform.configureRoute(&option.Options{Route: &options})
	logger := log.NewNOPFactory().Logger()
	manager, err := boxroute.NewNetworkManager(ctx, logger, options, option.DNSOptions{})
	if err != nil {
		t.Fatal(err)
	}
	ctx = singservice.ContextWith[adapter.NetworkManager](ctx, staleCellularLink{manager})
	if err := platform.Initialize(manager); err != nil {
		t.Fatal(err)
	}
	monitor := platform.monitor
	for _, index := range []int{0, 9, 0, 11} {
		host.networks = []MobileNetwork{}
		if index != 0 {
			host.networks = []MobileNetwork{{Name: "pdp_ip0", Index: index, Transport: "cellular"}}
		}
		monitor.refresh()
		iface := manager.InterfaceMonitor().DefaultInterface()
		if iface == nil || iface.Index != index {
			t.Fatalf("packet tunnel path index %d: got %v", index, iface)
		}
		server, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1)})
		if err != nil {
			t.Fatal(err)
		}
		defer server.Close()
		go func() {
			var buf [512]byte
			n, peer, err := server.ReadFromUDP(buf[:])
			var q mdns.Msg
			if err != nil || q.Unpack(buf[:n]) != nil {
				return
			}
			response, _ := new(mdns.Msg).SetReply(&q).Pack()
			_, _ = server.WriteToUDP(response, peer)
		}()
		addr := M.SocksaddrFromNet(server.LocalAddr())
		var resolver option.RemoteDNSServerOptions
		resolver.Server, resolver.ServerPort = addr.Addr.String(), addr.Port
		udp, err := transport.NewUDP(ctx, logger, "path-test", resolver)
		if err != nil {
			t.Fatal(err)
		}
		scope := adapter.NewScope(ctx, logger)
		defer scope.Close()
		if err := udp.Start(adapter.StartStateStart, scope); err != nil {
			t.Fatal(err)
		}
		if _, err := udp.Exchange(ctx, new(mdns.Msg).SetQuestion("node.test.", mdns.TypeA)); err != nil {
			t.Fatalf("DNS exchange with path index %d: %v", index, err)
		}
	}
	other := newMobilePlatform(&fakeMobileVPN{}, nil)
	if other.CreateDefaultInterfaceMonitor(logger).DefaultInterface() != nil {
		t.Fatal("non-packet-tunnel host should still report a missing network")
	}
}

func TestPacketTunnelNetworkAndDNS(t *testing.T) {
	host := new(packetTunnelTestHost)
	platform := newMobilePlatform(host, nil)
	route := option.RouteOptions{AutoDetectInterface: true}
	options := option.Options{Route: &route}
	platform.configureRoute(&options)
	if route.AutoDetectInterface || !platform.UsePlatformNetworkInterfaces() {
		t.Fatal("the Packet Tunnel must leave default outbound sockets on the system route")
	}
	route.DefaultNetworkStrategy = new(option.NetworkStrategy)
	platform.configureRoute(&options)
	if !route.AutoDetectInterface {
		t.Fatal("explicit network strategy lost its interface selection")
	}
	route.DefaultNetworkStrategy = nil
	manual := new(option.DirectOutboundOptions)
	manual.NetworkStrategy = new(option.NetworkStrategy)
	options.Outbounds = []option.Outbound{{Options: manual}}
	platform.configureRoute(&options)
	if !route.AutoDetectInterface {
		t.Fatal("explicit outbound strategy lost its interface selection")
	}
	route.DefaultInterface = "manual"
	platform.configureRoute(&options)
	if route.AutoDetectInterface {
		t.Fatal("overrode a manual interface")
	}
	ctx, cancel := context.WithTimeout(t.Context(), 3*time.Second)
	defer cancel()
	server, err := net.ListenUDP("udp6", &net.UDPAddr{IP: net.IPv6loopback})
	if err != nil {
		t.Fatal(err)
	}
	defer server.Close()
	go func() {
		var b [1500]byte
		n, peer, err := server.ReadFromUDP(b[:])
		var question mdns.Msg
		if err != nil || question.Unpack(b[:n]) != nil {
			return
		}
		reply := new(mdns.Msg).SetReply(&question)
		reply.Answer = []mdns.RR{&mdns.A{Hdr: mdns.RR_Header{Name: "node.test.", Rrtype: mdns.TypeA, Class: mdns.ClassINET}, A: net.IPv4(192, 0, 2, 20)}}
		data, _ := reply.Pack()
		_, _ = server.WriteToUDP(data, peer)
	}()
	v4 := netip.MustParseAddr("192.0.2.53")
	synthesize := func(ip netip.Addr) netip.Addr {
		if ip == v4 {
			return netip.IPv6Loopback()
		}
		return netip.MustParseAddr("2001:db8::20")
	}
	addr := M.SocksaddrFrom(v4, uint16(server.LocalAddr().(*net.UDPAddr).Port))
	d := &packetTunnelDNSDialer{unreachableIPv4{err: syscall.ECONNREFUSED}, platform, synthesize}
	if _, err := d.DialContext(ctx, "udp", addr); !errors.Is(err, syscall.ECONNREFUSED) || platform.needsIPv6.Load() {
		t.Fatal("retried a non-routing error")
	}
	d.Dialer = unreachableIPv4{err: syscall.ENETUNREACH}
	logger := log.NewNOPFactory().Logger()
	udp := transport.NewUDPRaw(logger, dns.NewTransportAdapter("udp", "test", nil), d, addr)
	scope := adapter.NewScope(ctx, logger)
	defer scope.Close()
	if err := udp.Start(adapter.StartStateStart, scope); err != nil {
		t.Fatal(err)
	}
	response, err := udp.Exchange(ctx, new(mdns.Msg).SetQuestion("node.test.", mdns.TypeA))
	if err != nil || len(response.Answer) != 1 || !platform.needsIPv6.Load() {
		t.Fatalf("IPv6 DNS retry failed: %v", err)
	}
	r := &packetTunnelNodeResolver{nodeLookup{}, platform, "node.test", synthesize}
	for _, name := range []string{"node.test", "destination.test"} {
		addrs, err := r.Lookup(ctx, name, adapter.DNSQueryOptions{})
		if err != nil || (name == "node.test") != addrs[0].Is6() || !addrs[len(addrs)-1].Is4() {
			t.Fatalf("unexpected lookup for %s: %v", name, addrs)
		}
	}
	ctx = singservice.ContextWith[adapter.PlatformInterface](ctx, platform)
	ctx = singservice.ContextWith[adapter.DNSRouter](ctx, nodeLookup{})
	direct := new(option.DirectOutboundOptions)
	directCtx := packetTunnelNodeContext(ctx, direct)
	local, ok := singservice.FromContext[adapter.DNSRouter](directCtx).(*packetTunnelNodeResolver)
	if !ok {
		t.Fatal("missing direct outbound address synthesis")
	}
	local.synthesize = synthesize
	addrs, err := local.Lookup(ctx, "destination.test", adapter.DNSQueryOptions{})
	if err != nil || len(addrs) != 2 || !addrs[0].Is6() || !addrs[1].Is4() {
		t.Fatalf("direct IPv4-only destination has no IPv6 retry: %v", err)
	}
	dual := []netip.Addr{v4, netip.MustParseAddr("2001:db8::42")}
	local.DNSRouter = nodeLookup{answers: dual}
	addrs, err = local.Lookup(ctx, "destination.test", adapter.DNSQueryOptions{})
	if err != nil || len(addrs) != 2 || addrs[0] != dual[1] || addrs[1] != v4 || dual[0] != v4 {
		t.Fatal("direct outbound must prefer native IPv6 without modifying shared DNS results")
	}
	direct.BindInterface = "manual"
	if packetTunnelNodeContext(ctx, direct) != ctx {
		t.Fatal("manual interface binding should be preserved")
	}
	if _, changed := singservice.FromContext[adapter.DNSRouter](ctx).(*packetTunnelNodeResolver); changed {
		t.Fatal("direct dialer modified shared DNS replies")
	}
}

func TestPacketTunnelDNSWithoutNAT64(t *testing.T) {
	platform := newMobilePlatform(new(packetTunnelTestHost), nil)
	resolver := M.ParseSocksaddr("223.5.5.5:53")
	var retries int
	var wantNetwork string
	d := &packetTunnelDNSDialer{
		platform:   platform,
		synthesize: func(netip.Addr) netip.Addr { return netip.Addr{} },
		Dialer: unreachableIPv4{err: syscall.ENETUNREACH, retry: func(network string, dst M.Socksaddr) (net.Conn, error) {
			retries++
			if network != wantNetwork || dst != M.ParseSocksaddr("[2400:3200::1]:53") {
				t.Fatal("unexpected network or resolver on fallback")
			}
			a, b := net.Pipe()
			b.Close()
			return a, nil
		}},
	}
	for _, addr := range []string{"192.0.2.53:53", "223.5.5.5:1053"} {
		if _, err := d.DialContext(t.Context(), "udp", M.ParseSocksaddr(addr)); !errors.Is(err, syscall.ENETUNREACH) || retries != 0 {
			t.Fatal("custom resolver or port must not fall back to public DNS")
		}
	}
	for _, network := range []string{"udp", "tcp"} {
		wantNetwork = network
		conn, err := d.DialContext(t.Context(), network, resolver)
		if err != nil {
			t.Fatal(err)
		}
		conn.Close()
	}
	if retries != 2 || !platform.needsIPv6.Load() {
		t.Fatal("default resolver did not recover without NAT64")
	}
}

func (f *fakeMobileVPN) Open(MobileTunnelSettings) (int, error) {
	if f.failOpen.Load() {
		return -1, errors.New("synthetic open tunnel failure")
	}
	f.openCalls.Add(1)
	return 42, nil
}

func (f *fakeMobileVPN) Protect(int) error {
	f.protectCalls.Add(1)
	return nil
}

func (f *fakeMobileVPN) Close() error {
	f.closeCalls.Add(1)
	return nil
}

func (f *fakeMobileVPN) MobileNetworks() ([]MobileNetwork, error) {
	return f.networks, nil
}

type stubMobileTUN struct{}

func (stubMobileTUN) Read([]byte) (int, error)             { return 0, os.ErrClosed }
func (stubMobileTUN) Write([]byte) (int, error)            { return 0, nil }
func (stubMobileTUN) Name() (string, error)                { return "tun0", nil }
func (stubMobileTUN) Start() error                         { return nil }
func (stubMobileTUN) Close() error                         { return nil }
func (stubMobileTUN) UpdateRouteOptions(tun.Options) error { return nil }

type mobileEmbeddedInstanceFixture struct {
	platform *mobilePlatform
	failLate bool
}

func (m *mobileEmbeddedInstanceFixture) Start() error {
	opts := &tun.Options{
		Name:         "tun0",
		MTU:          1500,
		AutoRoute:    true,
		Inet4Address: []netip.Prefix{netip.MustParsePrefix("172.31.255.1/30")},
	}
	if _, err := m.platform.OpenInterface(opts, option.TunPlatformOptions{}); err != nil {
		return err
	}
	if m.failLate {
		return errors.New("synthetic post-open startup failure")
	}
	return nil
}

func (m *mobileEmbeddedInstanceFixture) Close() error {
	return m.platform.closeTunnel()
}

func TestInitialVPNProfilePreservesSelectedConfig(t *testing.T) {
	p := paths.ForDataDir(t.TempDir())
	if err := p.EnsureDirs(); err != nil {
		t.Fatal(err)
	}
	gen := NewConfigGeneratorService(nil, p)
	selected := []byte(`{"outbounds":[{"type":"direct","tag":"custom"}]}`)
	if err := os.WriteFile(p.ConfigPath, selected, 0600); err != nil {
		t.Fatal(err)
	}
	if err := gen.EnsureInitialConfig(); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(p.ConfigPath)
	if err != nil || string(data) != string(selected) {
		t.Fatalf("existing profile changed: %v", err)
	}
}

func TestInitialVPNProfileRespectsSavedModesAndManagedNodes(t *testing.T) {
	p := paths.ForDataDir(t.TempDir())
	if err := p.EnsureDirs(); err != nil {
		t.Fatal(err)
	}
	db, err := store.OpenApplication(p.DBPath)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	db.UseVPNDefaultInboundMode()
	if err := db.SetInboundMode("tun_mixed"); err != nil {
		t.Fatal(err)
	}
	if err := db.SetProxyMode("direct"); err != nil {
		t.Fatal(err)
	}

	vpn := &fakeMobileVPN{}
	core := NewSingboxService(p, NewRealtimeService(), NewCoreLogService(), db)
	core.SetMobileVPN(vpn)
	gen := NewConfigGeneratorService(db, p, core)
	settingsSvc := NewSettingsService(db)
	settingsSvc.SetModeDependencies(core, gen)
	if err := settingsSvc.SetInboundMode("mixed"); err == nil || !strings.Contains(err.Error(), "Select TUN or TUN + Mixed") {
		t.Fatalf("expected mixed mode rejection with system VPN, got %v", err)
	}

	if err := gen.EnsureInitialConfig(); !errors.Is(err, ErrNoEnabledNodes) || p.HasActiveConfigFile() {
		t.Fatalf("no-node VPN must not activate a direct profile: %v", err)
	}
	if err := db.SetProxyMode("rule"); err != nil {
		t.Fatal(err)
	}
	sub, err := db.CreateSubscription(&model.SubscriptionRequest{Name: "Manual", URL: "manual://local"})
	if err != nil {
		t.Fatal(err)
	}
	if err := db.UpsertSubscriptionNodes(sub.ID, []model.ParsedNode{{
		UID: "mobile-node-1", Name: "MobileTestNode", Type: "socks", Server: "198.51.100.10", ServerPort: 1080,
		RawJSON: `{"type":"socks","server":"198.51.100.10","server_port":1080}`,
	}}); err != nil {
		t.Fatal(err)
	}
	if err := gen.EnsureInitialConfig(); err != nil {
		t.Fatal(err)
	}
	managedData, err := os.ReadFile(p.ConfigPath)
	if err != nil {
		t.Fatal(err)
	}
	_, options, err := decodeEmbeddedOptions(t.Context(), managedData)
	if err != nil {
		t.Fatal(err)
	}
	if options.DNS == nil || len(options.Inbounds) < 2 {
		t.Fatal("missing VPN DNS or inbounds")
	}
	inbound, ok := options.Inbounds[0].Options.(*option.TunInboundOptions)
	if !ok || !inbound.AutoRoute || len(inbound.Address) != 2 {
		t.Fatal("expected a dual-stack TUN")
	}
	if !bytes.Contains(managedData, []byte("MobileTestNode")) || !bytes.Contains(managedData, []byte("mixed-in")) {
		t.Fatalf("managed initial config missing imported node or tun_mixed inbound: %s", string(managedData))
	}
}

func TestMobileVPNPreservedAcrossRestartAndClosedOnStopOrFailure(t *testing.T) {
	prevOpenDevice := openMobileTUNDevice
	openMobileTUNDevice = func(int, *tun.Options) (tun.Tun, error) {
		return stubMobileTUN{}, nil
	}
	t.Cleanup(func() { openMobileTUNDevice = prevOpenDevice })

	// The fake mobile platform requests AutoRoute in Start. The test host
	// must not claim or modify Linux routing tables on its behalf.
	const cfgA = `{"inbounds":[{"type":"tun","tag":"tun-in","address":["172.31.255.1/30"],"auto_route":false}]}`
	const cfgB = `{"inbounds":[{"type":"tun","tag":"tun-in","address":["172.31.255.5/30"],"auto_route":false}]}`
	const cfgFail = `{"log":{"level":"warn"},"inbounds":[{"type":"tun","tag":"tun-in","address":["172.31.255.9/30"],"auto_route":false}]}`

	vpn := &fakeMobileVPN{}
	var svc *SingboxService
	failAllStarts := atomic.Bool{}
	fixture := embeddedCoreFixture{
		newInstance: func(data []byte) (EmbeddedCoreInstance, error) {
			return &mobileEmbeddedInstanceFixture{
				platform: newMobilePlatform(svc.mobileVPN, svc.mobileSession),
				failLate: failAllStarts.Load() || bytes.Contains(data, []byte(`"warn"`)),
			}, nil
		},
	}
	svc = newEmbeddedServiceFixture(t, cfgA, fixture)
	svc.SetMobileVPN(vpn)
	t.Cleanup(func() { _, _ = svc.Shutdown() })

	if _, err := svc.Start(); err != nil {
		t.Fatal(err)
	}
	if vpn.openCalls.Load() != 1 || vpn.closeCalls.Load() != 0 {
		t.Fatalf("after Start: open=%d close=%d, want 1/0", vpn.openCalls.Load(), vpn.closeCalls.Load())
	}

	// Restart preserves the mobile VPN session without calling Close().
	if _, err := svc.Restart(); err != nil {
		t.Fatal(err)
	}
	if vpn.openCalls.Load() != 2 || vpn.closeCalls.Load() != 0 {
		t.Fatalf("after Restart: open=%d close=%d, want 2/0", vpn.openCalls.Load(), vpn.closeCalls.Load())
	}

	// ReloadConfig to a valid new config preserves the mobile VPN session.
	if err := os.WriteFile(svc.paths.ConfigPath, []byte(cfgB), 0600); err != nil {
		t.Fatal(err)
	}
	if _, err := svc.ReloadConfig(); err != nil {
		t.Fatal(err)
	}
	if vpn.openCalls.Load() != 3 || vpn.closeCalls.Load() != 0 {
		t.Fatalf("after ReloadConfig: open=%d close=%d, want 3/0", vpn.openCalls.Load(), vpn.closeCalls.Load())
	}

	// Failed ReloadConfig that rolls back to cfgB keeps the VPN session open.
	if err := os.WriteFile(svc.paths.ConfigPath, []byte(cfgFail), 0600); err != nil {
		t.Fatal(err)
	}
	if _, err := svc.ReloadConfig(); err == nil {
		t.Fatal("expected ReloadConfig failure")
	}
	if !svc.IsRunning() || vpn.closeCalls.Load() != 0 {
		t.Fatalf("after failed ReloadConfig with rollback: running=%t close=%d, want true/0", svc.IsRunning(), vpn.closeCalls.Load())
	}

	// Failed Restart where even rollback fails MUST close the mobile VPN tunnel!
	if err := os.WriteFile(svc.paths.ConfigPath, []byte(cfgB), 0600); err != nil {
		t.Fatal(err)
	}
	failAllStarts.Store(true)
	if _, err := svc.Restart(); err == nil {
		t.Fatal("expected Restart failure")
	}
	if svc.IsRunning() || vpn.closeCalls.Load() != 1 {
		t.Fatalf("after unrecoverable Restart failure: running=%t close=%d, want false/1", svc.IsRunning(), vpn.closeCalls.Load())
	}

	// Start again and verify Stop() closes the mobile VPN tunnel cleanly once.
	failAllStarts.Store(false)
	if _, err := svc.Start(); err != nil {
		t.Fatal(err)
	}
	opensBeforeStop := vpn.openCalls.Load()
	if _, err := svc.Stop(); err != nil {
		t.Fatal(err)
	}
	if vpn.openCalls.Load() != opensBeforeStop || vpn.closeCalls.Load() != 2 {
		t.Fatalf("after Stop: open=%d close=%d, want %d/2", vpn.openCalls.Load(), vpn.closeCalls.Load(), opensBeforeStop)
	}

	// Verify Shutdown() also closes an active mobile VPN tunnel.
	if _, err := svc.Start(); err != nil {
		t.Fatal(err)
	}
	if _, err := svc.Shutdown(); err != nil {
		t.Fatal(err)
	}
	if vpn.closeCalls.Load() != 3 {
		t.Fatalf("after Shutdown: close=%d, want 3", vpn.closeCalls.Load())
	}
	_ = context.Background()
	_ = filepath.Clean
}

func TestPlatformRuleConfigStripsAllProcessNameRulesOnMobile(t *testing.T) {
	svc := &SingboxService{}
	executable, _ := os.Executable()
	input := `{"route":{"rules":[` +
		`{"inbound":["tun-in"],"process_name":["ackwrap","ackwrap.exe","easytier-core","app_process64",` + `"` + filepath.Base(executable) + `"` + `],"action":"bypass"},` +
		`{"inbound":"tun-in","process_name":["ackwrap","ackwrap.exe"],"outbound":"direct"},` +
		`{"inbound":"tun-in","process_name":["easytier-core"],"outbound":"direct"},` +
		`{"domain_suffix":["keep.example"],"outbound":"direct"}` +
		`]},"dns":{"rules":[{"process_name":["ackwrap"],"server":"local"},{"domain_suffix":["keep.example"],"server":"local"}]}}`
	filtered, err := svc.platformRuleConfigFor([]byte(input), true)
	if err != nil {
		t.Fatal(err)
	}
	if bytes.Contains(filtered, []byte("process_name")) || bytes.Contains(filtered, []byte("ackwrap")) || bytes.Contains(filtered, []byte("app_process64")) {
		t.Fatalf("mobile runtime config retained process_name rule: %s", string(filtered))
	}
	if !bytes.Contains(filtered, []byte("keep.example")) {
		t.Fatalf("mobile runtime config lost non-process rule: %s", string(filtered))
	}
}

func TestMobileDNSFollowsNetworkWhileCoreStopped(t *testing.T) {
	host := &fakeMobileVPN{networks: []MobileNetwork{{DNS: []string{"192.0.2.1"}}}}
	session := newMobileVPNSession(host)
	if _, err := session.openTunnel(MobileTunnelSettings{}); err != nil {
		t.Fatal(err)
	}
	session.storeNetworksDNS(host.networks)
	if err := session.closeTunnel(true); err != nil {
		t.Fatal(err)
	}
	for _, dns := range []string{"192.0.2.2", "192.0.2.3"} {
		host.networks = []MobileNetwork{{DNS: []string{dns}}}
		if got := session.upstreamDNSServers(); len(got) != 1 || got[0] != dns {
			t.Fatal("stopped core reused DNS from a previous network")
		}
	}
	host.networks = nil
	if len(session.upstreamDNSServers()) != 0 {
		t.Fatal("offline host retained DNS")
	}
}

func TestConfigureMobileProbeOptionsAttachesPlatformAndProtectsActiveTunnel(t *testing.T) {
	vpn := &fakeMobileVPN{
		networks: []MobileNetwork{
			{Name: "wlan0", Index: 1, DNS: []string{"127.0.0.1", "8.8.8.8", "8.8.4.4"}},
		},
	}
	svc := &SingboxService{}
	svc.SetMobileVPN(vpn)
	t.Cleanup(func() { clearActiveMobileVPNSession(svc.mobileSession) })

	ctx := singservice.ContextWithRegistry(t.Context(), singservice.NewRegistry())
	ctx, _ = svc.configureMobileProbeOptions(ctx, option.Options{})
	platform := singservice.FromContext[adapter.PlatformInterface](ctx)
	if platform == nil {
		t.Fatal("expected adapter.PlatformInterface in probe context")
	}

	// While VPN tunnel is closed, socket protection is a no-op.
	if err := platform.AutoDetectInterfaceControl(99); err != nil {
		t.Fatal(err)
	}
	if vpn.protectCalls.Load() != 0 {
		t.Fatalf("protect called while VPN closed: %d", vpn.protectCalls.Load())
	}

	// Once the VPN tunnel opens, both probe platform and control-plane hook call Protect(fd).
	if _, err := svc.mobileSession.openTunnel(MobileTunnelSettings{MTU: 1500}); err != nil {
		t.Fatal(err)
	}
	if err := platform.AutoDetectInterfaceControl(99); err != nil {
		t.Fatal(err)
	}
	if err := protectMobileControlSocket(100); err != nil {
		t.Fatal(err)
	}
	if vpn.protectCalls.Load() != 2 {
		t.Fatalf("protectCalls = %d, want 2", vpn.protectCalls.Load())
	}
	dnsServers := activeMobileDNSServers()
	if len(dnsServers) != 2 || dnsServers[0] != "8.8.8.8" || dnsServers[1] != "8.8.4.4" {
		t.Fatalf("activeMobileDNSServers = %v, want [8.8.8.8 8.8.4.4]", dnsServers)
	}
}
