package service

import (
	"bytes"
	"errors"
	"net/netip"
	"os"
	"testing"

	"github.com/ackwrap/ackrun/internal/model"
	box "github.com/sagernet/sing-box"
)

type autoPolicyFixture struct{ embeddedInstanceFixture }

func (autoPolicyFixture) replacePolicy(_ []byte, persist func() error, _ func(netip.Addr, string) bool, _ func()) error {
	return persist()
}

func TestAutomaticPublicationAppliesOnlyValidChanges(t *testing.T) {
	core := newEmbeddedServiceFixture(t, `{"inbounds":[]}`, embeddedCoreFixture{newInstance: func([]byte) (EmbeddedCoreInstance, error) { return autoPolicyFixture{}, nil }})
	db, err := openTestStoreErr(t)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	core.store = db
	if err := db.SetProxyMode("rule"); err != nil {
		t.Fatal(err)
	}
	if err := db.SetInboundMode("mixed"); err != nil {
		t.Fatal(err)
	}
	if err := os.Remove(core.paths.ConfigPath); err != nil {
		t.Fatal(err)
	}
	g := NewConfigGeneratorService(db, core.paths, core)
	svc := NewConfigReconcileService(g, nil)
	defer svc.Close()
	settings := NewSettingsService(db)
	settings.SetModeDependencies(core, g)
	svc.SetModeSettings(settings)
	for _, mode := range []string{"direct", "rule"} {
		if err := svc.SetProxyMode(mode); err != nil || svc.State().Status != "idle" {
			t.Fatalf("mode preference announced an unpublished configuration: %v", err)
		}
	}
	svc.reconcile("first")
	if !svc.State().Stopped || svc.State().Status != "succeeded" || core.IsRunning() {
		t.Fatalf("first publication: %+v", svc.State())
	}
	if _, err := core.Start(); err != nil {
		t.Fatal(err)
	}
	defer core.Shutdown()
	if result, err := g.GenerateCurrent(); err != nil || !result.Valid {
		t.Fatalf("manual preview: %v", err)
	}
	routes := NewRouteRuleService(db, core.paths, nil)
	if _, err := routes.Create(&model.RouteRuleRequest{Name: "Block fixture", Enabled: true, RuleType: "domain_suffix", Values: []string{"auto.example"}, Outbound: "block"}); err != nil {
		t.Fatal(err)
	}
	svc.reconcile("rules")
	if svc.State().Status != "succeeded" || svc.State().Applied != "hot" || !core.IsRunning() || !bytes.Contains(core.embeddedRun.config, []byte("auto.example")) {
		t.Fatalf("new rule not live: %+v", svc.State())
	}
	before, err := os.ReadFile(g.paths.AppliedCoreConfigPath())
	if err != nil {
		t.Fatal(err)
	}
	if err := g.Apply("manual.json"); err != nil {
		t.Fatalf("lost preview: %v", err)
	}
	invalid, err := routes.Create(&model.RouteRuleRequest{Name: "Unbound", Enabled: true, RuleType: "domain_suffix", Values: []string{"unbound.example"}, Outbound: "proxy"})
	if err != nil {
		t.Fatal(err)
	}
	svc.reconcile("invalid policy")
	if svc.State().Status != "failed" {
		t.Fatal("unbound proxy was published")
	}
	if after, _ := os.ReadFile(g.paths.AppliedCoreConfigPath()); !bytes.Equal(after, before) || !core.IsRunning() {
		t.Fatal("lost known-good state")
	}
	if _, err := routes.Delete(invalid.ID); err != nil {
		t.Fatal(err)
	}
	if state, err := svc.Resolve(""); err != nil || state.Status != "succeeded" {
		t.Fatalf("retry: %+v %v", state, err)
	}
}

func (svc *ConfigReconcileService) reconcile(reason string) {
	svc.runMu.Lock()
	defer svc.runMu.Unlock()
	_, _, _ = svc.run(reason, false, "")
}

func TestInterruptedManualRetryPreservesSelection(t *testing.T) {
	core := newEmbeddedServiceFixture(t, `{"inbounds":[]}`, embeddedCoreFixture{newInstance: func([]byte) (EmbeddedCoreInstance, error) { return autoPolicyFixture{}, nil }})
	db, err := openTestStoreErr(t)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	core.store = db
	g := NewConfigGeneratorService(db, core.paths, core)
	svc := NewConfigReconcileService(g, nil)
	svc.publish(ConfigReconcileState{Status: "started", Selected: true}, "interrupted")
	svc.Close()
	svc = NewConfigReconcileService(g, nil)
	defer svc.Close()
	if !svc.State().Selected || svc.State().Status != "failed" {
		t.Fatal("lost manual intent")
	}
	state, err := svc.Resolve("")
	if err != nil || !state.Selected || state.Status != "succeeded" {
		t.Fatalf("retry: %+v %v", state, err)
	}
	applied, err := readAppliedCoreConfig(core.paths)
	if err != nil || applied.Manifest != nil {
		t.Fatal("retry regenerated database instead of selected file")
	}
}

func TestRestoreParkedReviewAtPublicationBoundary(t *testing.T) {
	for _, manual := range []ConfigReconcileState{
		{Status: "confirmation_required", Selected: true, Revision: "selection"},
		{Status: "confirmation_required", ProxyMode: "direct", Revision: "mode"},
	} {
		for _, status := range []string{"started", "succeeded", "failed", "confirmation_required"} {
			svc := newConfigReconcileService(nil, nil, 0)
			svc.restore(reconcileRecord{ConfigReconcileState: ConfigReconcileState{Status: status}, Waiting: &manual})
			if svc.State().Revision != manual.Revision || (svc.waiting == nil) != (status == "succeeded") {
				t.Fatalf("lost review at %s", status)
			}
			svc.restore(reconcileRecord{ConfigReconcileState: manual, Queued: true})
			if svc.State().Revision != manual.Revision || svc.waiting == nil || svc.waiting.Error != "interrupted" {
				t.Fatal("lost queued intent")
			}
		}
	}
}

type wifiPolicyFixture struct{ embeddedInstanceFixture }

func (wifiPolicyFixture) replacePolicy([]byte, func() error, func(netip.Addr, string) bool, func()) error {
	return box.ErrPolicyRequiresWiFi
}
func TestLivePolicyDiscoveredWiFiRequiresRestartApproval(t *testing.T) {
	t.Run("explicit review", func(t *testing.T) { checkWiFiRestart(t, false) })
	t.Run("manual restart", func(t *testing.T) { checkWiFiRestart(t, true) })
}

func checkWiFiRestart(t *testing.T, manual bool) {
	core := newEmbeddedServiceFixture(t, `{"inbounds":[]}`, embeddedCoreFixture{newInstance: func([]byte) (EmbeddedCoreInstance, error) { return wifiPolicyFixture{}, nil }})
	db, err := openTestStoreErr(t)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	core.store = db
	if err := db.SetInboundMode("mixed"); err != nil {
		t.Fatal(err)
	}
	if err := db.SetProxyMode("rule"); err != nil {
		t.Fatal(err)
	}
	if err := os.Remove(core.paths.ConfigPath); err != nil {
		t.Fatal(err)
	}
	g := NewConfigGeneratorService(db, core.paths, core)
	svc := NewConfigReconcileService(g, nil)
	defer svc.Close()
	svc.reconcile("bootstrap")
	if _, err := core.Start(); err != nil {
		t.Fatal(err)
	}
	defer core.Shutdown()
	before := core.embeddedRun
	routes := NewRouteRuleService(db, core.paths, nil)
	if _, err := routes.Create(&model.RouteRuleRequest{Name: "fixture", Enabled: true, RuleType: "domain_suffix", Values: []string{"wifi.invalid"}, Outbound: "block"}); err != nil {
		t.Fatal(err)
	}
	svc.reconcile("rules")
	review := svc.State()
	if review.Status != "confirmation_required" || review.Changes == nil || !review.Changes.Restart || review.Revision == "" || core.embeddedRun != before || before.wifiRestartDigest == "" {
		t.Fatalf("restart not reviewed: %+v", review)
	}
	if manual {
		if reply, err := svc.Restart(core); err != nil || reply == nil || !reply.Success {
			t.Fatalf("manual restart: %+v %v", reply, err)
		}
	} else if _, err := svc.Resolve(review.Revision); err != nil {
		t.Fatal(err)
	}
	if state := svc.State(); state.Status != "succeeded" || state.Applied != "restart" || before == core.embeddedRun ||
		!bytes.Contains(core.embeddedRun.config, []byte("wifi.invalid")) {
		t.Fatalf("approved restart: %+v", state)
	}
	if _, err := os.Stat(core.paths.ConfigReconcilePath()); !os.IsNotExist(err) {
		t.Fatal("completed restart review survived on disk")
	}
}

func TestManualRestartPreservesOtherReviews(t *testing.T) {
	core := newEmbeddedServiceFixture(t, `{"inbounds":[]}`, embeddedCoreFixture{newInstance: func([]byte) (EmbeddedCoreInstance, error) {
		return autoPolicyFixture{}, nil
	}})
	if _, err := core.Start(); err != nil {
		t.Fatal(err)
	}
	defer core.Shutdown()
	svc := newConfigReconcileService(nil, nil, 0)
	defer svc.Close()
	for _, extra := range []DeviceConfigChanges{
		{Added: 1}, {Removed: 1}, {Exits: 1}, {AllowLists: 1}, {Order: true},
		{Protection: true}, {Recovery: true}, {Unmanaged: true}, {Replacement: true},
	} {
		extra.Restart = true
		state := ConfigReconcileState{Status: "confirmation_required", Changes: &extra, Revision: "pending"}
		svc.publish(state, "fixture")
		previous := core.embeddedRun
		if _, err := svc.Restart(core); err != nil || previous == core.embeddedRun || svc.State() != state {
			t.Fatalf("restart lost pending changes %+v: %v", extra, err)
		}
	}
}

func TestManualRestartWhenCoreStoppedPreservesRestartReview(t *testing.T) {
	core := newEmbeddedServiceFixture(t, `{"inbounds":[]}`, embeddedCoreFixture{newInstance: func([]byte) (EmbeddedCoreInstance, error) {
		return wifiPolicyFixture{}, nil
	}})
	db, err := openTestStoreErr(t)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	core.store = db
	if err := db.SetInboundMode("mixed"); err != nil {
		t.Fatal(err)
	}
	if err := db.SetProxyMode("rule"); err != nil {
		t.Fatal(err)
	}
	if err := os.Remove(core.paths.ConfigPath); err != nil {
		t.Fatal(err)
	}
	g := NewConfigGeneratorService(db, core.paths, core)
	svc := NewConfigReconcileService(g, nil)
	defer svc.Close()
	svc.reconcile("bootstrap")
	if _, err := core.Start(); err != nil {
		t.Fatal(err)
	}
	defer core.Shutdown()
	routes := NewRouteRuleService(db, core.paths, nil)
	if _, err := routes.Create(&model.RouteRuleRequest{Name: "fixture", Enabled: true, RuleType: "domain_suffix", Values: []string{"wifi.invalid"}, Outbound: "block"}); err != nil {
		t.Fatal(err)
	}
	svc.reconcile("rules")
	review := svc.State()
	if review.Status != "confirmation_required" || review.Stopped || review.Changes == nil || !review.Changes.restartOnly() {
		t.Fatalf("unexpected pending review: %+v", review)
	}
	if _, err := core.Stop(); err != nil {
		t.Fatal(err)
	}
	intentPath := core.paths.ConfigReconcilePath()
	before, err := os.ReadFile(intentPath)
	if err != nil {
		t.Fatal(err)
	}
	core.SetBeforeStopHook(func() { t.Error("stopped core entered the restart path") })
	if _, err := svc.Restart(core); !errors.Is(err, ErrCoreNotReady) {
		t.Fatalf("restart after stop returned unexpected error: %v", err)
	}
	if got := svc.State(); got != review {
		t.Fatalf("restart after stop corrupted pending review: %+v", got)
	}
	if after, err := os.ReadFile(intentPath); err != nil || !bytes.Equal(before, after) {
		t.Fatalf("stopped restart changed the persisted review: %v", err)
	}
	core.SetBeforeStopHook(nil)
	if _, err := core.Start(); err != nil {
		t.Fatal(err)
	}
	if _, err := svc.Restart(core); err != nil || svc.State().Status != "succeeded" {
		t.Fatalf("restart review could not be retried: %v, %+v", err, svc.State())
	}
}
