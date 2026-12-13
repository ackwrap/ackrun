package service

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"runtime"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/ackwrap/ackrun/internal/model"
	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/experimental/clashmode"
	singservice "github.com/sagernet/sing/service"
)

func startRuleTestCore(t *testing.T, config string, openWrt bool) *SingboxService {
	t.Helper()
	svc := newEmbeddedServiceFixture(t, config, NewEmbeddedCore())
	svc.dnsmasqSupported = func() bool { return openWrt }
	if _, err := svc.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _, _ = svc.Shutdown() })
	return svc
}

func reloadTestRules(t *testing.T, svc *SingboxService, config string) {
	t.Helper()
	if err := os.WriteFile(svc.paths.ConfigPath, []byte(config), 0600); err != nil {
		t.Fatal(err)
	}
	if _, err := svc.ReloadConfig(); err != nil {
		t.Fatal(err)
	}
}

func TestRuleReloadFirstReferenceToUnusedSet(t *testing.T) {
	const prefix = `{"log":{"disabled":true},"route":{"rule_set":[{"type":"inline","tag":"rs","rules":[{"domain":["sample.invalid"]}]}],"rules":`
	svc := startRuleTestCore(t, prefix+`[]}}`, false)
	started := svc.embeddedRun
	reloadTestRules(t, svc, prefix+`[{"rule_set":"rs","action":"reject"}]}}`)
	active := svc.embeddedRun
	if active == started {
		t.Fatal("kept an instance with an already discarded rule set")
	}
	rules := active.instance.(*embeddedLibraryInstance).Router().Rules()
	if len(rules) != 1 || !rules[0].Match(&adapter.InboundContext{Domain: "sample.invalid"}) {
		t.Fatal("the newly referenced rule set did not match")
	}
	reloadTestRules(t, svc, prefix+`[{"type":"logical","mode":"or","rules":[{"rule_set":["rs"]},{"domain":"other.invalid"}],"action":"reject"}]}}`)
	if svc.embeddedRun != active {
		t.Fatal("reusing a live rule set restarted the core")
	}
}

func TestRuleReloadProcessPlatforms(t *testing.T) {
	const prefix = `{"log":{"disabled":true},"dns":{"servers":[{"type":"local","tag":"local"}],"rules":`
	const next = prefix + `[{"process_name":["desktop-app"],"action":"reject"}]}}`
	for _, platform := range []string{"desktop", "openwrt"} {
		t.Run(platform, func(t *testing.T) {
			openWrt := platform == "openwrt"
			svc := startRuleTestCore(t, prefix+`[]}}`, openWrt)
			initial := svc.embeddedRun
			reloadTestRules(t, svc, next)
			run := svc.embeddedRun
			if (run == initial) != openWrt {
				t.Fatal("only desktop should restart to enable the process searcher")
			}
			if run.instance.(*embeddedLibraryInstance).Router().NeedFindProcess() == openWrt ||
				bytes.Contains(run.config, []byte("desktop-app")) == openWrt {
				t.Fatal("wrong runtime process policy")
			}
			snapshot, err := readAppliedCoreConfig(svc.paths)
			if err != nil || snapshot == nil || string(snapshot.Data) != next {
				t.Fatalf("desktop policy not preserved in the portable snapshot: %v", err)
			}
		})
	}
}

func TestOpenWrtProcessPolicyPreservesOwnBypass(t *testing.T) {
	const config = `{"route":{"find_process":true,"rules":[
		{"inbound":["tun-in"],"process_name":["ackwrap","ackwrap.exe","local-service"],"action":"bypass","outbound":"direct"},
		{"inbound":["tun-in"],"process_name":"other-app","action":"bypass","outbound":"direct"},
		{"process_name":"other-app","domain":"ignored.invalid","action":"reject"},
		{"type":"logical","mode":"and","rules":[{"process_path":"/bin/other-app"},{"domain":"ignored.invalid"}],"action":"reject"},
		{"type":"logical","mode":"or","rules":[{"process_path_regex":"other-app"},{"domain":"keep.invalid"}],"action":"reject"}
	]}}`
	svc := startRuleTestCore(t, config, true)
	run := svc.embeddedRun
	if bytes.Contains(run.config, []byte("other-app")) || bytes.Contains(run.config, []byte("ignored.invalid")) {
		t.Fatal("a desktop rule survived or became broader")
	}
	rules := run.instance.(*embeddedLibraryInstance).Router().Rules()
	if len(rules) != 2 || !bytes.Contains(run.config, []byte(`"ackwrap"`)) || !bytes.Contains(run.config, []byte(`"local-service"`)) ||
		!rules[1].Match(&adapter.InboundContext{Domain: "keep.invalid"}) {
		t.Fatal("own bypass or independent non-process rule was lost")
	}
}

func TestOpenWrtLegacyAppliedProcessExclusions(t *testing.T) {
	for _, action := range []string{"", "route"} {
		t.Run("action="+action, func(t *testing.T) {
			field := ""
			if action != "" {
				field = fmt.Sprintf(`"action":%q,`, action)
			}
			data := fmt.Appendf(nil, `{"outbounds":[{"type":"direct","tag":"direct"}],"route":{"rules":[
				{%s"inbound":["tun-in"],"process_name":["ackwrap","ackwrap.exe","easytier-core","local-service"],"outbound":"direct"},
				{"inbound":"tun-in","process_name":["ackwrap","unrelated-app"],"outbound":"direct"},
				{"inbound":"tun-in","process_name":["ackwrap","ackwrap.exe","conditional-app"],"domain":"example.invalid","outbound":"direct"}
			]}}`, field)
			svc := newEmbeddedServiceFixture(t, `{}`, NewEmbeddedCore())
			svc.dnsmasqSupported = func() bool { return true }
			if err := writeAppliedCoreConfig(svc.paths, &coreConfigSnapshot{Data: data, BaseDigest: coreConfigDigest(data)}); err != nil {
				t.Fatal(err)
			}
			if _, err := svc.Start(); err != nil {
				t.Fatal(err)
			}
			defer svc.Shutdown()
			runtime := svc.embeddedRun.config
			if !bytes.Contains(runtime, []byte("easytier-core")) || !bytes.Contains(runtime, []byte("local-service")) ||
				bytes.Contains(runtime, []byte("unrelated-app")) || bytes.Contains(runtime, []byte("conditional-app")) {
				t.Fatal("legacy TUN exclusions were lost or desktop process routing survived")
			}
			if !bytes.Equal(svc.embeddedRun.snapshot.Data, data) {
				t.Fatal("runtime filtering modified the portable snapshot")
			}
		})
	}
}

func TestOpenWrtGeneratedTrafficExclusions(t *testing.T) {
	content, db := geoSourceTestService(t)
	generator := NewConfigGeneratorService(db, content.paths)
	settings, err := db.GetTrafficBypassSettings()
	if err != nil {
		t.Fatal(err)
	}
	settings.Rules = append(settings.Rules, model.TrafficBypassRule{Type: "process_name", Value: "local-service"})
	if err := db.SetTrafficBypassSettings(settings); err != nil {
		t.Fatal(err)
	}
	for _, auto := range []bool{false, true} {
		rules, err := generator.defaultBypassRules(auto)
		if err != nil {
			t.Fatal(err)
		}
		data, err := json.Marshal(map[string]any{"route": map[string]any{"rules": rules}})
		if err != nil {
			t.Fatal(err)
		}
		core := startRuleTestCore(t, string(data), true)
		_, opts, err := decodeEmbeddedOptions(t.Context(), core.embeddedRun.config)
		if err != nil {
			t.Fatal(err)
		}
		count := 0
		for _, r := range opts.Route.Rules {
			names := r.DefaultOptions.ProcessName
			if len(names) == 0 {
				continue
			}
			count++
			for _, name := range []string{"ackwrap", "easytier-core", "local-service"} {
				if !slices.Contains(names, name) {
					t.Fatalf("auto_redirect=%t lost exclusion %q", auto, name)
				}
			}
		}
		if (!auto && count != 1) || (auto && count != 2) {
			t.Fatalf("auto_redirect=%t got %d process bypasses", auto, count)
		}
	}
}

func TestOpenWrtProcessPolicyInInlineSets(t *testing.T) {
	const config = `{"route":{"rule_set":[
		{"tag":"desktop","rules":[{"process_name":"desktop-app"}]},
		{"tag":"mixed","rules":[{"process_path":"/bin/desktop-app"},{"domain":"keep.invalid"}]}
	],"rules":[
		{"rule_set":"desktop","action":"reject"},
		{"rule_set":["desktop","mixed"],"action":"reject"},
		{"rule_set":"mixed","invert":true,"action":"reject"},
		{"type":"logical","mode":"and","invert":true,"rules":[{"type":"logical","mode":"or",
			"rules":[{"process_name":"desktop-app"},{"domain":"ignored.invalid"}]}],"action":"reject"}
	]}}`
	svc := startRuleTestCore(t, config, true)
	router := svc.embeddedRun.instance.(*embeddedLibraryInstance).Router()
	rules := router.Rules()
	if router.NeedFindProcess() || len(rules) != 1 || !rules[0].Match(&adapter.InboundContext{Domain: "keep.invalid"}) ||
		rules[0].Match(&adapter.InboundContext{Domain: "other.invalid"}) {
		t.Fatal("ignoring desktop process conditions changed unrelated inline rules")
	}
}

func TestRuleReloadDNSFailureRestoresRoute(t *testing.T) {
	const previous = `{"route":{"rules":[{"domain":"old.invalid","action":"reject"}]},
		"dns":{"servers":[{"type":"local","tag":"local"}]}}`
	const next = `{"route":{"rules":[{"domain":"new.invalid","action":"reject"}]},
		"dns":{"servers":[{"type":"local","tag":"local"}],"rules":[{"domain":"new.invalid","server":"missing"}]}}`
	svc := startRuleTestCore(t, previous, false)
	core := svc.embeddedRun.instance.(*embeddedLibraryInstance)
	if err := core.hotReloadRules([]byte(previous), []byte(next), true, true); err == nil {
		t.Fatal("DNS replacement with an unknown server succeeded")
	}
	rules := core.Router().Rules()
	if len(rules) != 1 || !rules[0].Match(&adapter.InboundContext{Domain: "old.invalid"}) {
		t.Fatal("failed DNS replacement left the new route active")
	}
}

func TestRuleReloadSnapshotFailureRestoresLiveRules(t *testing.T) {
	config := func(domain, ip string) string {
		return fmt.Sprintf(`{"log":{"disabled":true},"route":{"rules":[{"domain":"%s","action":"reject"}]},
			"dns":{"servers":[{"type":"local","tag":"local"}],"rules":[
			{"domain":"answer.invalid","action":"predefined","answer":["answer.invalid. 60 IN A %s"]}]}}`, domain, ip)
	}
	before, after := config("old.invalid", "192.0.2.1"), config("new.invalid", "192.0.2.2")
	svc := startRuleTestCore(t, before, false)
	live := svc.embeddedRun
	instance := live.instance.(*embeddedLibraryInstance)
	check := func(domain, ip, expected string) {
		t.Helper()
		if svc.embeddedRun != live || string(live.config) != expected || string(live.snapshot.Data) != expected {
			t.Fatal("live instance and published configuration diverged")
		}
		rules := instance.Router().Rules()
		if len(rules) != 1 || !rules[0].Match(&adapter.InboundContext{Domain: domain}) {
			t.Fatal("unexpected active route rule")
		}
		dns := singservice.FromContext[adapter.DNSRouter](instance.ctx)
		result, err := dns.Lookup(context.Background(), "answer.invalid", adapter.DNSQueryOptions{})
		if err != nil || len(result) != 1 || result[0].String() != ip {
			t.Fatalf("unexpected DNS result %v: %v", result, err)
		}
	}
	// Force the atomic rename to fail even when tests run as root.
	path := svc.paths.AppliedCoreConfigPath()
	if err := os.Rename(path, path+".original"); err != nil {
		t.Fatal(err)
	}
	if err := os.Mkdir(path, 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(svc.paths.ConfigPath, []byte(after), 0600); err != nil {
		t.Fatal(err)
	}
	if _, err := svc.ReloadConfig(); err == nil || !strings.Contains(err.Error(), "save applied configuration") {
		t.Fatalf("expected publication failure, got %v", err)
	}
	check("old.invalid", "192.0.2.1", before)
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	if err := os.Rename(path+".original", path); err != nil {
		t.Fatal(err)
	}
	if _, err := svc.ReloadConfig(); err != nil {
		t.Fatal(err)
	}
	check("new.invalid", "192.0.2.2", after)
}

type ruleReloadFixture struct{ embeddedInstanceFixture }

func (ruleReloadFixture) hotReloadRules([]byte, []byte, bool, bool) error { return nil }

type failedRuleRollback struct {
	embeddedInstanceFixture
	live       []byte
	fail       bool
	failDNS    bool
	calls      int
	route, dns bool
}

func (r *failedRuleRollback) hotReloadRules(_, next []byte, route, dns bool) error {
	r.calls++
	r.route, r.dns = route, dns
	if r.fail && bytes.Contains(next, []byte("old.invalid")) {
		return errors.New("injected rollback failure")
	}
	r.live = next
	if r.failDNS && route && dns {
		return errors.Join(errors.New("injected DNS failure"), errRouteRollback)
	}
	return nil
}

const (
	rollbackOld  = `{"route":{"rules":[{"domain":"old.invalid","action":"reject"}]},"dns":{"rules":[]}}`
	rollbackNext = `{"route":{"rules":[{"domain":"new.invalid","action":"reject"}]},"dns":{"rules":[{"domain":"new.invalid","action":"reject"}]}}`
)

func TestRuleReloadInterruptedFallbackRepairsPreviousRevision(t *testing.T) {
	instance := &failedRuleRollback{live: []byte(rollbackOld), failDNS: true}
	svc := newEmbeddedServiceFixture(t, rollbackOld, embeddedCoreFixture{
		newInstance: func([]byte) (EmbeddedCoreInstance, error) { return instance, nil },
	})
	if _, err := svc.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _, _ = svc.Shutdown() })
	run := svc.embeddedRun
	// Simulate a restart preflight failure: the failed swap requested a
	// full restart, but the old instance has not been stopped.
	svc.lifecycleMu.Lock()
	swapped, err := svc.tryHotReloadRules(&coreLaunchConfig{runtimeData: []byte(rollbackNext)})
	svc.lifecycleMu.Unlock()
	if err != nil || swapped || instance.calls != 1 {
		t.Fatalf("expected restart fallback, got swapped=%t, calls=%d, err=%v", swapped, instance.calls, err)
	}
	instance.failDNS = false
	reloadTestRules(t, svc, rollbackOld)
	if svc.embeddedRun != run || string(instance.live) != rollbackOld || instance.calls != 2 {
		t.Fatal("reload of the previous revision skipped repair after an interrupted fallback")
	}
}

func doubleFailureFixture(t *testing.T) (*SingboxService, *failedRuleRollback) {
	t.Helper()
	svc := newEmbeddedServiceFixture(t, rollbackOld, embeddedCoreFixture{
		newInstance: func(data []byte) (EmbeddedCoreInstance, error) {
			return &failedRuleRollback{live: data, fail: true}, nil
		},
	})
	if _, err := svc.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _, _ = svc.Shutdown() })
	run := svc.embeddedRun
	instance := run.instance.(*failedRuleRollback)
	path := svc.paths.AppliedCoreConfigPath()
	if err := os.Rename(path, path+".original"); err != nil {
		t.Fatal(err)
	}
	if err := os.Mkdir(path, 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(svc.paths.ConfigPath, []byte(rollbackNext), 0600); err != nil {
		t.Fatal(err)
	}
	if _, err := svc.ReloadConfig(); err == nil || !strings.Contains(err.Error(), "save applied configuration") ||
		!strings.Contains(err.Error(), "injected rollback failure") {
		t.Fatalf("expected both errors, got %v", err)
	}
	if !svc.IsRunning() || svc.embeddedRun != run || string(instance.live) != rollbackNext || string(run.snapshot.Data) != rollbackOld {
		t.Fatal("lost the live instance or published the failed revision")
	}
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	if err := os.Rename(path+".original", path); err != nil {
		t.Fatal(err)
	}
	instance.calls = 0
	return svc, instance
}

func TestRuleReloadDoubleFailureKeepsCoreAndRetriesRollback(t *testing.T) {
	svc, instance := doubleFailureFixture(t)
	run := svc.embeddedRun
	// The old file and disk snapshot now agree, but the live rules do not.
	if err := os.WriteFile(svc.paths.ConfigPath, []byte(rollbackOld), 0600); err != nil {
		t.Fatal(err)
	}
	if _, err := svc.ReloadConfig(); err == nil || svc.embeddedRun != run {
		t.Fatalf("failed retry returned success or stopped the core: %v", err)
	}
	instance.fail = false
	reloadTestRules(t, svc, rollbackOld)
	if svc.embeddedRun != run || string(instance.live) != rollbackOld {
		t.Fatal("no-op check skipped recovery of unconfirmed rules")
	}
	reloadTestRules(t, svc, rollbackNext)
	if svc.embeddedRun != run || string(instance.live) != rollbackNext || string(run.snapshot.Data) != rollbackNext {
		t.Fatal("subsequent hot reload failed")
	}
}

func TestRuleReloadDoubleFailureCanMoveForward(t *testing.T) {
	for _, tt := range []struct {
		name, target           string
		rollbackFails, restart bool
	}{
		{"retry without rollback window", rollbackNext, false, false},
		{"retry while old rules still fail", rollbackNext, true, false},
		{"repair DNS even when it matches the snapshot", `{"route":{"rules":[{"domain":"third.invalid","action":"reject"}]},"dns":{"rules":[]}}`, true, false},
		{"structural change", `{"outbounds":[{"type":"direct","tag":"direct"}],"route":{"final":"direct"}}`, true, true},
	} {
		t.Run(tt.name, func(t *testing.T) {
			svc, instance := doubleFailureFixture(t)
			run := svc.embeddedRun
			instance.fail = tt.rollbackFails
			reloadTestRules(t, svc, tt.target)
			if tt.restart {
				if svc.embeddedRun == run || instance.calls != 0 {
					t.Fatal("structural reload must not depend on the old rule manager")
				}
			} else if svc.embeddedRun != run || instance.calls != 1 || !instance.route || !instance.dns || string(instance.live) != tt.target {
				t.Fatal("expected one forward replacement of both unconfirmed rule tables")
			}
			snapshot, err := readAppliedCoreConfig(svc.paths)
			if err != nil || snapshot == nil || string(snapshot.Data) != tt.target || string(svc.embeddedRun.config) != tt.target {
				t.Fatalf("new revision was not published: %v", err)
			}
			current := svc.embeddedRun
			active := current.instance.(*failedRuleRollback)
			calls := active.calls
			reloadTestRules(t, svc, tt.target)
			if svc.embeddedRun != current || active.calls != calls {
				t.Fatal("recovery was not cleared after a successful reload")
			}
		})
	}
}

func TestRuleReloadConcurrentNetworkStatus(t *testing.T) {
	config := func(i int) string {
		return fmt.Sprintf(`{"inbounds":[{"type":"tun","address":["192.0.2.1/30"]}],"route":{"rules":[{"domain":"d%d.invalid","action":"reject"}]}}`, i)
	}
	svc := newEmbeddedServiceFixture(t, config(0), embeddedCoreFixture{
		newInstance: func([]byte) (EmbeddedCoreInstance, error) { return ruleReloadFixture{}, nil },
	})
	if _, err := svc.Start(); err != nil {
		t.Fatal(err)
	}
	live := svc.embeddedRun
	defer live.close()
	rt := &RuntimeService{singbox: svc}
	done, stopped := make(chan struct{}), make(chan struct{})
	go func() {
		defer close(stopped)
		for {
			select {
			case <-done:
				return
			default:
				rt.NetworkStatus()
			}
		}
	}()
	defer func() {
		close(done)
		<-stopped
	}()
	for i := 1; i <= 5; i++ {
		reloadTestRules(t, svc, config(i))
		if svc.embeddedRun != live {
			t.Fatal("rule update unexpectedly replaced the core")
		}
	}
}

type deviceDNSReloadStub struct {
	activated [][]string
	restores  int
	missing   bool
}

func (d *deviceDNSReloadStub) Active() bool { return !d.missing }

func (d *deviceDNSReloadStub) Activate(cidrs []string, _ ...string) error {
	d.activated = append(d.activated, slices.Clone(cidrs))
	return nil
}

func (d *deviceDNSReloadStub) Restore() error {
	d.restores++
	return nil
}

func TestRuleReloadDeviceDNSCIDRsForcesRestart(t *testing.T) {
	config := func(cidrs []string, domain string) string {
		t.Helper()
		rawCIDRs, err := json.Marshal(cidrs)
		if err != nil {
			t.Fatal(err)
		}
		return fmt.Sprintf(`{
			"inbounds":[
				{"type":"tun","tag":"tun-in","interface_name":"tun0","address":["172.254.0.1/30"],"auto_route":true,"auto_redirect":true,"auto_redirect_output_mark":"0x2024"},
				{"type":"direct","tag":"%s","listen":"::","listen_port":%d}
			],
			"dns":{"servers":[{"type":"local","tag":"local"}]},
			"route":{"rules":[
				{"inbound":"%s","source_ip_cidr":%s,"action":"hijack-dns"},
				{"domain":%q,"action":"reject"}
			]}
		}`, deviceDNSInboundTag, deviceDNSPort, deviceDNSInboundTag, rawCIDRs, domain)
	}

	t.Run("tryHotReloadRules rejects changed device DNS CIDRs", func(t *testing.T) {
		initial := config([]string{"192.0.2.10/32", "192.0.2.20/32"}, "initial.invalid")
		svc := newEmbeddedServiceFixture(t, initial, embeddedCoreFixture{
			newInstance: func([]byte) (EmbeddedCoreInstance, error) { return ruleReloadFixture{}, nil },
		})
		basePlan, err := svc.prepareCoreLaunch(true)
		if err != nil {
			t.Fatal(err)
		}
		if err := svc.writeCoreRecoveryIntent(recoverRunning); err != nil {
			t.Fatal(err)
		}
		if err := writeAppliedCoreConfig(svc.paths, basePlan.snapshot); err != nil {
			t.Fatal(err)
		}
		deviceCIDRs := slices.Clone(basePlan.network.DeviceDNSCIDRs)
		slices.Sort(deviceCIDRs)
		dns := &deviceDNSReloadStub{missing: true}
		svc.deviceDNS = dns
		svc.embeddedRun = &embeddedRun{
			instance:       ruleReloadFixture{},
			config:         basePlan.runtimeData,
			snapshot:       basePlan.snapshot,
			tun:            basePlan.network.Enabled,
			tunInterface:   basePlan.network.InterfaceName,
			deviceDNSCIDRs: deviceCIDRs,
			releaseLease:   func() {},
		}
		svc.coreStartedAt = time.Now()

		// Reordering the same device DNS CIDRs with an unrelated route rule
		// change keeps the same device DNS set and can hot-reload in place.
		reordered := config([]string{"192.0.2.20/32", "192.0.2.10/32"}, "reordered.invalid")
		if err := os.WriteFile(svc.paths.ConfigPath, []byte(reordered), 0600); err != nil {
			t.Fatal(err)
		}
		plan, err := svc.prepareCoreLaunch(true)
		if err != nil {
			t.Fatal(err)
		}
		if hotReloaded, err := svc.tryHotReloadRules(plan); err != nil || hotReloaded {
			t.Fatalf("must restart to repair a missing device DNS table: hot=%t err=%v", hotReloaded, err)
		}
		dns.missing = false
		svc.runningDeviceIPs = []string{"192.0.2.99/32"}
		if hotReloaded, err := svc.tryHotReloadRules(plan); err != nil || !hotReloaded {
			t.Fatalf("expected hot reload for unchanged device DNS set, got hotReloaded=%t err=%v", hotReloaded, err)
		}
		if !slices.Contains(svc.runningDeviceIPs, "192.0.2.20/32") || slices.Contains(svc.runningDeviceIPs, "192.0.2.99/32") {
			t.Fatal("transition sources did not follow the published rules")
		}
		dns.missing = true
		if unchanged, err := svc.coreReloadUnchanged(plan); err != nil || unchanged {
			t.Fatalf("unchanged config must repair device DNS: unchanged=%t err=%v", unchanged, err)
		}
		dns.missing = false

		for _, tt := range []struct {
			name  string
			cidrs []string
		}{
			{"added", []string{"192.0.2.10/32", "192.0.2.20/32", "192.0.2.30/32"}},
			{"modified", []string{"192.0.2.10/32", "192.0.2.99/32"}},
			{"removed", []string{"192.0.2.10/32"}},
		} {
			t.Run(tt.name, func(t *testing.T) {
				next := config(tt.cidrs, "changed-"+tt.name+".invalid")
				if err := os.WriteFile(svc.paths.ConfigPath, []byte(next), 0600); err != nil {
					t.Fatal(err)
				}
				nextPlan, err := svc.prepareCoreLaunch(true)
				if err != nil {
					t.Fatal(err)
				}
				if unchanged, err := svc.coreReloadUnchanged(nextPlan); err != nil || unchanged {
					t.Fatalf("coreReloadUnchanged(%s) = (%t, %v), want (false, nil)", tt.name, unchanged, err)
				}
				if hotReloaded, err := svc.tryHotReloadRules(nextPlan); err != nil || hotReloaded {
					t.Fatalf("tryHotReloadRules(%s) = (%t, %v), want fallback (false, nil)", tt.name, hotReloaded, err)
				}
			})
		}
	})

	if runtime.GOOS != "linux" {
		t.Run("ReloadConfig restarts and re-activates device DNS", func(t *testing.T) {
			prevFlush := flushSystemDNS
			flushSystemDNS = func() error { return nil }
			t.Cleanup(func() { flushSystemDNS = prevFlush })
			stub := &deviceDNSReloadStub{}
			svc := newEmbeddedServiceFixture(t, config([]string{"192.0.2.10/32"}, "initial.invalid"), embeddedCoreFixture{
				newInstance: func([]byte) (EmbeddedCoreInstance, error) { return ruleReloadFixture{}, nil },
			})
			svc.deviceDNS = stub
			if _, err := svc.Start(); err != nil {
				t.Fatal(err)
			}
			t.Cleanup(func() { _, _ = svc.Shutdown() })
			first := svc.embeddedRun
			if len(stub.activated) != 1 || !slices.Equal(stub.activated[0], []string{"192.0.2.10/32"}) {
				t.Fatalf("unexpected initial device DNS activation: %+v", stub.activated)
			}

			// Unrelated rule change should still hot-reload without restarting.
			reloadTestRules(t, svc, config([]string{"192.0.2.10/32"}, "same-devices.invalid"))
			if svc.embeddedRun != first || len(stub.activated) != 1 {
				t.Fatalf("unrelated rule change restarted core or re-activated device DNS: calls=%d", len(stub.activated))
			}

			for _, tt := range []struct {
				name  string
				cidrs []string
			}{
				{"added", []string{"192.0.2.10/32", "192.0.2.20/32"}},
				{"modified", []string{"192.0.2.10/32", "192.0.2.30/32"}},
				{"removed", []string{"192.0.2.10/32"}},
			} {
				prev := svc.embeddedRun
				prevCalls := len(stub.activated)
				reloadTestRules(t, svc, config(tt.cidrs, tt.name+".invalid"))
				if svc.embeddedRun == prev {
					t.Fatalf("%s device DNS CIDR hot-reloaded in place instead of restarting", tt.name)
				}
				if len(stub.activated) != prevCalls+1 || !slices.Equal(stub.activated[len(stub.activated)-1], tt.cidrs) {
					t.Fatalf("%s device DNS did not re-activate with %v: %+v", tt.name, tt.cidrs, stub.activated)
				}
			}
		})
	}
}

func TestRuleReloadClashModeDependencies(t *testing.T) {
	makeConfig := func(routeRules, dnsRules string) string {
		return fmt.Sprintf(`{"log":{"disabled":true},"route":{"rules":%s},"dns":{"servers":[{"type":"local","tag":"local"}],"rules":%s}}`,
			routeRules, dnsRules)
	}
	svc := startRuleTestCore(t, makeConfig(`[]`, `[]`), false)
	initial := svc.embeddedRun

	// Introducing a new clash_mode in route.rules must trigger a full restart
	// so clashmode.Manager recalculates its mode list.
	reloadTestRules(t, svc, makeConfig(`[{"clash_mode":"Global","domain":"a.invalid","action":"reject"}]`, `[]`))
	afterGlobal := svc.embeddedRun
	if afterGlobal == initial {
		t.Fatal("introducing a new route clash_mode did not restart the core")
	}
	modeMgr := singservice.PtrFromContext[clashmode.Manager](afterGlobal.instance.(*embeddedLibraryInstance).ctx)
	if modeMgr == nil || !slices.Contains(modeMgr.ModeList(), "Global") {
		t.Fatalf("clashmode.Manager missing Global after restart: %v", modeMgr)
	}

	// Reusing an already known clash_mode in route/dns rules should hot-reload in place.
	reloadTestRules(t, svc, makeConfig(
		`[{"type":"logical","mode":"or","rules":[{"clash_mode":"Global"},{"domain":"b.invalid"}],"action":"reject"}]`,
		`[{"clash_mode":"Global","domain":"dns.invalid","action":"reject"}]`,
	))
	if svc.embeddedRun != afterGlobal {
		t.Fatal("reusing an existing clash_mode restarted the core")
	}

	// Introducing a new clash_mode in dns.rules must also trigger a full restart.
	reloadTestRules(t, svc, makeConfig(
		`[{"clash_mode":"Global","domain":"b.invalid","action":"reject"}]`,
		`[{"clash_mode":"Custom","domain":"dns.invalid","action":"reject"}]`,
	))
	afterCustom := svc.embeddedRun
	if afterCustom == afterGlobal {
		t.Fatal("introducing a new DNS clash_mode did not restart the core")
	}
	modeMgr = singservice.PtrFromContext[clashmode.Manager](afterCustom.instance.(*embeddedLibraryInstance).ctx)
	if modeMgr == nil || !slices.Contains(modeMgr.ModeList(), "Custom") {
		t.Fatalf("clashmode.Manager missing Custom after restart: %v", modeMgr)
	}

	// Reusing a clash_mode previously declared only in dns.rules should hot-reload in place.
	reloadTestRules(t, svc, makeConfig(
		`[{"clash_mode":"Custom","domain":"c.invalid","action":"reject"},{"clash_mode":"Global","action":"reject"}]`,
		`[{"clash_mode":"Custom","domain":"dns2.invalid","action":"reject"}]`,
	))
	if svc.embeddedRun != afterCustom {
		t.Fatal("reusing a clash_mode across route and DNS restarted the core")
	}
	reloadTestRules(t, svc, makeConfig(`[{"clash_mode":"Global","action":"reject"}]`, `[]`))
	if svc.embeddedRun == afterCustom {
		t.Fatal("removing the last Custom reference did not restart the core")
	}
	modeMgr = singservice.PtrFromContext[clashmode.Manager](svc.embeddedRun.instance.(*embeddedLibraryInstance).ctx)
	if modeMgr == nil || slices.Contains(modeMgr.ModeList(), "Custom") {
		t.Fatal("deleted mode is still advertised")
	}
}
