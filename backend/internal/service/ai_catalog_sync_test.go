//go:build with_ai

package service

import (
	"context"
	"io"
	"net/http"
	"net/http/httptest"
	"slices"
	"testing"

	"github.com/ackwrap/ackrun/internal/model"
)

func TestCatalogSyncConcurrentChanges(t *testing.T) {
	gw := newPhase9AIGateway(t)
	defer gw.Close()
	p := model.AIProvider{Name: "test", Protocol: "openai", BaseURL: "http://127.0.0.1:10001", Models: []string{"m", "keep"}, Enabled: true}
	if _, code := gw.EditWithResult(model.AIEdit{Action: "provider", Provider: p}); code != "" {
		t.Fatal(code)
	}
	p = gw.Status().Workspace.Providers[0]
	edited := false
	catalog := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if !edited {
			edited = true
			// Simulate another window saving a manual change during the fetch.
			_, code := gw.EditWithResult(model.AIEdit{Action: "model_spec", ID: p.ID, ModelSpec: model.AIModelSpec{ID: "m", ContextWindow: 32000}})
			if code != "" {
				t.Errorf("parallel edit: %s", code)
			}
		}
		_, _ = io.WriteString(w, `{"data":[{"id":"m","context_length":64000}]}`)
	}))
	defer catalog.Close()
	preview := func() model.AIEdit {
		t.Helper()
		result, code := gw.PreviewCatalogSync(t.Context(), p.ID, catalog.URL)
		if code != "" {
			t.Fatal(code)
		}
		v := result["catalog_sync"].(model.AICatalogSyncPreview)
		if len(v.Items) != 1 {
			t.Fatal("missing catalog preview")
		}
		return model.AIEdit{Action: "catalog_sync_apply", ID: p.ID, CatalogRevision: v.Revision, ModelCatalog: []model.AIModelSpec{v.Items[0].Proposed}}
	}
	reject := func(edit model.AIEdit) {
		t.Helper()
		if _, code := gw.EditWithResult(edit); code != "AI_PLAN_CHANGED" {
			t.Fatalf("stale preview accepted: %s", code)
		}
	}
	reject(preview())
	current := gw.Status().Workspace.Providers[0]
	if len(current.ModelCatalog) != 1 || current.ModelCatalog[0].ContextWindow != 32000 {
		t.Fatal("manual edit overwritten")
	}
	edit := preview()
	current.Models = []string{"keep"}
	current.ModelCatalog = nil
	if _, code := gw.EditWithResult(model.AIEdit{Action: "provider", ID: current.ID, Provider: current}); code != "" {
		t.Fatal(code)
	}
	reject(edit)
	edit.CatalogRevision = catalogRevision(&gw.Status().Workspace.Providers[0])
	reject(edit)
	if slices.Contains(gw.Status().Workspace.Providers[0].Models, "m") {
		t.Fatal("removed model was recreated")
	}
}

func TestPhase14CatalogSyncPreviewAndApply(t *testing.T) {
	gw := newPhase9AIGateway(t)
	defer gw.Close()

	// Save provider with two models and custom alias/api_format/disabled on one.
	if _, code := gw.EditWithResult(model.AIEdit{
		Action: "provider",
		APIKey: "sk-test-123",
		Provider: model.AIProvider{
			Name:     "SyncProv",
			Protocol: "openai",
			BaseURL:  "https://api.openai.com/v1",
			Enabled:  true,
			Models:   []string{"claude-sonnet-4-5", "gpt-5", "unmatched-local"},
			ModelCatalog: []model.AIModelSpec{
				{
					ID:        "claude-sonnet-4-5",
					Alias:     "sonnet",
					APIFormat: "messages",
					Disabled:  true,
				},
			},
		},
	}); code != "" {
		t.Fatalf("save provider failed: %s", code)
	}
	provID := gw.Status().Workspace.Providers[0].ID

	// Verify model_spec api_format validation.
	if _, code := gw.EditWithResult(model.AIEdit{
		Action:    "model_spec",
		ID:        provID,
		ModelSpec: model.AIModelSpec{ID: "gpt-5", APIFormat: "invalid_fmt"},
	}); code != "AI_INVALID" {
		t.Fatalf("expected AI_INVALID for bad api_format, got %q", code)
	}
	if _, code := gw.EditWithResult(model.AIEdit{
		Action:    "model_spec",
		ID:        provID,
		ModelSpec: model.AIModelSpec{ID: "gpt-5", APIFormat: "responses"},
	}); code != "" {
		t.Fatalf("expected valid api_format=responses to save, got %q", code)
	}

	// Verify privacy mask_restore validation & preview.
	if _, code := gw.EditWithResult(model.AIEdit{
		Action: "privacy_settings",
		Privacy: model.AIPrivacyConfig{
			Enabled:        true,
			Action:         "mask_restore",
			BuiltinAPIKeys: true,
		},
	}); code != "" {
		t.Fatalf("privacy mask_restore save failed: %q", code)
	}

	// Mock OpenRouter-compatible public catalog server.
	catalogSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		_, _ = io.WriteString(w, `{
			"data": [
				{
					"id": "anthropic/claude-sonnet-4.5",
					"context_length": 200000,
					"architecture": {"input_modalities": ["text", "image"]},
					"supported_parameters": ["tools", "reasoning"],
					"pricing": {"prompt": "0.000003", "completion": "0.000015", "input_cache_read": "0.0000003", "input_cache_write": "0.00000375"}
				},
				{
					"id": "openai/gpt-5",
					"context_length": 400000,
					"architecture": {"input_modalities": ["text", "image"]},
					"supported_parameters": ["tools", "include_reasoning"],
					"pricing": {"prompt": "0.00000125", "completion": "0.00001"}
				}
			]
		}`)
	}))
	defer catalogSrv.Close()

	res, code := gw.PreviewCatalogSync(context.Background(), provID, catalogSrv.URL)
	if code != "" {
		t.Fatalf("PreviewCatalogSync failed: %s", code)
	}
	preview, ok := res["catalog_sync"].(model.AICatalogSyncPreview)
	if !ok || preview.Revision == "" {
		t.Fatalf("unexpected preview payload: %#v", res)
	}
	if preview.FetchedCount != 2 || preview.MatchedCount != 2 || preview.ChangedCount != 2 {
		t.Fatalf("unexpected counts: %+v", preview)
	}

	proposed := make([]model.AIModelSpec, 0, len(preview.Items))
	for _, it := range preview.Items {
		proposed = append(proposed, it.Proposed)
	}
	apply := model.AIEdit{Action: "catalog_sync_apply", ID: provID, ModelCatalog: proposed}
	if _, code := gw.EditWithResult(apply); code != "AI_PLAN_CHANGED" {
		t.Fatalf("apply without preview revision: %s", code)
	}
	apply.CatalogRevision = preview.Revision
	if _, code := gw.EditWithResult(apply); code != "" {
		t.Fatalf("catalog_sync_apply failed: %s", code)
	}
	if _, code := gw.EditWithResult(apply); code != "AI_PLAN_CHANGED" {
		t.Fatalf("replayed preview: %s", code)
	}

	st := gw.Status()
	var prov *model.AIProvider
	for i := range st.Workspace.Providers {
		if st.Workspace.Providers[i].ID == provID {
			prov = &st.Workspace.Providers[i]
			break
		}
	}
	if prov == nil {
		t.Fatal("provider missing after apply")
	}
	byID := map[string]model.AIModelSpec{}
	for _, sp := range prov.ModelCatalog {
		byID[sp.ID] = sp
	}
	sonnet := byID["claude-sonnet-4-5"]
	if sonnet.ContextWindow != 200000 || !sonnet.SupportsVision || !sonnet.SupportsTools || !sonnet.SupportsReasoning ||
		sonnet.InputPrice != 3 || sonnet.OutputPrice != 15 || sonnet.CacheReadPrice != 0.3 || sonnet.CacheWritePrice != 3.75 {
		t.Fatalf("sonnet metadata mismatch: %+v", sonnet)
	}
	// Existing alias, api_format, and disabled must be preserved.
	if sonnet.Alias != "sonnet" || sonnet.APIFormat != "messages" || !sonnet.Disabled {
		t.Fatalf("sonnet user overrides were lost: %+v", sonnet)
	}
	gpt5 := byID["gpt-5"]
	if gpt5.ContextWindow != 400000 || gpt5.InputPrice != 1.25 || gpt5.OutputPrice != 10 || gpt5.APIFormat != "responses" {
		t.Fatalf("gpt5 metadata/override mismatch: %+v", gpt5)
	}

	// Second preview should report 0 changes.
	res2, code2 := gw.PreviewCatalogSync(context.Background(), provID, catalogSrv.URL)
	if code2 != "" {
		t.Fatalf("second preview failed: %s", code2)
	}
	preview2 := res2["catalog_sync"].(model.AICatalogSyncPreview)
	if preview2.ChangedCount != 0 {
		t.Fatalf("expected 0 changed after apply, got %+v", preview2)
	}

	// Verify IsCompact condition rule works in simulator.
	if _, code := gw.EditWithResult(model.AIEdit{
		Action: "condition_rule_save",
		ConditionRule: model.AIConditionRule{
			Name:         "Compact Only",
			Enabled:      true,
			IsCompact:    true,
			TargetSource: provID,
			TargetModel:  "gpt-5",
		},
	}); code != "" {
		t.Fatalf("condition_rule_save failed: %s", code)
	}
	simRes, simCode := gw.Preview(model.AIEdit{
		Action: "route_simulate",
		Simulation: &model.AIRouteSimulationRequest{
			Source:    provID,
			IsCompact: true,
		},
	})
	if simCode != "" {
		t.Fatalf("route_simulate failed: %s", simCode)
	}
	sim := simRes["simulation"].(model.AIRouteSimulationResult)
	if sim.MatchedRule != "Compact Only" {
		t.Fatalf("expected Compact Only match, got %+v", sim)
	}
	if len(sim.Candidates) == 0 || sim.Candidates[0].APIFormat != "responses" {
		t.Fatalf("expected candidate api_format=responses, got %+v", sim.Candidates)
	}
}

func TestCatalogSyncMultiFormatAndProviderAffinity(t *testing.T) {
	gw := newPhase9AIGateway(t)
	defer gw.Close()

	// DeepSeek official provider: should prefer "deepseek" entry over third-party resellers in models.dev.
	if _, code := gw.EditWithResult(model.AIEdit{
		Action: "provider",
		APIKey: "sk-ds-test",
		Provider: model.AIProvider{
			Name:     "DeepSeek Official",
			Protocol: "openai",
			BaseURL:  "https://api.deepseek.com/v1",
			Enabled:  true,
			Models:   []string{"deepseek-chat", "claude-sonnet-4-5-20250929"},
		},
	}); code != "" {
		t.Fatalf("save provider failed: %s", code)
	}
	provID := gw.Status().Workspace.Providers[0].ID

	// 1. models.dev payload (prices already in USD / 1M tokens)
	modelsDevSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		_, _ = io.WriteString(w, `{
			"reseller": {
				"id": "reseller",
				"models": {
					"deepseek-chat": {
						"id": "deepseek-chat",
						"tool_call": true,
						"limit": {"context": 64000},
						"cost": {"input": 9.99, "output": 19.99}
					}
				}
			},
			"deepseek": {
				"id": "deepseek",
				"models": {
					"deepseek-chat": {
						"id": "deepseek-chat",
						"tool_call": true,
						"reasoning": true,
						"modalities": {"input": ["text", "image"]},
						"limit": {"context": 128000},
						"cost": {"input": 0.27, "output": 1.1, "cache_read": 0.07}
					}
				}
			}
		}`)
	}))
	defer modelsDevSrv.Close()

	res, code := gw.PreviewCatalogSync(context.Background(), provID, modelsDevSrv.URL)
	if code != "" {
		t.Fatalf("models.dev preview failed: %s", code)
	}
	preview := res["catalog_sync"].(model.AICatalogSyncPreview)
	if preview.MatchedCount != 1 || len(preview.Items) != 1 {
		t.Fatalf("expected 1 models.dev match, got %+v", preview)
	}
	prop := preview.Items[0].Proposed
	if prop.InputPrice != 0.27 || prop.OutputPrice != 1.1 || prop.CacheReadPrice != 0.07 ||
		prop.ContextWindow != 128000 || !prop.SupportsTools || !prop.SupportsVision || !prop.SupportsReasoning {
		t.Fatalf("expected official deepseek affinity pricing & caps, got %+v", prop)
	}

	// 2. LiteLLM payload (USD per token + sample_spec + dated model normalization)
	litellmSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		_, _ = io.WriteString(w, `{
			"sample_spec": {"max_input_tokens": 1},
			"claude-sonnet-4-5": {
				"litellm_provider": "anthropic",
				"max_input_tokens": 200000,
				"input_cost_per_token": 0.000003,
				"output_cost_per_token": 0.000015,
				"cache_read_input_token_cost": 0.0000003,
				"cache_creation_input_token_cost": 0.00000375,
				"supports_function_calling": true,
				"supports_vision": true,
				"supports_reasoning": true
			}
		}`)
	}))
	defer litellmSrv.Close()

	res2, code2 := gw.PreviewCatalogSync(context.Background(), provID, litellmSrv.URL)
	if code2 != "" {
		t.Fatalf("LiteLLM preview failed: %s", code2)
	}
	preview2 := res2["catalog_sync"].(model.AICatalogSyncPreview)
	if preview2.MatchedCount != 1 || len(preview2.Items) != 1 || preview2.Items[0].ModelID != "claude-sonnet-4-5-20250929" {
		t.Fatalf("expected dated LiteLLM match, got %+v", preview2)
	}
	prop2 := preview2.Items[0].Proposed
	if prop2.ContextWindow != 200000 || prop2.InputPrice != 3.0 || prop2.OutputPrice != 15.0 ||
		prop2.CacheReadPrice != 0.3 || prop2.CacheWritePrice != 3.75 || !prop2.SupportsVision || !prop2.SupportsReasoning {
		t.Fatalf("unexpected LiteLLM parsed spec: %+v", prop2)
	}
}
