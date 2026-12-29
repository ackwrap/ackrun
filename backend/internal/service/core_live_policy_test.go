package service

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"net"
	"net/netip"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	mdns "github.com/miekg/dns"
	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/common/dialer"
	"github.com/sagernet/sing-box/common/urltest"
	"github.com/sagernet/sing-box/experimental/clashmode"
	"github.com/sagernet/sing-box/option"
	tun "github.com/sagernet/sing-tun"
	M "github.com/sagernet/sing/common/metadata"
	singservice "github.com/sagernet/sing/service"
)

func publishTestPolicy(t *testing.T, svc *SingboxService, data []byte, revoke func(netip.Addr, string) bool) {
	t.Helper()
	run := svc.embeddedRun
	state := &ConfigReconcileState{}
	_, err := svc.reloadConfig(func() (*coreLaunchConfig, error) {
		plan, err := svc.checkCoreLaunch(&coreConfigSnapshot{Data: data, BaseDigest: run.snapshot.BaseDigest})
		if err != nil {
			return nil, err
		}
		var diff DeviceConfigChanges
		if err = svc.planPublication(plan, run.snapshot, &diff, state); err != nil {
			return nil, err
		}
		if diff.Restart {
			return nil, errors.New("unexpected restart")
		}
		plan.publication.revoke = revoke
		return plan, nil
	})
	if err != nil || state.Applied != "hot" || svc.embeddedRun != run {
		t.Fatalf("live publication: %v %+v", err, state)
	}
}

func TestLivePolicyDNSAndSelection(t *testing.T) {
	cachePath := filepath.Join(t.TempDir(), "policy.db")
	render := func(n int) []byte {
		return fmt.Appendf(nil, `{
        "log":{"level":"error"},"experimental":{"cache_file":{"enabled":true,"path":%q,"store_dns":true}},
        "outbounds":[{"type":"direct","tag":"first"},{"type":"direct","tag":"second"},{"type":"selector","tag":"group","outbounds":["first","second"]}],
        "route":{"final":"group","default_domain_resolver":"hosts"},
        "dns":{"servers":[{"type":"hosts","tag":"hosts","predefined":{"fixture.invalid":"192.0.2.%d"}},{"type":"fakeip","tag":"fake","inet4_range":"198.18.0.0/15"}],"final":"hosts","rules":[{"domain":"pool.invalid","server":"fake"}]}
    }`, cachePath, n)
	}
	svc := startRuleTestCore(t, string(render(1)), false)
	core := svc.embeddedRun.instance.(*embeddedLibraryInstance)
	dns := singservice.FromContext[adapter.DNSRouter](core.ctx)
	lookup := func(domain string) netip.Addr {
		t.Helper()
		ips, err := dns.Lookup(context.Background(), domain, adapter.DNSQueryOptions{})
		if err != nil || len(ips) != 1 {
			t.Fatalf("hosts lookup failed: %v (%d addresses)", err, len(ips))
		}
		return ips[0]
	}
	if lookup("fixture.invalid") != netip.MustParseAddr("192.0.2.1") {
		t.Fatal("initial hosts")
	}
	transports := singservice.FromContext[adapter.DNSTransportManager](core.ctx)
	fake := transports.FakeIP()
	if fake == nil {
		t.Fatal("missing fakeip pool")
	}
	if err := svc.SelectProxy("group", "second"); err != nil {
		t.Fatal(err)
	}
	for n := 2; n <= 4; n++ {
		publishTestPolicy(t, svc, render(n), nil)
		if lookup("fixture.invalid") != netip.MustParseAddr(fmt.Sprintf("192.0.2.%d", n)) || fake != transports.FakeIP() {
			t.Fatal("stale DNS cache or lost FakeIP pool")
		}
		group, _ := core.Outbound().Outbound("group")
		if group.(adapter.OutboundGroup).Selected("tcp").Tag() != "second" {
			t.Fatal("lost manual selector")
		}
	}
	old := core.Router()
	saved, _ := os.ReadFile(svc.paths.AppliedCoreConfigPath())
	failure := errors.New("synthetic fsync failure")
	if err := core.replacePolicy(render(5), func() error { return failure }, nil, nil); !errors.Is(err, failure) {
		t.Fatalf("persist not reached: %v", err)
	}
	bad := bytes.Replace(render(6), []byte(`"final":"group"`), []byte(`"final":"missing"`), 1)
	if err := core.replacePolicy(bad, func() error { t.Fatal("persisted invalid policy"); return nil }, nil, nil); err == nil {
		t.Fatal("bad candidate accepted")
	}
	current, _ := os.ReadFile(svc.paths.AppliedCoreConfigPath())
	if !bytes.Equal(saved, current) || core.Router() != old || lookup("fixture.invalid") != netip.MustParseAddr("192.0.2.4") {
		t.Fatal("failed candidate became active")
	}
}

func TestLivePolicyEnvelope(t *testing.T) {
	const initial = `{"inbounds":[{"type":"mixed","listen_port":8081}],"dns":{"servers":[{"type":"fakeip","tag":"fake","inet4_range":"198.18.0.0/15"}]},"route":{"final":"direct"},"outbounds":[]}`
	for _, pair := range [][2]string{{"8081", "8082"}, {"198.18", "198.19"}, {"mixed", "tun"}, {`"outbounds"`, `"endpoints"`}, {`"final":"direct"`, `"rules":[{"clash_mode":"new"}]`}} {
		ok, err := samePolicyEnvelope([]byte(initial), []byte(strings.Replace(initial, pair[0], pair[1], 1)))
		if ok || err != nil {
			t.Errorf("unsafe envelope: %s (%v)", pair[0], err)
		}
	}
}

func TestLivePolicyMacResolverTakeover(t *testing.T) {
	for server, want := range map[string]bool{`{"type":"local","tag":"local"}`: false, `{"type":"udp","tag":"remote","server":"192.0.2.53"}`: true} {
		data := fmt.Appendf(nil, `{"inbounds":[{"type":"tun","address":["172.19.0.1/30"],"auto_route":true}],"dns":{"servers":[%s]}}`, server)
		active, err := darwinTakesOverDNS(data)
		if err != nil || active != want {
			t.Errorf("macOS DNS takeover=%t, want %t: %v", active, want, err)
		}
	}
}

func TestLivePolicySystemDependencies(t *testing.T) {
	for _, key := range []string{"route_address_set", "route_exclude_address_set"} {
		for _, v := range []string{`"geo"`, `["geo"]`} {
			config := fmt.Appendf(nil, `{"inbounds":[{"type":"tun","%s":%s}],"route":{"final":"a"}}`, key, v)
			if ok, err := samePolicyEnvelope(config, bytes.Replace(config, []byte(`"a"`), []byte(`"b"`), 1)); ok || err != nil {
				t.Errorf("TUN %s: %v %v", key, ok, err)
			}
		}
	}
	base := []byte(`{}`)
	wifi := []byte(`{"route":{"rule_set":[{"type":"inline","tag":"geo","rules":[{"wifi_ssid":"fixture"}]}]}}`)
	for _, tc := range []struct {
		old, next     []byte
		running, want bool
	}{
		{base, wifi, false, false}, {wifi, base, true, true}, {wifi, base, false, true}, {base, wifi, true, true},
		{[]byte(`{"dns":{"servers":[{"type":"fakeip"}]}}`), []byte(`{"dns":{"servers":[{"type":"local"},{"type":"fakeip"}]}}`), false, false},
		{[]byte(`{"dns":{"servers":[{"type":"fakeip","tag":"pool"}]}}`), []byte(`{"dns":{"servers":[{"type":"local"},{"type":"fakeip","tag":"pool"}]}}`), false, true},
	} {
		if got, err := compatiblePolicy(tc.old, tc.next, tc.running); err != nil || got != tc.want {
			t.Errorf("compatible: got %t want %t (%v)", got, tc.want, err)
		}
	}
}

type testPolicyHandle struct {
	tracker tun.FlowTracker
	closed  bool
}

func (h *testPolicyHandle) CloseFlow() {
	if !h.closed {
		h.closed = true
		h.tracker.CloseFlow(tun.FlowCloseReset)
	}
}

func TestLivePolicyTracksDeviceFlows(t *testing.T) {
	render := func(n int) []byte {
		return fmt.Appendf(nil, `{"log":{"disabled":true},"outbounds":[{"type":"direct","tag":"d%d"}]}`, n)
	}
	svc := startRuleTestCore(t, string(render(0)), false)
	core := svc.embeddedRun.instance.(*embeddedLibraryInstance)
	router := singservice.FromContext[adapter.Router](core.ctx)
	src := netip.MustParseAddrPort("192.0.2.22:0")
	verdict := adapter.JudgeFlow(router, adapter.InboundContext{Inbound: "tun-in", InboundType: "tun"}, 1, src, netip.MustParseAddrPort("198.51.100.3:0"), nil)
	if verdict.Action != tun.ActionFlow || verdict.NewTracker == nil {
		t.Fatalf("missing ICMP tracker: %v", verdict.Action)
	}
	attach := func() *testPolicyHandle {
		h := &testPolicyHandle{tracker: verdict.NewTracker()}
		h.tracker.AttachFlow(h)
		return h
	}
	live := attach()
	defer live.CloseFlow()
	live.tracker.CountForward(64)
	publishTestPolicy(t, svc, render(1), nil)
	if live.closed {
		t.Fatal("unrelated publish retired a live flow")
	}
	live.tracker.CountReverse(64)
	if late := attach(); !late.closed {
		late.CloseFlow()
		t.Fatal("stale handoff survived")
	}
	publishTestPolicy(t, svc, render(2), func(addr netip.Addr, inbound string) bool { return addr == src.Addr() && inbound == "tun-in" })
	if !live.closed {
		t.Fatal("device flow survived revocation")
	}
}

func TestLivePolicyPermanentDialers(t *testing.T) {
	render := func(n int) []byte {
		return fmt.Appendf(nil, `{"log":{"disabled":true},"route":{"final":"exit","default_domain_resolver":"resolver%[1]d"},"outbounds":[{"type":"direct","tag":"exit"}],"dns":{"servers":[{"type":"hosts","tag":"resolver%[1]d","predefined":{"fixture.invalid":"192.0.2.%[1]d"}}],"final":"resolver%[1]d"}}`, n)
	}
	svc := startRuleTestCore(t, string(render(1)), false)
	core := svc.embeddedRun.instance.(*embeddedLibraryInstance)
	dns := singservice.FromContext[adapter.DNSRouter](core.ctx)
	permanent := singservice.FromContext[adapter.OutboundManager](core.ctx)
	detour := dialer.NewDetour(permanent, "exit", true).(*dialer.DetourDialer)
	defaults, err := dialer.NewDNSQueryOptions(core.ctx, nil, true)
	if err != nil {
		t.Fatal(err)
	}
	explicit, err := dialer.NewDNSQueryOptions(core.ctx, &option.DomainResolveOptions{Server: "resolver1"}, true)
	if err != nil {
		t.Fatal(err)
	}
	previous, release, commit := core.PinProbeOutbounds()
	defer release()
	old, err := detour.Dialer()
	if err != nil || old != detour || detour.Upstream() != nil {
		t.Fatalf("initial detour: %v", err)
	}
	publishTestPolicy(t, svc, render(2), nil)
	if commit(func() { t.Fatal("stale history write") }) {
		t.Fatal("stale probe")
	}
	current, err := detour.Dialer()
	if err != nil || current != detour || detour.Upstream() != nil || core.Outbound().Default() == previous.Default() {
		t.Fatalf("wrong detour after update: %v", err)
	}
	if core.Network().DefaultOptions().DomainResolver != "resolver2" {
		t.Fatal("stale network defaults")
	}
	ips, err := dns.Lookup(t.Context(), "fixture.invalid", defaults)
	if err != nil || len(ips) != 1 || ips[0] != netip.MustParseAddr("192.0.2.2") {
		t.Fatalf("stale resolver: %v", err)
	}
	if _, err := dns.Lookup(t.Context(), "fixture.invalid", explicit); err == nil {
		t.Fatal("removed explicit resolver silently fell back")
	}
	publishTestPolicy(t, svc, render(1), nil)
	if commit(func() { t.Fatal("ABA probe wrote history") }) {
		t.Fatal("ABA")
	}
}

func TestLivePolicyConcurrentProbes(t *testing.T) {
	for _, group := range []bool{false, true} {
		t.Run(fmt.Sprint(group), func(t *testing.T) {
			const config = `{"log":{"disabled":true},"outbounds":[{"type":"direct","tag":"exit"},{"type":"selector","tag":"group","outbounds":["exit"]}]}`
			svc := startRuleTestCore(t, config, false)
			core := svc.embeddedRun.instance.(*embeddedLibraryInstance)
			history := singservice.PtrFromContext[urltest.HistoryStorage](core.ctx)
			if history == nil {
				t.Fatal("missing probe history")
			}
			// Plain HTTP would be rewritten to the public default probe. Hold
			// a loopback TLS handshake until the old policy is retired.
			listener, err := net.Listen("tcp", "127.0.0.1:0")
			if err != nil {
				t.Fatal(err)
			}
			defer listener.Close()
			target := "https://" + listener.Addr().String()
			started, done := make(chan struct{}), make(chan struct{})
			go func() {
				conn, err := listener.Accept()
				if err != nil {
					return
				}
				defer conn.Close()
				close(started)
				<-done
			}()
			unblock := sync.OnceFunc(func() { close(done) })
			defer unblock()
			result := make(chan error, 1)
			go func() {
				if group {
					_, err := svc.ProbeGroupDelay(t.Context(), "group", target, 10*time.Second)
					result <- err
				} else {
					_, err := svc.ProbeProxyDelay(t.Context(), "exit", target, 10*time.Second)
					result <- err
				}
			}()
			select {
			case <-started:
			case err := <-result:
				t.Fatalf("probe ended early: %v", err)
			case <-time.After(5 * time.Second):
				t.Fatal("probe not started")
			}
			publishTestPolicy(t, svc, []byte(strings.Replace(config, "exit", "new", 2)), nil)
			history.StoreURLTestHistory("exit", &adapter.URLTestHistory{Time: time.Now(), Delay: 789})
			unblock()
			if err := <-result; !errors.Is(err, ErrCoreNotReady) {
				t.Fatalf("stale probe returned %v", err)
			}
			if got := history.LoadURLTestHistory("exit"); got == nil || got.Delay != 789 {
				t.Fatal("stale probe overwrote history")
			}
		})
	}
}

func TestLivePolicyExposureRetry(t *testing.T) {
	const config = `{"log":{"disabled":true},"outbounds":[{"type":"direct","tag":"old"}]}`
	svc := startRuleTestCore(t, config, false)
	core := svc.embeddedRun.instance.(*embeddedLibraryInstance)
	old := core.Router()
	calls := 0
	svc.SetStartHooks(nil, func(context.Context) error {
		calls++
		if core.Router() == old {
			t.Fatal("sync before publication")
		}
		if calls == 1 {
			return errors.New("transient")
		}
		return nil
	})
	data := []byte(strings.Replace(config, "old", "new", 1))
	state := &ConfigReconcileState{}
	attempt := func() error {
		_, err := svc.reloadConfig(func() (*coreLaunchConfig, error) {
			run := svc.embeddedRun
			plan, err := svc.checkCoreLaunch(&coreConfigSnapshot{Data: data, BaseDigest: run.snapshot.BaseDigest})
			if err != nil {
				return nil, err
			}
			return plan, svc.planPublication(plan, run.snapshot, &DeviceConfigChanges{}, state)
		})
		return err
	}
	if err := attempt(); !errors.Is(err, errLiveExposureSync) || !svc.embeddedRun.pendingExposureSync {
		t.Fatalf("lost sync retry: %v", err)
	}
	current := core.Router()
	if err := attempt(); err != nil || svc.embeddedRun.pendingExposureSync || calls != 2 || state.Applied != "hot" || core.Router() != current {
		t.Fatalf("retry reapplied policy: %v calls=%d", err, calls)
	}
}

func TestLivePolicyRetiredDirectLazyResolver(t *testing.T) {
	const initial = `{"log":{"disabled":true},"outbounds":[{"type":"direct","tag":"original","domain_resolver":"retired"}],"dns":{"servers":[{"type":"hosts","tag":"retired","predefined":{"old.invalid":"127.0.0.1"}}]}}`
	const replacement = `{"log":{"disabled":true},"outbounds":[{"type":"direct","tag":"replacement"}],"dns":{"servers":[{"type":"hosts","tag":"active","predefined":{"new.invalid":"127.0.0.1"}}]}}`
	svc := startRuleTestCore(t, initial, false)
	core := svc.embeddedRun.instance.(*embeddedLibraryInstance)
	previous, release, _ := core.PinProbeOutbounds()
	defer release()
	publishTestPolicy(t, svc, []byte(replacement), nil)
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	ctx, cancel := context.WithTimeout(t.Context(), 3*time.Second)
	defer cancel()
	conn, err := previous.Default().DialContext(ctx, "tcp", M.Socksaddr{Fqdn: "old.invalid", Port: uint16(listener.Addr().(*net.TCPAddr).Port)})
	if err != nil {
		t.Fatalf("retired resolver was lost: %v", err)
	}
	conn.Close()
	core.CloseIdleConnections()
}

func TestLivePolicyClashClearsCurrentDNS(t *testing.T) {
	render := func(n int) []byte {
		return fmt.Appendf(nil, `{"log":{"disabled":true},"experimental":{"clash_api":{"default_mode":"Rule"}},"route":{"rules":[{"clash_mode":"Global","action":"reject"}]},"dns":{"reverse_mapping":true,"servers":[{"type":"hosts","tag":"fixture","predefined":{"fixture.invalid":"192.0.2.%d"}}]}}`, n)
	}
	svc := startRuleTestCore(t, string(render(1)), false)
	core := svc.embeddedRun.instance.(*embeddedLibraryInstance)
	modes := singservice.PtrFromContext[clashmode.Manager](core.ctx)
	if modes == nil {
		t.Fatal("no clash mode manager")
	}
	dns := singservice.FromContext[adapter.DNSRouter](core.ctx)
	publishTestPolicy(t, svc, render(2), nil)
	if _, err := dns.Exchange(t.Context(), new(mdns.Msg).SetQuestion("fixture.invalid.", mdns.TypeA), adapter.DNSQueryOptions{}); err != nil {
		t.Fatal(err)
	}
	ip := netip.MustParseAddr("192.0.2.2")
	if _, ok := dns.LookupReverseMapping(ip); !ok {
		t.Fatal("new reverse mapping missing")
	}
	modes.SetMode("Global")
	if _, ok := dns.LookupReverseMapping(ip); ok || modes.Mode() != "Global" {
		t.Fatal("mode change retained active cache")
	}
}

type pinnedTestManager struct {
	adapter.OutboundManager
	target adapter.Outbound
	refs   int
}

func (m *pinnedTestManager) PinOutbounds() (adapter.OutboundManager, func()) {
	m.refs++
	return m, func() { m.refs-- }
}
func (m *pinnedTestManager) Outbound(tag string) (adapter.Outbound, bool) {
	return m.target, m.target != nil
}

type pinnedTestOutbound struct {
	adapter.Outbound
	fail bool
}

func (o *pinnedTestOutbound) DialContext(context.Context, string, M.Socksaddr) (net.Conn, error) {
	if o.fail {
		return nil, net.ErrClosed
	}
	c, p := net.Pipe()
	p.Close()
	return c, nil
}
func (o *pinnedTestOutbound) ListenPacket(context.Context, M.Socksaddr) (net.PacketConn, error) {
	if o.fail {
		return nil, net.ErrClosed
	}
	return net.ListenPacket("udp4", "127.0.0.1:0")
}

func TestLivePolicyDetourRetainsConnectionPin(t *testing.T) {
	manager := &pinnedTestManager{target: &pinnedTestOutbound{}}
	d := dialer.NewDetour(manager, "target", true).(*dialer.DetourDialer)
	stable, err := d.Dialer()
	if err != nil || stable != d || d.Upstream() != nil || manager.refs != 0 {
		t.Fatal("unsafe detour unwrapping")
	}
	tcp, err := stable.DialContext(t.Context(), "tcp", M.Socksaddr{})
	if err != nil {
		t.Fatal(err)
	}
	defer tcp.Close()
	udp, err := stable.ListenPacket(t.Context(), M.Socksaddr{})
	if err != nil {
		t.Fatal(err)
	}
	defer udp.Close()
	if manager.refs != 2 {
		t.Fatalf("lost connection pins: %d", manager.refs)
	}
	manager.target = &pinnedTestOutbound{fail: true}
	if _, err := stable.DialContext(t.Context(), "tcp", M.Socksaddr{}); !errors.Is(err, net.ErrClosed) {
		t.Fatal("reused old dialer")
	}
	if _, err := stable.ListenPacket(t.Context(), M.Socksaddr{}); !errors.Is(err, net.ErrClosed) || manager.refs != 2 {
		t.Fatal("failed dial leaked a pin")
	}
	tcp.Close()
	tcp.Close()
	if manager.refs != 1 {
		t.Fatal("tcp release was not idempotent")
	}
	udp.Close()
	udp.Close()
	if manager.refs != 0 {
		t.Fatal("udp release was not idempotent")
	}
	manager.target = nil
	if _, err := d.Dialer(); err == nil || manager.refs != 0 {
		t.Fatal("failed lookup leaked a pin")
	}
}

type reentrantFlowTracker struct {
	adapter.ConnectionTracker
	closes int
}

func (t *reentrantFlowTracker) RoutedFlow(context.Context, adapter.InboundContext, adapter.Rule, adapter.Outbound) tun.FlowTracker {
	return &closeOnAttach{owner: t}
}

type closeOnAttach struct {
	tun.FlowTracker
	owner *reentrantFlowTracker
}

func (t *closeOnAttach) AttachFlow(handle tun.FlowHandle) { handle.CloseFlow() }
func (t *closeOnAttach) CloseFlow(tun.FlowCloseReason)    { t.owner.closes++ }

type silentFlowHandle struct{ closed bool }

func (h *silentFlowHandle) CloseFlow() { h.closed = true }

func TestLivePolicyBypassReentrantClose(t *testing.T) {
	const config = `{"log":{"disabled":true},"outbounds":[{"type":"direct","tag":"exit"}],"route":{"rules":[{"inbound":"tun-in","action":"bypass","outbound":"exit"}]}}`
	svc := startRuleTestCore(t, config, false)
	core := svc.embeddedRun.instance.(*embeddedLibraryInstance)
	router := singservice.FromContext[adapter.Router](core.ctx)
	judge := func() tun.FlowVerdict {
		verdict := adapter.JudgeFlow(router, adapter.InboundContext{Inbound: "tun-in", InboundType: "tun"}, 1, netip.MustParseAddrPort("192.0.2.1:0"), netip.MustParseAddrPort("198.51.100.2:0"), nil)
		if verdict.Action != tun.ActionBypass || verdict.NewTracker == nil {
			t.Fatal("missing bypass tracker")
		}
		return verdict
	}
	silent := &silentFlowHandle{}
	old := judge().NewTracker()
	old.AttachFlow(silent)
	pending := judge()
	watcher := &reentrantFlowTracker{}
	core.Router().AppendTracker(watcher)
	h := &testPolicyHandle{tracker: judge().NewTracker()}
	done := make(chan struct{})
	go func() { h.tracker.AttachFlow(h); close(done) }()
	select {
	case <-done:
	case <-time.After(2 * time.Second):
		t.Fatal("deadlock during synchronous CloseFlow")
	}
	h.tracker.CloseFlow(tun.FlowCloseReset)
	if watcher.closes != 1 {
		t.Fatalf("reentrant close count %d", watcher.closes)
	}
	publishTestPolicy(t, svc, []byte(strings.ReplaceAll(config, "exit", "new")), func(netip.Addr, string) bool { return true })
	if !silent.closed {
		t.Fatal("bypass flow was not revoked")
	}
	late := &silentFlowHandle{}
	pending.NewTracker().AttachFlow(late)
	if !late.closed {
		t.Fatal("stale bypass handoff")
	}
}
