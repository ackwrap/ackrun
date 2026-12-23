//go:build with_ai

package service

import (
	"path/filepath"
	"slices"
	"testing"

	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/paths"
	"github.com/ackwrap/ackrun/internal/store"
)

func newPhase9AIGateway(t *testing.T) *AIGateway {
	t.Helper()
	dir := t.TempDir()
	db, err := store.Open(filepath.Join(dir, "phase9.db"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { db.Close() })
	var svc AIGateway
	svc.Configure(db, &paths.Paths{DataDir: dir})
	t.Cleanup(svc.Close)
	return &svc
}

func TestPhase9AutoGroupNestedRoutesCycleAndSimulator(t *testing.T) {
	gw := newPhase9AIGateway(t)

	// Create two providers sharing "claude-sonnet-4-5" (one with vendor prefix) and "gpt-5".
	if code := gw.Edit(model.AIEdit{
		Action: "provider",
		APIKey: "sk-prov-a-1234567890",
		Provider: model.AIProvider{
			Name:     "Direct Anthropic",
			Protocol: "anthropic",
			BaseURL:  "https://api.anthropic.com/v1",
			Enabled:  true,
			Models:   []string{"claude-sonnet-4-5", "claude-haiku-4-5"},
			ModelCatalog: []model.AIModelSpec{
				{ID: "claude-sonnet-4-5", ContextWindow: 200000, InputPrice: 3, OutputPrice: 15},
			},
		},
	}); code != "" {
		t.Fatalf("create provider A failed: %s", code)
	}
	if code := gw.Edit(model.AIEdit{
		Action: "provider",
		APIKey: "sk-prov-b-1234567890",
		Provider: model.AIProvider{
			Name:     "OpenRouter",
			Protocol: "openai",
			BaseURL:  "https://openrouter.ai/api/v1",
			Enabled:  true,
			Models:   []string{"anthropic/claude-sonnet-4-5", "openai/gpt-5"},
			ModelCatalog: []model.AIModelSpec{
				{ID: "anthropic/claude-sonnet-4-5", ContextWindow: 200000, InputPrice: 3.5, OutputPrice: 16},
				{ID: "openai/gpt-5", ContextWindow: 128000, InputPrice: 2, OutputPrice: 8},
			},
		},
	}); code != "" {
		t.Fatalf("create provider B failed: %s", code)
	}

	// 9.01: Auto-group preview should detect claude-sonnet-4-5 across both providers.
	preview, code := gw.Preview(model.AIEdit{Action: "auto_group_preview"})
	if code != "" {
		t.Fatalf("auto_group_preview failed: %s", code)
	}
	groups, ok := preview["groups"].([]model.AIAutoGroupSuggestion)
	if !ok || len(groups) != 1 || groups[0].Key != "claude-sonnet-4-5" || len(groups[0].Members) != 2 || groups[0].Exists {
		t.Fatalf("unexpected auto-group preview: %+v", preview)
	}

	// Create auto-group with quota strategy.
	if code := gw.Edit(model.AIEdit{
		Action: "route_auto_group",
		Model:  "claude-sonnet-4-5",
		Route:  model.AIRoute{Strategy: "quota"},
	}); code != "" {
		t.Fatalf("route_auto_group failed: %s", code)
	}

	// Subsequent preview should mark the group as already existing.
	preview2, _ := gw.Preview(model.AIEdit{Action: "auto_group_preview"})
	groups2 := preview2["groups"].([]model.AIAutoGroupSuggestion)
	if len(groups2) != 1 || !groups2[0].Exists {
		t.Fatalf("expected auto-group marked exists=true, got %+v", groups2)
	}

	st := gw.Status()
	if len(st.Workspace.Routes) != 1 {
		t.Fatalf("expected 1 auto-created route, got %d", len(st.Workspace.Routes))
	}
	sonnetRoute := st.Workspace.Routes[0]
	provB := st.Workspace.Providers[1]

	// Create a fallback GPT route, then a parent nested route referencing both!
	if code := gw.Edit(model.AIEdit{
		Action: "route",
		Route: model.AIRoute{
			Name:     "GPT Fallback",
			Strategy: "context",
			Members:  []model.AITarget{{Provider: provB.ID, Model: "openai/gpt-5", Weight: 1}},
		},
	}); code != "" {
		t.Fatalf("create GPT route failed: %s", code)
	}
	st = gw.Status()
	var gptRoute model.AIRoute
	for _, r := range st.Workspace.Routes {
		if r.Name == "GPT Fallback" {
			gptRoute = r
		}
	}

	// 9.02: Create nested parent route.
	if code := gw.Edit(model.AIEdit{
		Action: "route",
		Route: model.AIRoute{
			Name:     "Smart Coding Root",
			Strategy: "priority",
			Members: []model.AITarget{
				{Route: sonnetRoute.ID, Weight: 1},
				{Route: gptRoute.ID, Weight: 1},
			},
		},
	}); code != "" {
		t.Fatalf("create nested parent route failed: %s", code)
	}
	st = gw.Status()
	var rootRoute model.AIRoute
	for _, r := range st.Workspace.Routes {
		if r.Name == "Smart Coding Root" {
			rootRoute = r
		}
	}

	// Self-cycle MUST be rejected with AI_ROUTE_CYCLE.
	if code := gw.Edit(model.AIEdit{
		Action: "route",
		Route: model.AIRoute{
			ID:       gptRoute.ID,
			Name:     gptRoute.Name,
			Strategy: "priority",
			Members:  []model.AITarget{{Route: gptRoute.ID, Weight: 1}},
		},
	}); code != "AI_ROUTE_CYCLE" {
		t.Fatalf("expected AI_ROUTE_CYCLE on self-reference, got %q", code)
	}

	// Indirect cycle (sonnetRoute -> rootRoute -> sonnetRoute) MUST be rejected with AI_ROUTE_CYCLE.
	if code := gw.Edit(model.AIEdit{
		Action: "route",
		Route: model.AIRoute{
			ID:       sonnetRoute.ID,
			Name:     sonnetRoute.Name,
			Strategy: "quota",
			Members:  []model.AITarget{{Route: rootRoute.ID, Weight: 1}},
		},
	}); code != "AI_ROUTE_CYCLE" {
		t.Fatalf("expected AI_ROUTE_CYCLE on indirect cycle, got %q", code)
	}

	// Deleting a child route referenced by parent MUST be rejected with AI_REFERENCED.
	if code := gw.Edit(model.AIEdit{
		Action: "delete_route",
		ID:     sonnetRoute.ID,
	}); code != "AI_REFERENCED" {
		t.Fatalf("expected AI_REFERENCED deleting nested child route, got %q", code)
	}

	// 9.05 & 9.06: Save advanced condition (weekdays + project + intent) & intent settings.
	if code := gw.Edit(model.AIEdit{
		Action: "intent_settings",
		Intent: model.AIIntentConfig{
			Enabled:       true,
			Mode:          "heuristic",
			IntentTargets: map[string]string{"coding": rootRoute.ID},
		},
	}); code != "" {
		t.Fatalf("save intent_settings failed: %s", code)
	}
	if code := gw.Edit(model.AIEdit{
		Action: "condition_rule_save",
		ConditionRule: model.AIConditionRule{
			Name:         "Ackrun Workdays",
			Enabled:      true,
			Weekdays:     []int{5, 1, 1, 3},
			Project:      "ackrun",
			Intent:       "coding",
			TargetSource: rootRoute.ID,
		},
	}); code != "" {
		t.Fatalf("save advanced condition rule failed: %s", code)
	}
	st = gw.Status()
	if !slices.Equal(st.Workspace.Settings.ConditionRules[0].Weekdays, []int{1, 3, 5}) {
		t.Fatalf("expected normalized weekdays [1 3 5], got %v", st.Workspace.Settings.ConditionRules[0].Weekdays)
	}

	// 9.08: Full route simulation while gateway is stopped.
	simOut, code := gw.Preview(model.AIEdit{
		Action: "route_simulate",
		Simulation: &model.AIRouteSimulationRequest{
			Source:     gptRoute.ID,
			Client:     "codex",
			Project:    `H:\tools\ackrun`,
			SampleText: "refactor Go func main() and add unit test",
			HasWeekday: true,
			Weekday:    1, // Monday -> matches "Ackrun Workdays" -> routes to Smart Coding Root!
		},
	})
	if code != "" {
		t.Fatalf("route_simulate failed: %s", code)
	}
	sim := simOut["simulation"].(model.AIRouteSimulationResult)
	if sim.MatchedRule != "Ackrun Workdays" || sim.DetectedIntent != "coding" || sim.EffectiveRoute != "Smart Coding Root" {
		t.Fatalf("unexpected simulation result: %+v", sim)
	}
	if len(sim.FallbackPath) != 3 {
		t.Fatalf("expected 3 flattened nested candidates in fallback path, got %v", sim.FallbackPath)
	}
}
