package service

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"net/netip"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/sagernet/sing-box/adapter"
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
	if err := core.replacePolicy(render(5), func() error { return failure }, nil); !errors.Is(err, failure) {
		t.Fatalf("persist not reached: %v", err)
	}
	bad := bytes.Replace(render(6), []byte(`"final":"group"`), []byte(`"final":"missing"`), 1)
	if err := core.replacePolicy(bad, func() error { t.Fatal("persisted invalid policy"); return nil }, nil); err == nil {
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
