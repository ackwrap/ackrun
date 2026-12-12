package service

import (
	"bytes"
	"context"
	"fmt"
	"os"
	"strings"
	"testing"

	"github.com/sagernet/sing-box/adapter"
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
		{"inbound":["tun-in"],"process_name":["ackwrap","ackwrap.exe","other-app"],"action":"bypass","outbound":"direct"},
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
	if len(rules) != 2 || !bytes.Contains(run.config, []byte(`"ackwrap"`)) ||
		!rules[1].Match(&adapter.InboundContext{Domain: "keep.invalid"}) {
		t.Fatal("own bypass or independent non-process rule was lost")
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
