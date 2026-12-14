//go:build linux

package service

import (
	"bytes"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/ackwrap/ackrun/internal/model"
)

func TestAdoptLegacyProtectedConfigKeepsAppliedBytes(t *testing.T) {
	core, generator, firewall, _, devices := protectedPublicationFixture(t)
	setDeviceDirectDomains(t, generator.store, devices[0], "allowed.example")
	generator.paths.BinaryPath = filepath.Join(t.TempDir(), "sing-box")
	if err := generator.store.SetTrafficBypassSettings(&model.TrafficBypassSettings{
		Rules: []model.TrafficBypassRule{{Type: "process_name", Value: "manual-fixture"}},
	}); err != nil {
		t.Fatal(err)
	}
	if _, err := generator.store.CreateRouteRuleSubscription(&model.RouteRuleSubscriptionRequest{
		Name: "Fixture", Enabled: true, Tag: "fixture-test", URL: "https://example.invalid/rules.srs", Format: "binary",
	}); err != nil {
		t.Fatal(err)
	}
	savePolicyCandidate(t, generator)
	selected, err := core.readSelectedCoreConfig()
	if err != nil {
		t.Fatal(err)
	}
	var object map[string]any
	if err := json.Unmarshal(selected.Data, &object); err != nil {
		t.Fatal(err)
	}
	route := object["route"].(map[string]any)
	modified := 0
	for _, item := range route["rules"].([]any) {
		rule := item.(map[string]any)
		names, ok := rule["process_name"].([]any)
		if !ok {
			continue
		}
		if len(names) == 0 || names[len(names)-1] != "manual-fixture" {
			t.Fatal("fixture's user exclusion missing")
		}
		rule["process_name"] = append(names[:len(names)-1], "sing-box", "manual-fixture")
		modified++
	}
	if modified != 2 {
		t.Fatalf("expected a bypass pair, got %d rules", modified)
	}
	found := false
	for _, item := range route["rule_set"].([]any) {
		ref := item.(map[string]any)
		if ref["tag"] != "fixture-test" {
			continue
		}
		old, ok := strings.CutPrefix(ref["url"].(string), embeddedRuleSetBaseURL)
		if !ok {
			t.Fatal("fixture subscription lacks an embedded reference")
		}
		ref["url"] = "http://127.0.0.1:8080" + old
		found = true
	}
	if !found {
		t.Fatal("fixture did not contain a managed URL")
	}
	legacy, err := json.Marshal(object)
	if err != nil {
		t.Fatal(err)
	}
	before, err := firewall.Sources()
	if err != nil {
		t.Fatal(err)
	}
	// A hand-edited exclusion is not a known legacy change.
	edited := bytes.Replace(legacy, []byte(`"manual-fixture"`), []byte(`"different-process"`), 1)
	if err := core.adoptLegacyProtectedConfig(&coreConfigSnapshot{Data: edited}); err == nil {
		t.Fatal("accepted a hand-edited process exclusion")
	}
	legacySnapshot := &coreConfigSnapshot{Data: legacy, BaseDigest: coreConfigDigest(legacy)}
	if err := writeAppliedCoreConfig(core.paths, legacySnapshot); err != nil {
		t.Fatal(err)
	}
	candidate := []byte(`{"route":{"final":"unapproved"}}`)
	if err := os.WriteFile(core.paths.ConfigPath, candidate, 0600); err != nil {
		t.Fatal(err)
	}
	plan, err := core.prepareCoreLaunch(false)
	if err != nil || !plan.snapshot.Manifest.Legacy || !bytes.Equal(legacy, plan.snapshot.Data) {
		t.Fatalf("known legacy config was not read verbatim from the applied snapshot: %v", err)
	}
	if err := core.finishCoreLaunch(plan); err != nil {
		t.Fatal(err)
	}
	// After a successful adoption, a new database draft is not evidence for
	// recovery; the validated snapshot remains usable and is not regenerated.
	if _, err := generator.store.CreateRouteRule(&model.RouteRuleRequest{
		Name: "Unapproved", Enabled: true, RuleType: "domain_suffix", Values: []string{"draft.example"}, Outbound: "direct",
	}); err != nil {
		t.Fatal(err)
	}
	if err := core.adoptLegacyProtectedConfig(&coreConfigSnapshot{Data: legacy}); err == nil ||
		!strings.Contains(err.Error(), "Regenerate and reload") {
		t.Fatalf("uncertified legacy data was approved using a different draft: %v", err)
	}
	if result, err := generator.ReconcileCurrent(); err != nil || !result.Valid {
		t.Fatalf("regular reconcile damaged the adopted config: %v", err)
	}
	again, err := core.prepareCoreLaunch(false)
	if err != nil || !bytes.Equal(again.snapshot.Data, legacy) {
		t.Fatalf("legacy recovery was not idempotent: %v", err)
	}
	saved, err := os.ReadFile(core.paths.ConfigPath)
	if err != nil || !bytes.Equal(saved, candidate) {
		t.Fatal("legacy adoption overwrote the user's selected candidate")
	}
	requireGuardSources(t, firewall, before)
}
