//go:build linux

package service

import (
	"bytes"
	"errors"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"github.com/ackwrap/ackrun/internal/model"
)

func protectedPublicationFixture(t *testing.T) (*SingboxService, *ConfigGeneratorService, *nftDeviceProtection, *protectionNFTStub, []*model.RouteRule) {
	t.Helper()
	db, fixture, rules := devicePolicyFixture(t)
	p := fixture.paths
	p.ConfigDir = filepath.Join(p.DataDir, "config")
	p.ConfigPath = filepath.Join(p.ConfigDir, "config.json")
	core := NewSingboxService(p, NewRealtimeService(), NewCoreLogService(), db)
	core.embeddedCore = embeddedCoreFixture{newInstance: func(data []byte) (EmbeddedCoreInstance, error) {
		if bytes.Contains(data, []byte("synthetic-check-failure")) {
			return nil, errors.New("synthetic config check failed")
		}
		return embeddedInstanceFixture{}, nil
	}}
	firewall, nft := testDeviceProtection(t)
	core.deviceProtection = firewall
	core.transitionGuard = transitionGuardStub{block: func() error { return nil }, unblock: func() error { return nil }}
	g := NewConfigGeneratorService(db, p, core)
	settings := NewSettingsService(db)
	settings.SetModeDependencies(core, g)
	enabled := true
	if err := settings.SetGeneralSettings(&model.GeneralSettingsRequest{DeviceProtectionEnabled: &enabled}); err != nil {
		t.Fatal(err)
	}
	savePolicyCandidate(t, g)
	plan, err := core.prepareCoreLaunch(true)
	if err != nil {
		t.Fatal(err)
	}
	// Simulate readiness; real TUN is exercised by the OpenWrt lab.
	if err := core.finishCoreLaunch(plan); err != nil {
		t.Fatal(err)
	}
	return core, g, firewall, nft, rules
}

func savePolicyCandidate(t *testing.T, g *ConfigGeneratorService) {
	t.Helper()
	result, err := g.GenerateCurrent()
	if err != nil || !result.Valid {
		t.Fatalf("generate candidate: %v %+v", err, result)
	}
	if err := g.Apply("config.json"); err != nil {
		t.Fatal(err)
	}
}

func requireGuardSources(t *testing.T, guard deviceProtectionFirewall, want []string) {
	t.Helper()
	got, err := guard.Sources()
	if err != nil || !slices.Equal(got, want) {
		t.Fatalf("guard sources: got %v, want %v, error %v", got, want, err)
	}
}

func TestProtectedRuleDraftDoesNotAffectInstalledPolicy(t *testing.T) {
	core, g, firewall, _, rules := protectedPublicationFixture(t)
	original, err := os.ReadFile(g.paths.ConfigPath)
	if err != nil {
		t.Fatal(err)
	}
	originalRuleFile, err := os.ReadFile(firewall.path)
	if err != nil {
		t.Fatal(err)
	}
	originalSources, err := firewall.Sources()
	if err != nil {
		t.Fatal(err)
	}
	live := &embeddedRun{}
	core.embeddedRun = live
	routes := NewRouteRuleService(core.store, core.paths, nil)
	routes.SetProxyCollectionService(NewProxyCollectionService(core.store, nil))
	req := &model.RouteRuleRequest{
		Name: "New device", Enabled: true, RuleType: "source_ip_cidr", Outbound: "proxy", Values: []string{"192.168.50.30"},
		Strategy: &model.ProxyCollectionRequest{Enabled: true, Type: "selector", SourceType: "manual", NodeUIDs: []string{"node-a"}},
	}
	created, err := routes.Create(req)
	if err != nil || !created.Enabled {
		t.Fatalf("save enabled draft together with strategy: %v", err)
	}
	if _, err := routes.Delete(rules[0].ID); err != nil {
		t.Fatal(err)
	}
	req.Strategy, req.Enabled, req.Values = nil, false, []string{"192.168.50.31"}
	if _, err := routes.Update(created.ID, req); err != nil {
		t.Fatal(err)
	}
	file, _ := os.ReadFile(g.paths.ConfigPath)
	firewallFile, _ := os.ReadFile(firewall.path)
	if !bytes.Equal(original, file) || !bytes.Equal(originalRuleFile, firewallFile) || core.embeddedRun != live {
		t.Fatal("editing rules touched runtime, saved config or nft policy")
	}
	req.Enabled = true
	if _, err := routes.Update(created.ID, req); err != nil {
		t.Fatal(err)
	}
	savePolicyCandidate(t, g)
	selected, err := core.prepareCoreLaunch(true)
	if err != nil {
		t.Fatal(err)
	}
	newSources := []string{"192.168.50.20/32", "192.168.50.31/32"}
	if !slices.Equal(selected.network.DeviceSources, newSources) {
		t.Fatalf("saved candidate did not contain the approved drafts: %v", selected.network.DeviceSources)
	}
	// Background regeneration and ordinary restarts ignore both the editor
	// and the pending named file, even after an Ackwrap process restart.
	if result, err := g.ReconcileCurrent(); err != nil || !result.Valid {
		t.Fatalf("reconcile applied policy after deleting its draft rule: %v", err)
	}
	reopened := NewSingboxService(core.paths, core.realtime, core.coreLogs, core.store)
	reopened.embeddedCore, reopened.deviceProtection = core.embeddedCore, firewall
	boot, err := reopened.prepareCoreLaunch(false)
	if err != nil || !slices.Equal(boot.network.DeviceSources, originalSources) {
		t.Fatalf("ordinary startup picked up the saved candidate: %v", err)
	}
	requireGuardSources(t, firewall, originalSources)
	stageAndFinishPublication(t, core, firewall, selected, originalSources, newSources)
}

func stageAndFinishPublication(t *testing.T, core *SingboxService, guard deviceProtectionFirewall, plan *coreLaunchConfig, old, next []string) {
	t.Helper()
	prior, err := core.stageCorePublication(plan)
	if err != nil || !slices.Equal(prior, old) || !plan.switchProtection {
		t.Fatalf("failed to prepare protected cutover: %v", err)
	}
	union := appendUniqueStrings(slices.Clone(old), next...)
	slices.Sort(union)
	requireGuardSources(t, guard, union)
	if err := core.verifyCoreProtection(plan); err != nil {
		t.Fatal(err)
	}
	if err := core.finishCoreLaunch(plan); err != nil {
		t.Fatal(err)
	}
	requireGuardSources(t, guard, next)
	snapshot, err := readAppliedCoreConfig(core.paths)
	if err != nil || snapshot.NarrowAfterStart || !slices.Equal(snapshot.Manifest.Sources, next) {
		t.Fatalf("published config and protection diverged: %v", err)
	}
}

func TestProtectedPublicationRejectsLastDeviceRemoval(t *testing.T) {
	core, g, firewall, _, rules := protectedPublicationFixture(t)
	initial, err := firewall.Sources()
	if err != nil {
		t.Fatal(err)
	}
	routes := NewRouteRuleService(core.store, core.paths, nil)
	for _, rule := range rules {
		if _, err := routes.Delete(rule.ID); err != nil {
			t.Fatal(err)
		}
	}
	savePolicyCandidate(t, g)
	if _, err := core.ReloadConfig(); err == nil || !strings.Contains(err.Error(), "requires device rules") {
		t.Fatalf("reload silently removed the last device scope: %v", err)
	}
	requireGuardSources(t, firewall, initial)
}

func TestProtectedPublicationPreservesUnionOnNarrowFailure(t *testing.T) {
	core, g, firewall, nft, rules := protectedPublicationFixture(t)
	if err := core.store.DeleteRouteRule(rules[1].ID); err != nil {
		t.Fatal(err)
	}
	savePolicyCandidate(t, g)
	prior, _ := firewall.Sources()
	if _, err := core.ReloadConfig(); err != nil { // stopped: approve the exact saved candidate for next start
		t.Fatal(err)
	}
	requireGuardSources(t, firewall, prior)
	plan, err := core.prepareCoreLaunch(false)
	if err != nil || !plan.switchProtection {
		t.Fatalf("explicit stopped reload lost pending switch: %v", err)
	}
	nft.failApply = true
	if err := core.finishCoreLaunch(plan); err == nil || !strings.Contains(err.Error(), "Could not narrow device protection") {
		t.Fatalf("narrowing failure hidden: %v", err)
	}
	requireGuardSources(t, firewall, prior)
	snapshot, err := readAppliedCoreConfig(core.paths)
	if err != nil || !snapshot.NarrowAfterStart {
		t.Fatalf("failed switch lost its retry state: %v", err)
	}
}

func TestProtectedReloadDoesNotRepairEditedFileFromDrafts(t *testing.T) {
	core, g, firewall, _, _ := protectedPublicationFixture(t)
	prior, err := os.ReadFile(firewall.path)
	if err != nil {
		t.Fatal(err)
	}
	live := &embeddedRun{}
	core.embeddedRun = live
	data := []byte(`{"route":"stale-managed-section","inbounds":[]}`)
	if err := os.WriteFile(g.paths.ConfigPath, data, 0600); err != nil {
		t.Fatal(err)
	}
	if _, err := core.ReloadConfig(); err == nil {
		t.Fatal("edited candidate was accepted as protected, or rewritten from drafts")
	}
	saved, _ := os.ReadFile(g.paths.ConfigPath)
	installed, _ := os.ReadFile(firewall.path)
	if !bytes.Equal(data, saved) || !bytes.Equal(prior, installed) || core.embeddedRun != live {
		t.Fatal("invalid candidate altered the file, protection or running instance")
	}
	if _, err := core.prepareCoreLaunch(false); err != nil {
		t.Fatalf("corrupt candidate affected the known applied config: %v", err)
	}
}
