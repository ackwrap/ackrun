package service

import (
	"bytes"
	"context"
	"errors"
	"net/netip"
	"os"
	"testing"

	"github.com/ackwrap/ackrun/internal/buildinfo"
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

func restartReviewFixture(t *testing.T) (*SingboxService, *ConfigGeneratorService, *ConfigReconcileService) {
	t.Helper()
	core := newEmbeddedServiceFixture(t, `{"inbounds":[]}`, embeddedCoreFixture{newInstance: func([]byte) (EmbeddedCoreInstance, error) {
		return autoPolicyFixture{}, nil
	}})
	db := openTestStore(t)
	core.store = db
	if err := db.SetInboundMode("mixed"); err != nil {
		t.Fatal(err)
	}
	if err := os.Remove(core.paths.ConfigPath); err != nil {
		t.Fatal(err)
	}
	g := NewConfigGeneratorService(db, core.paths, core)
	svc := NewConfigReconcileService(g, NewRealtimeService())
	t.Cleanup(svc.Close)
	svc.reconcile("bootstrap")
	if _, err := core.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _, _ = core.Shutdown() })
	if err := db.SetLogSettings(&model.LogSettings{Level: "debug"}); err != nil {
		t.Fatal(err)
	}
	svc.reconcile("settings")
	if pending := svc.State(); !pending.restartOnly() {
		t.Fatalf("missing restart review: %+v", pending)
	}
	return core, g, svc
}

func TestRepeatedRestartReviewDoesNotNotifyAgain(t *testing.T) {
	core, g, svc := restartReviewFixture(t)
	pending := svc.State()
	rt := svc.realtime
	client := newRealtimeClient(nil)
	rt.clients[nil] = client
	svc.Trigger("settings")
	svc.runPending()
	if got := svc.State(); got.Revision != pending.Revision || len(client.send) != 0 {
		t.Fatalf("identical review was replayed: %+v, events=%d", got, len(client.send))
	}
	svc.Close()
	svc = NewConfigReconcileService(g, rt)
	defer svc.Close()
	if svc.State().Revision != pending.Revision {
		t.Fatal("duplicate trigger lost the persisted review")
	}
	// The log change is still pending when another setting is saved.
	if err := g.store.SetNTPSettings(&model.NTPSettings{
		Enabled: true, Server: "time.example", ServerPort: 123, Interval: "30m",
	}); err != nil {
		t.Fatal(err)
	}
	svc.Trigger("ntp")
	svc.runPending()
	got := svc.State()
	if got.Revision == pending.Revision || !got.restartOnly() || len(client.send) != 1 {
		t.Fatalf("new review not announced exactly once: %+v, events=%d", got, len(client.send))
	}
	starts := 0
	core.SetStartHooks(nil, func(context.Context) error { starts++; return nil })
	state, err := svc.Resolve(got.Revision)
	if err != nil || starts != 1 || state.Status != "succeeded" || state.Applied != "restart" || svc.waiting != nil {
		t.Fatalf("two edits should need one approval and one restart: %+v, starts=%d, err=%v", state, starts, err)
	}
	if !bytes.Contains(core.embeddedRun.config, []byte("debug")) || !bytes.Contains(core.embeddedRun.config, []byte("time.example")) {
		t.Fatal("the single approval did not publish both edits")
	}
}

func TestRestartReviewOnDaemonStart(t *testing.T) {
	original := buildinfo.Version
	t.Cleanup(func() { buildinfo.Version = original })
	for _, name := range []string{"upgrade", "same version", "changed", "reverted", "failed start", "unwritable review", "legacy"} {
		t.Run(name, func(t *testing.T) {
			buildinfo.Version = "1.6.9"
			if name == "legacy" {
				buildinfo.Version = ""
			}
			core, g, svc := restartReviewFixture(t)
			pending := svc.State()
			applied := core.embeddedRun.config
			svc.Close()
			if _, err := core.stop("simulate service replacement"); err != nil {
				t.Fatal(err)
			}
			if name != "same version" {
				buildinfo.Version = "v1.6.10"
			}
			if name == "changed" || name == "reverted" {
				level := "warn"
				if name == "reverted" {
					level = "info"
				}
				if err := g.store.SetLogSettings(&model.LogSettings{Level: level, Timestamp: true}); err != nil {
					t.Fatal(err)
				}
			}
			revived := NewConfigReconcileService(g, nil)
			defer revived.Close()
			if name == "unwritable review" {
				revived.path = t.TempDir() // a file cannot replace a directory
			}
			core.SetConfigReconciler(revived)
			starts := 0
			core.SetStartHooks(nil, func(context.Context) error {
				starts++
				if name == "failed start" && starts == 1 {
					return errors.New("synthetic launch failure")
				}
				return nil
			})
			if err := core.StartIfConfigured(true); err != nil || !core.IsRunning() {
				t.Fatalf("service recovery: %v", err)
			}
			state := revived.State()
			upgrade := name == "upgrade" || name == "legacy"
			wantStarts := 1
			if name == "failed start" {
				wantStarts = 2
			}
			if bytes.Equal(core.embeddedRun.config, applied) == upgrade || starts != wantStarts {
				t.Fatalf("wrong running configuration or launch count: %d, %+v", starts, state)
			}
			switch {
			case upgrade || name == "reverted":
				if state.Status != "succeeded" || state.Revision != "" {
					t.Fatalf("obsolete restart review: %+v", state)
				}
			case !state.restartOnly() || (state.Revision != pending.Revision) != (name == "changed"):
				t.Fatalf("wrong pending revision: %+v", state)
			}
		})
	}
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
