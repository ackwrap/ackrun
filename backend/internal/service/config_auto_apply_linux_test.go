//go:build linux

package service

import (
	"bytes"
	"errors"
	"net/netip"
	"os"
	"slices"
	"testing"
	"time"

	"github.com/ackwrap/ackrun/internal/model"
)

func TestManualStartReviewsSavedDevicePolicyBeforeStarting(t *testing.T) {
	core, g, _, _, devices := protectedPublicationFixture(t)
	svc := NewConfigReconcileService(g, nil)
	defer svc.Close()
	setDeviceDirectDomains(t, g.store, devices[0], "selected.example")
	svc.reconcile("rules.update")
	savePolicyCandidate(t, g)
	if _, err := svc.Start(core); !errors.Is(err, ErrConfigConfirmation) || core.IsRunning() {
		t.Fatalf("started with unapproved or outdated policy: %v", err)
	}
	pending := svc.State()
	if !pending.Selected || pending.Status != "confirmation_required" || pending.Revision == "" || pending.Changes.AllowLists == 0 {
		t.Fatalf("missing selection review: %+v", pending)
	}
	boot, err := core.prepareCoreLaunch(false)
	if err != nil || bytes.Contains(boot.runtimeData, []byte("selected.example")) {
		t.Fatalf("approved snapshot changed before confirmation: %v", err)
	}
	if _, err := svc.Resolve(pending.Revision); err != nil {
		t.Fatal(err)
	}
	plan, err := core.prepareManualLaunch()
	if err != nil || !bytes.Contains(plan.runtimeData, []byte("selected.example")) {
		t.Fatalf("selected configuration missing after confirmation: %v", err)
	}
	if svc.State().Status != "succeeded" {
		t.Fatalf("obsolete review left after confirmation: %+v", svc.State())
	}
}

func TestAutomaticDeviceConfirmationIsBoundToRevision(t *testing.T) {
	core, g, guard, _, devices := protectedPublicationFixture(t)
	before, err := os.ReadFile(g.paths.AppliedCoreConfigPath())
	if err != nil {
		t.Fatal(err)
	}
	sources, err := guard.Sources()
	if err != nil {
		t.Fatal(err)
	}
	svc := NewConfigReconcileService(g, nil)
	setDeviceDirectDomains(t, g.store, devices[0], "fixture.example")
	svc.reconcile("rules.update")
	pending := svc.State()
	if pending.Status != "confirmation_required" || pending.Revision == "" || pending.Changes.AllowLists != 2 {
		t.Fatalf("expected review of both sources: %+v", pending)
	}
	if _, err := svc.ReloadSelected(); err != nil || svc.State().Revision != pending.Revision {
		t.Fatalf("manual reload cleared pending review: %v", err)
	}
	svc.Close()
	svc = NewConfigReconcileService(g, nil)
	defer svc.Close()
	if svc.State().Revision != pending.Revision {
		t.Fatal("review lost across reopen")
	}
	setDeviceDirectDomains(t, g.store, devices[0], "new.example")
	next, err := svc.Resolve(pending.Revision)
	if !errors.Is(err, ErrConfigConfirmation) || next.Revision == pending.Revision {
		t.Fatalf("stale confirmation used: %+v %v", next, err)
	}
	if current, _ := os.ReadFile(g.paths.AppliedCoreConfigPath()); !bytes.Equal(current, before) {
		t.Fatal("published before confirmation")
	}
	requireGuardSources(t, guard, sources)
	approved, err := svc.Resolve(next.Revision)
	if err != nil || approved.Status != "succeeded" || !approved.Stopped || core.IsRunning() {
		t.Fatalf("confirm: %+v %v", approved, err)
	}
	if _, err := svc.Resolve(next.Revision); !errors.Is(err, ErrStaleConfirmation) {
		t.Fatal("replayed approval")
	}
	boot, err := core.prepareCoreLaunch(false)
	if err != nil || !bytes.Contains(boot.runtimeData, []byte("new.example")) {
		t.Fatalf("approved policy missing on restart: %v", err)
	}
	svc.reconcile("dns.update")
	if svc.State().Status != "succeeded" {
		t.Fatal("unrelated edits requested another confirmation")
	}
}

func TestAutomaticDeviceBindingAndManualReloadRequireConfirmation(t *testing.T) {
	core, g, guard, _, devices := protectedPublicationFixture(t)
	svc := NewConfigReconcileService(g, nil)
	defer svc.Close()
	sources, _ := guard.Sources()
	routes := NewRouteRuleService(g.store, g.paths, nil)
	routes.SetProxyCollectionService(NewProxyCollectionService(g.store, nil))
	rule := devices[1]
	req := &model.RouteRuleRequest{Name: rule.Name, Enabled: true, RuleType: rule.RuleType, Outbound: "proxy", Values: rule.Values}
	groups, err := g.store.ListProxyCollections()
	if err != nil {
		t.Fatal(err)
	}
	for _, group := range groups {
		if group.RouteRuleID == rule.ID {
			if err := NewProxyCollectionService(g.store, nil).Update(group.ID, model.ProxyCollectionRequest{RouteRuleID: rule.ID, Enabled: true, Type: "selector", SourceType: "manual", NodeUIDs: []string{"node-a"}}); err != nil {
				t.Fatal(err)
			}
		}
	}
	svc.reconcile("change node")
	pending := svc.State()
	if pending.Changes == nil || pending.Changes.Exits != 1 || pending.Changes.Added != 0 || pending.Changes.Removed != 0 {
		t.Fatalf("same scope, different node not detected: %+v", pending)
	}
	savePolicyCandidate(t, g)
	if _, err := svc.ReloadSelected(); !errors.Is(err, ErrConfigConfirmation) {
		t.Fatalf("manual bypass: %v", err)
	}
	if _, err := svc.Resolve(pending.Revision); !errors.Is(err, ErrStaleConfirmation) {
		t.Fatal("used automatic approval for different operation")
	}
	req.Values = []string{"192.0.2.30/32"}
	if _, err := routes.Update(rule.ID, req); err != nil {
		t.Fatal(err)
	}
	svc.reconcile("change scope")
	pending = svc.State()
	if pending.Changes == nil || pending.Changes.Added != 1 || pending.Changes.Removed != 1 {
		t.Fatalf("scope: %+v", pending)
	}
	requireGuardSources(t, guard, sources)
	if _, err := svc.Resolve(pending.Revision); err != nil {
		t.Fatal(err)
	}
	snapshot, err := readAppliedCoreConfig(core.paths)
	if err != nil || !snapshot.NarrowAfterStart {
		t.Fatalf("guard must stay widened until start: %v", err)
	}
}

func TestFirstDeviceCandidateDoesNotApproveItselfOnReopen(t *testing.T) {
	core, g, _, _, _ := protectedPublicationFixture(t)
	if err := os.Remove(g.paths.AppliedCoreConfigPath()); err != nil {
		t.Fatal(err)
	}
	if err := core.PreserveSelectedCoreConfig(); !errors.Is(err, ErrConfigConfirmation) {
		t.Fatalf("reopen bypass: %v", err)
	}
	if _, err := core.prepareCoreLaunch(false); !errors.Is(err, ErrConfigConfirmation) {
		t.Fatalf("boot bypass: %v", err)
	}
	svc := NewConfigReconcileService(g, nil)
	defer svc.Close()
	svc.reconcile("first device")
	if svc.State().Status != "confirmation_required" {
		t.Fatalf("expected review, got %+v", svc.State())
	}
	if _, err := svc.Resolve(svc.State().Revision); err != nil {
		t.Fatal(err)
	}
	if _, err := core.prepareCoreLaunch(false); err != nil {
		t.Fatal(err)
	}
}

func TestDeviceOrderAndRecoveryReview(t *testing.T) {
	core, g, guard, _, devices := protectedPublicationFixture(t)
	svc := NewConfigReconcileService(g, nil)
	defer svc.Close()
	sources, _ := guard.Sources()
	original, _ := os.ReadFile(g.paths.AppliedCoreConfigPath())
	rules, err := g.store.ListRouteRules()
	if err != nil {
		t.Fatal(err)
	}
	var ids []int64
	for _, r := range rules {
		switch r.ID {
		case devices[0].ID:
			ids = append(ids, devices[1].ID)
		case devices[1].ID:
			ids = append(ids, devices[0].ID)
		default:
			ids = append(ids, r.ID)
		}
	}
	if err := g.store.ReorderRouteRules(ids); err != nil {
		t.Fatal(err)
	}
	svc.reconcile("order")
	pending := svc.State()
	if pending.Changes == nil || !pending.Changes.Order {
		t.Fatalf("order review missing: %+v", pending)
	}
	if current, _ := os.ReadFile(g.paths.AppliedCoreConfigPath()); !bytes.Equal(original, current) {
		t.Fatal("order applied without consent")
	}
	requireGuardSources(t, guard, sources)
	if _, err = svc.Resolve(pending.Revision); err != nil {
		t.Fatal(err)
	}

	for _, damage := range []string{"incomplete", "corrupt", "missing"} {
		switch damage {
		case "incomplete":
			applied, readErr := readAppliedCoreConfig(g.paths)
			if readErr != nil {
				t.Fatal(readErr)
			}
			applied.Manifest.Policy = nil
			err = writeAppliedCoreConfig(g.paths, applied)
		case "missing":
			if err = os.WriteFile(core.paths.CoreRecoveryIntentPath(), []byte("fixture"), 0600); err != nil {
				t.Fatal(err)
			}
			err = os.Remove(g.paths.AppliedCoreConfigPath())
		case "corrupt":
			err = os.WriteFile(g.paths.AppliedCoreConfigPath(), []byte("{"), 0600)
		}
		if err != nil {
			t.Fatal(err)
		}
		svc.reconcile("unattended")
		if svc.State().Status != "failed" {
			t.Fatal("automatic repair permitted")
		}
		if _, err = svc.ReloadSelected(); !errors.Is(err, ErrConfigConfirmation) {
			t.Fatalf("explicit recovery: %v", err)
		}
		pending = svc.State()
		if !pending.Selected || !pending.Changes.Recovery {
			t.Fatal("no recovery warning")
		}
		requireGuardSources(t, guard, sources)
		if _, err = svc.Resolve(pending.Revision); err != nil {
			t.Fatal(err)
		}
		if _, err = core.prepareCoreLaunch(false); err != nil {
			t.Fatal(err)
		}
		requireGuardSources(t, guard, sources)
	}
}

func TestDeviceModeConfirmation(t *testing.T) {
	core, g, guard, _, _ := protectedPublicationFixture(t)
	settings := NewSettingsService(g.store)
	settings.SetModeDependencies(core, g)
	svc := NewConfigReconcileService(g, nil)
	defer svc.Close()
	svc.SetModeSettings(settings)
	sources, _ := guard.Sources()
	if err := svc.SetProxyMode("direct"); err == nil || svc.State().Revision != "" {
		t.Fatal("protection bypassed")
	}
	requireGuardSources(t, guard, sources)
	disabled := false
	if _, err := settings.UpdateGeneralSettings(&model.GeneralSettingsRequest{DeviceProtectionEnabled: &disabled}, true); err != nil {
		t.Fatal(err)
	}
	for _, mode := range []string{"direct", "rule", "global", "rule"} {
		previous := settings.GetProxyMode()
		if err := svc.SetProxyMode(mode); !errors.Is(err, ErrConfigConfirmation) {
			t.Fatalf("mode %s: %v", mode, err)
		}
		review := svc.State()
		if review.ProxyMode != mode || settings.GetProxyMode() != previous {
			t.Fatal("premature mode change")
		}
		svc.Trigger("background.sync")
		svc.runPending()
		if svc.State().ProxyMode != mode {
			t.Fatal("background sync lost mode review")
		}
		if _, err := svc.Resolve(review.Revision); err != nil {
			t.Fatal(err)
		}
		applied, err := readAppliedCoreConfig(core.paths)
		if err != nil || settings.GetProxyMode() != mode || (len(applied.Manifest.Sources) > 0) != (mode == "rule") {
			t.Fatalf("mode mismatch: %s %v", mode, err)
		}
	}
}

func TestPendingSelectionSurvivesAutomaticSync(t *testing.T) {
	core, g, guard, _, devices := protectedPublicationFixture(t)
	svc := NewConfigReconcileService(g, nil)
	sources, _ := guard.Sources()
	setDeviceDirectDomains(t, g.store, devices[0], "selected.example")
	savePolicyCandidate(t, g)
	if _, err := svc.ReloadSelected(); !errors.Is(err, ErrConfigConfirmation) {
		t.Fatal(err)
	}
	pending := svc.State()
	setDeviceDirectDomains(t, g.store, devices[0], "database.example")
	svc.Trigger("geo.sync")
	svc.runPending()
	svc.Close()
	svc = NewConfigReconcileService(g, nil)
	defer svc.Close()
	if !svc.State().Selected || svc.State().Revision != pending.Revision {
		t.Fatal("background sync lost selection review")
	}
	next, err := svc.Resolve(pending.Revision)
	if err != nil || next.Status != "confirmation_required" || next.Selected || next.Changes.AllowLists != 2 {
		t.Fatalf("database change was not reevaluated: %+v %v", next, err)
	}
	applied, _ := readAppliedCoreConfig(core.paths)
	if !bytes.Contains(applied.Data, []byte("selected.example")) || bytes.Contains(applied.Data, []byte("database.example")) {
		t.Fatal("wrong source applied")
	}
	if err := os.Remove(core.paths.ConfigPath); err != nil {
		t.Fatal(err)
	}
	if _, err := svc.ReloadSelected(); err == nil || svc.State().Revision != next.Revision {
		t.Fatal("failed reload lost pending database review")
	}
	requireGuardSources(t, guard, sources)
}

func TestLegacyInboundPreviewCannotReplaceApprovedSettings(t *testing.T) {
	core, g, _, _, _ := protectedPublicationFixture(t)
	if err := g.store.SetInboundMode("tun_mixed"); err != nil {
		t.Fatal(err)
	}
	savePolicyCandidate(t, g)
	selected, err := core.readSelectedCoreConfig()
	if err != nil {
		t.Fatal(err)
	}
	expected := selected.Manifest.Request
	preview := expected
	preview.InboundPort = 12345
	preview.TUNIPv4Address = "192.0.2.1/30"
	if err := g.store.SetConfigGenerateRequest(&preview); err != nil {
		t.Fatal(err)
	}
	selected.Manifest = nil
	if err := core.adoptLegacyProtectedConfig(selected); err != nil {
		t.Fatal(err)
	}
	candidate, err := g.automaticSnapshot(selected)
	if err != nil {
		t.Fatal(err)
	}
	got := candidate.Manifest.Request
	if got.InboundPort != expected.InboundPort || got.TUNIPv4Address != expected.TUNIPv4Address {
		t.Fatal("preview parameters activated")
	}
}

func TestDevicePrecedenceWithMACAndIP(t *testing.T) {
	_, g, guard, _, devices := protectedPublicationFixture(t)
	rule := devices[1]
	if _, err := g.store.UpdateRouteRule(rule.ID, &model.RouteRuleRequest{
		Name: rule.Name, Enabled: true, RuleType: rule.RuleType, Outbound: "proxy", Values: []string{"02:00:00:00:00:01"},
	}); err != nil {
		t.Fatal(err)
	}
	before, err := g.automaticSnapshot(nil)
	if err != nil {
		t.Fatal(err)
	}
	after, err := g.automaticSnapshot(nil)
	if err != nil {
		t.Fatal(err)
	}
	var positions []int
	for i, r := range after.Manifest.Policy.Rules {
		if r.ID == rule.ID || r.ID == devices[0].ID {
			positions = append(positions, i)
		}
	}
	if len(positions) != 2 {
		t.Fatal("missing device rules")
	}
	rules := after.Manifest.Policy.Rules
	a, b := positions[0], positions[1]
	rules[a], rules[b] = rules[b], rules[a]
	diff, err := deviceConfigChanges(before, after)
	if err != nil || diff != (DeviceConfigChanges{Order: true}) {
		t.Fatalf("mixed priority not detected: %+v %v", diff, err)
	}
	sources, err := guard.Sources()
	if err != nil || len(sources) != 3 {
		t.Fatal("simulation changed active protection")
	}
}

func TestStaleProxyModeReview(t *testing.T) {
	for _, scenario := range []string{"no device changes", "unmanaged with queued review", "updated review"} {
		t.Run(scenario, func(t *testing.T) {
			core, g, _, _, devices := protectedPublicationFixture(t)
			settings := NewSettingsService(g.store)
			settings.SetModeDependencies(core, g)
			disabled := false
			if _, err := settings.UpdateGeneralSettings(&model.GeneralSettingsRequest{DeviceProtectionEnabled: &disabled}, true); err != nil {
				t.Fatal(err)
			}
			svc := NewConfigReconcileService(g, nil)
			defer svc.Close()
			svc.SetModeSettings(settings)
			request := func(mode string) string {
				t.Helper()
				if err := svc.SetProxyMode(mode); !errors.Is(err, ErrConfigConfirmation) {
					t.Fatalf("mode %s did not require review: %v", mode, err)
				}
				return svc.State().Revision
			}
			var revision string
			if scenario == "unmanaged with queued review" {
				revision = request("global")
				setDeviceDirectDomains(t, g.store, devices[0], "pending.example")
			} else {
				// Direct mode has no active device rules. Its background
				// sync can update the policy used when returning to Rule.
				if _, err := svc.Resolve(request("direct")); err != nil {
					t.Fatal(err)
				}
				revision = request("rule")
				if scenario == "no device changes" {
					for _, rule := range devices {
						if err := g.store.DeleteRouteRule(rule.ID); err != nil {
							t.Fatal(err)
						}
					}
				} else {
					setDeviceDirectDomains(t, g.store, devices[0], "updated.example")
				}
			}
			svc.Trigger("background.sync")
			svc.runPending()
			if scenario == "unmanaged with queued review" {
				applied, err := readAppliedCoreConfig(g.paths)
				if err != nil {
					t.Fatal(err)
				}
				applied.Manifest = nil
				if err = writeAppliedCoreConfig(g.paths, applied); err != nil {
					t.Fatal(err)
				}
			}
			mode := settings.GetProxyMode()
			original, err := os.ReadFile(g.paths.AppliedCoreConfigPath())
			if err != nil {
				t.Fatal(err)
			}
			next, err := svc.Resolve(revision)
			if scenario == "updated review" {
				if !errors.Is(err, ErrConfigConfirmation) || next.ProxyMode != "rule" || next.Revision == "" || next.Revision == revision {
					t.Fatalf("new review lost: %+v %v", next, err)
				}
			} else {
				if !errors.Is(err, ErrStaleConfirmation) || next.ProxyMode != "" || next.Revision == revision {
					t.Fatalf("stale mode review still active: %+v %v", next, err)
				}
				if scenario == "no device changes" && (next.Status != "idle" || next.Revision != "" || next.Changes != nil) {
					t.Fatalf("stale approval must not become a retry or a successful switch: %+v", next)
				}
				if scenario == "unmanaged with queued review" && (next.Status != "confirmation_required" || next.Changes == nil || !next.Changes.Unmanaged || next.Revision == "") {
					t.Fatalf("queued review lost: %+v", next)
				}
			}
			if _, err := svc.Resolve(revision); !errors.Is(err, ErrStaleConfirmation) || svc.State().Revision != next.Revision {
				t.Fatal("older client cleared a newer review")
			}
			if current, err := os.ReadFile(g.paths.AppliedCoreConfigPath()); err != nil || !bytes.Equal(current, original) || settings.GetProxyMode() != mode {
				t.Fatal("stale confirmation published a configuration or switched modes")
			}
			restored := NewConfigReconcileService(g, nil)
			defer restored.Close()
			if state := restored.State(); state.Status != next.Status || state.ProxyMode != next.ProxyMode || state.Revision != next.Revision {
				t.Fatal("stale state reappeared on reopen")
			}
		})
	}
}

// Exercise approval with a running TUN and nftables fixture. No OS network
// state, live device or public resolver is involved.
type deviceLiveFixture struct {
	embeddedInstanceFixture
	revocations []func(netip.Addr, string) bool
	reject      bool
}

func (d *deviceLiveFixture) replacePolicy(_ []byte, persist func() error, revoke func(netip.Addr, string) bool, _ func()) error {
	if d.reject {
		return errors.New("synthetic live update failure")
	}
	if err := persist(); err != nil {
		return err
	}
	d.revocations = append(d.revocations, revoke)
	return nil
}
func TestAutomaticDeviceLivePublication(t *testing.T) {
	core, g, guard, _, devices := protectedPublicationFixture(t)
	before, err := core.prepareCoreLaunch(false)
	if err != nil {
		t.Fatal(err)
	}
	if err = core.writeCoreRecoveryIntent(recoverRunning); err != nil {
		t.Fatal(err)
	}
	sources, err := guard.Sources()
	if err != nil {
		t.Fatal(err)
	}
	core.deviceDNS = &deviceDNSReloadStub{}
	live := &deviceLiveFixture{}
	cidrs := slices.Clone(before.network.DeviceDNSCIDRs)
	slices.Sort(cidrs)
	run := &embeddedRun{instance: live, config: before.runtimeData, snapshot: before.snapshot, tun: true, deviceDNSCIDRs: cidrs}
	core.embeddedRun = run
	core.coreStartedAt = time.Now()
	core.SetBeforeStopHook(func() { t.Fatal("live publication attempted restart") })
	svc := NewConfigReconcileService(g, nil)
	defer svc.Close()
	setDeviceDirectDomains(t, g.store, devices[0], "fixture.example")
	svc.reconcile("allowlist")
	review := svc.State()
	if review.Changes == nil || review.Changes.Restart || review.Changes.AllowLists != 2 || len(live.revocations) != 0 {
		t.Fatalf("unexpected review: %+v %+v", review, review.Changes)
	}
	live.reject = true
	if failed, err := svc.Resolve(review.Revision); err == nil || failed.Status != "failed" || core.embeddedRun != run || run.snapshot != before.snapshot {
		t.Fatal("failed candidate replaced live run")
	}
	requireGuardSources(t, guard, sources)
	live.reject = false
	review, err = svc.Resolve("")
	if !errors.Is(err, ErrConfigConfirmation) || review.Changes.Restart || len(live.revocations) != 0 {
		t.Fatal("retry bypassed device approval")
	}
	if state, err := svc.Resolve(review.Revision); err != nil || state.Applied != "hot" || len(live.revocations) != 1 {
		t.Fatalf("allowlist approval: %v %+v", err, state)
	}
	revoke := live.revocations[0]
	if revoke == nil || !revoke(netip.MustParseAddr("192.168.50.10"), "tun-in") || !revoke(netip.MustParseAddr("fd12:3456::10"), "tun-in") || revoke(netip.MustParseAddr("192.168.50.20"), "tun-in") {
		t.Fatal("wrong device sessions revoked")
	}
	groups, err := g.store.ListProxyCollections()
	if err != nil {
		t.Fatal(err)
	}
	for _, group := range groups {
		if group.RouteRuleID == devices[1].ID {
			err = NewProxyCollectionService(g.store, nil).Update(group.ID, model.ProxyCollectionRequest{RouteRuleID: group.RouteRuleID, Enabled: true, Type: "selector", SourceType: "manual", NodeUIDs: []string{"node-a"}})
			if err != nil {
				t.Fatal(err)
			}
		}
	}
	svc.reconcile("fixed exit")
	review = svc.State()
	if review.Changes == nil || review.Changes.Restart || review.Changes.Exits != 1 || len(live.revocations) != 1 {
		t.Fatalf("fixed exit review: %+v %+v", review, review.Changes)
	}
	if state, err := svc.Resolve(review.Revision); err != nil || state.Applied != "hot" || len(live.revocations) != 2 || !live.revocations[1](netip.MustParseAddr("192.168.50.20"), "tun-in") {
		t.Fatalf("fixed exit approval: %v %+v", err, state)
	}
	requireGuardSources(t, guard, sources)
}
