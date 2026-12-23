package service

import (
	"bytes"
	"encoding/json"
	"os"
	"testing"

	"github.com/ackwrap/ackrun/internal/model"
)

func TestManualStartUsesSavedPolicyWithoutChangingRecovery(t *testing.T) {
	core := newEmbeddedServiceFixture(t, `{"inbounds":[]}`, embeddedCoreFixture{newInstance: func([]byte) (EmbeddedCoreInstance, error) {
		return embeddedInstanceFixture{}, nil
	}})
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
	g := NewConfigGeneratorService(db, core.paths, core)
	req := &model.ConfigGenerateRequest{LogLevel: "info", DefaultOutbound: "direct", InboundListen: "127.0.0.1", InboundPort: 17890}
	generate := func(save bool) {
		t.Helper()
		result, err := g.Generate(req)
		if err != nil || !result.Valid {
			t.Fatalf("generate: %v", err)
		}
		if save {
			if err := g.Apply("config.json"); err != nil {
				t.Fatal(err)
			}
		}
	}
	generate(true)
	if _, err := core.Start(); err != nil {
		t.Fatal(err)
	}
	check := func(wantDraft bool) {
		t.Helper()
		core.mu.Lock()
		defer core.mu.Unlock()
		if core.embeddedRun == nil || bytes.Contains(core.embeddedRun.config, []byte("unapplied.example")) != wantDraft {
			t.Fatalf("loaded config contains draft=%t; runtime missing or unexpected", wantDraft)
		}
	}
	check(false)
	routes := NewRouteRuleService(db, core.paths, nil)
	if _, err := routes.Create(&model.RouteRuleRequest{
		Name: "Draft rule", Enabled: true, RuleType: "domain_suffix", Values: []string{"unapplied.example"}, Outbound: "block",
	}); err != nil {
		t.Fatal(err)
	}
	generate(false)
	if err := db.SetLogSettings(&model.LogSettings{Level: "debug"}); err != nil {
		t.Fatal(err)
	}
	if result, err := g.ReconcileCurrentForScheduledRestart(g.CoreRestartGeneration()); err != nil || !result.Valid {
		t.Fatalf("automatic restart failed: %v", err)
	}
	check(false)
	if err := g.Apply("config.json"); err != nil {
		t.Fatalf("automatic generation replaced the staged candidate: %v", err)
	}
	check(false)
	if _, err := core.Stop(); err != nil {
		t.Fatal(err)
	}
	boot, err := core.prepareCoreLaunch(false)
	if err != nil || bytes.Contains(boot.runtimeData, []byte("unapplied.example")) {
		t.Fatalf("recovery consumed the selection: %v", err)
	}
	if _, err := core.Start(); err != nil {
		t.Fatal(err)
	}
	check(true)
	if _, err := core.ReloadConfig(); err != nil {
		t.Fatal(err)
	}
	check(true)
	if _, err := core.Shutdown(); err != nil {
		t.Fatal(err)
	}
}

func TestManualStartReconcilesSavedSelectionWithPendingChanges(t *testing.T) {
	core := newEmbeddedServiceFixture(t, `{"inbounds":[{"type":"mixed","listen":"127.0.0.1","listen_port":10001}]}`, embeddedCoreFixture{newInstance: func([]byte) (EmbeddedCoreInstance, error) {
		return autoPolicyFixture{}, nil
	}})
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
	if err := core.PreserveSelectedCoreConfig(); err != nil {
		t.Fatal(err)
	}
	g := NewConfigGeneratorService(db, core.paths, core)
	svc := NewConfigReconcileService(g, nil)
	defer svc.Close()
	svc.reconcile("settings.update")
	if svc.State().Status != "confirmation_required" {
		t.Fatalf("expected an unmanaged file review: %+v", svc.State())
	}
	save := func() {
		t.Helper()
		if result, err := g.GenerateCurrent(); err != nil || !result.Valid {
			t.Fatalf("generate: %v", err)
		}
		if err := g.Apply("config.json"); err != nil {
			t.Fatal(err)
		}
	}
	save()
	if _, err := svc.Start(core); err != nil {
		t.Fatal(err)
	}
	if mixedInboundPort(core.embeddedRun.config) == 10001 || svc.State().Status != "succeeded" {
		t.Fatalf("stale runtime or review: %+v", svc.State())
	}
	if _, err := core.Stop(); err != nil {
		t.Fatal(err)
	}
	// An ordinary stop/start must preserve later automatic updates.
	routes := NewRouteRuleService(db, core.paths, nil)
	rule, err := routes.Create(&model.RouteRuleRequest{Name: "New", Enabled: true, RuleType: "domain_suffix", Values: []string{"new.example"}, Outbound: "block"})
	if err != nil {
		t.Fatal(err)
	}
	svc.reconcile("rules.create")
	if _, err := svc.Start(core); err != nil || !bytes.Contains(core.embeddedRun.config, []byte("new.example")) {
		t.Fatalf("start rolled back a newer publication: %v", err)
	}
	if _, err := core.Stop(); err != nil {
		t.Fatal(err)
	}
	if _, err := routes.Delete(rule.ID); err != nil {
		t.Fatal(err)
	}
	// Re-saving the original content is a new explicit selection.
	save()
	saved, err := os.ReadFile(core.paths.ConfigPath)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(core.paths.ConfigPath, []byte(`{"inbounds":[]}`), 0600); err != nil {
		t.Fatal(err)
	}
	if _, err := svc.Start(core); err == nil || core.IsRunning() {
		t.Fatal("started after a saved file no longer matched its manifest")
	}
	if err := os.WriteFile(core.paths.ConfigPath, saved, 0600); err != nil {
		t.Fatal(err)
	}
	if _, err := svc.Start(core); err != nil || bytes.Contains(core.embeddedRun.config, []byte("new.example")) {
		t.Fatalf("retry ignored a new save: %v", err)
	}
	if _, err := core.Stop(); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(core.paths.ConfigPath, []byte(`{"inbounds":[]}`), 0600); err != nil {
		t.Fatal(err)
	}
	if _, err := svc.ReloadSelected(); err != nil {
		t.Fatal(err)
	}
	if _, err := svc.Start(core); err != nil || mixedInboundPort(core.embeddedRun.config) != 0 {
		t.Fatalf("explicit reload of an edited file did not persist: %v", err)
	}
	if _, err := core.Stop(); err != nil {
		t.Fatal(err)
	}
}

func TestConfigureRuntimeAPIKeepsSelectedPolicy(t *testing.T) {
	const input = `{"route":{"final":"as-saved"},"endpoints":[{"tag":"old"}],"experimental":{"custom_integer":9007199254740993},"services":[{"tag":"other","type":"synthetic"},{"tag":"ackwrap-runtime-api","type":"api","listen":"127.0.0.1","listen_port":9097,"secret":"old"}]}`
	got, err := configureCoreRuntimeAPI([]byte(input), "new")
	if err != nil {
		t.Fatal(err)
	}
	var before, after map[string]json.RawMessage
	_ = json.Unmarshal([]byte(input), &before)
	_ = json.Unmarshal(got, &after)
	for _, key := range []string{"route", "endpoints", "experimental"} {
		if !bytes.Equal(before[key], after[key]) {
			t.Fatalf("runtime API initialization rewrote %q", key)
		}
	}
	var services []any
	if err := json.Unmarshal(after["services"], &services); err != nil || len(services) != 2 || !runtimeAPIServiceMatches(services, "new") {
		t.Fatal("managed runtime API was not refreshed alongside other services")
	}
	for _, malformed := range []string{"[]", "null", "{}{"} {
		if _, err := configureCoreRuntimeAPI([]byte(malformed), "secret"); err == nil {
			t.Fatalf("accepted invalid config %s", malformed)
		}
	}
}

func TestLegacyConfigIsNotRegeneratedToInstallRuntimeAPI(t *testing.T) {
	core := newEmbeddedServiceFixture(t, `{"route":{"rules":[{"domain_suffix":["preserved.example"],"action":"reject"}]}}`, embeddedCoreFixture{newInstance: func([]byte) (EmbeddedCoreInstance, error) {
		return embeddedInstanceFixture{}, nil
	}})
	core.SetRuntimeAPISecret("synthetic")
	original, err := os.ReadFile(core.paths.ConfigPath)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := core.Start(); err != nil {
		t.Fatal(err)
	}
	if !bytes.Contains(core.embeddedRun.config, []byte("preserved.example")) {
		t.Fatal("legacy routing disappeared during runtime API initialization")
	}
	onDisk, err := os.ReadFile(core.paths.ConfigPath)
	if err != nil || !bytes.Equal(onDisk, original) {
		t.Fatal("runtime startup rewrote the saved config")
	}
	if _, err := core.Shutdown(); err != nil {
		t.Fatal(err)
	}
}
