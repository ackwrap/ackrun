//go:build linux

package service

import (
	"bytes"
	"errors"
	"os"
	"testing"

	"github.com/ackwrap/ackrun/internal/model"
)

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
