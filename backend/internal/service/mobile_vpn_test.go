package service

import (
	"bytes"
	"context"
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
	"github.com/sagernet/sing-box/dns"
	"github.com/sagernet/sing-box/dns/transport"
	"github.com/sagernet/sing-box/log"
	"github.com/sagernet/sing-box/option"
	tun "github.com/sagernet/sing-tun"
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

type unreachableIPv4 struct {
	N.Dialer
	err error
}

func (d unreachableIPv4) DialContext(ctx context.Context, network string, dst M.Socksaddr) (net.Conn, error) {
	if dst.Addr.Is4() {
		return nil, &net.OpError{Op: "dial", Net: network, Err: d.err}
	}
	if !dst.Addr.IsLoopback() {
		return nil, errors.New("unexpected DNS address")
	}
	return (&net.Dialer{}).DialContext(ctx, network, dst.String())
}

type nodeLookup struct{ adapter.DNSRouter }

func (nodeLookup) Lookup(context.Context, string, adapter.DNSQueryOptions) ([]netip.Addr, error) {
	return []netip.Addr{netip.MustParseAddr("192.0.2.20")}, nil
}

func TestPacketTunnelNetworkAndDNS(t *testing.T) {
	host := new(packetTunnelTestHost)
	platform := newMobilePlatform(host, nil)
	var route option.RouteOptions
	platform.configureRoute(&route)
	if !route.AutoDetectInterface || platform.UsePlatformNetworkInterfaces() {
		t.Fatal("physical path must use the default interface binding")
	}
	route.DefaultInterface = "manual"
	platform.configureRoute(&route)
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
	if _, err := d.DialContext(ctx, "udp", addr); !errors.Is(err, syscall.ECONNREFUSED) || platform.nat64.Load() {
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
	if err != nil || len(response.Answer) != 1 || !platform.nat64.Load() {
		t.Fatalf("IPv6 DNS retry failed: %v", err)
	}
	r := &packetTunnelNodeResolver{nodeLookup{}, platform, "node.test", synthesize}
	for _, name := range []string{"node.test", "destination.test"} {
		addrs, err := r.Lookup(ctx, name, adapter.DNSQueryOptions{})
		if err != nil || (name == "node.test") != addrs[0].Is6() || !addrs[len(addrs)-1].Is4() {
			t.Fatalf("unexpected lookup for %s: %v", name, addrs)
		}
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
