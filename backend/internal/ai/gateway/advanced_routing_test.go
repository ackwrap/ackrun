//go:build with_ai

package gateway

import (
	"bytes"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/ackwrap/ackrun/internal/model"
)

func okChatResponse(text string) []byte {
	return []byte(`{"id":"c1","object":"chat.completion","choices":[{"index":0,"message":{"role":"assistant","content":"` + text + `"},"finish_reason":"stop"}],"usage":{"prompt_tokens":10,"completion_tokens":5}}`)
}

func TestAllMembersManuallyPausedNeverFallsBack(t *testing.T) {
	var hits atomic.Int32
	up := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		hits.Add(1)
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write(okChatResponse("should-not-hit"))
	}))
	defer up.Close()

	plan := Plan{
		ID:       "r-paused",
		Name:     "Paused Group",
		Strategy: "priority",
		Entries: []Entry{
			{Provider: model.AIProvider{ID: "p1", Name: "Alpha", Protocol: "openai", BaseURL: up.URL, Enabled: true}, Key: "k1", Model: "m1", Weight: 1},
			{Provider: model.AIProvider{ID: "p2", Name: "Beta", Protocol: "openai", BaseURL: up.URL, Enabled: true}, Key: "k2", Model: "m2", Weight: 1},
		},
	}

	var recLog model.AIRequest
	srv, key, code := ListenPlan(plan, pickFreePort(t), func(r model.AIRequest) { recLog = r })
	if code != "" {
		t.Fatalf("ListenPlan failed: %s", code)
	}
	defer srv.Close()

	srv.SetSeatPaused("p1|m1", true)
	srv.SetSeatPaused("p2|m2", true)

	body, _ := json.Marshal(map[string]any{
		"model":    "gpt-5",
		"messages": []map[string]any{{"role": "user", "content": "hello"}},
	})
	req := httptest.NewRequest(http.MethodPost, "/v1/chat/completions", bytes.NewReader(body))
	req.Header.Set("Authorization", "Bearer "+key)
	req.Header.Set("Content-Type", "application/json")
	rec := httptest.NewRecorder()
	srv.ServeHTTP(rec, req)

	if rec.Code != http.StatusServiceUnavailable {
		t.Fatalf("expected 503 when all members paused, got %d", rec.Code)
	}
	if hits.Load() != 0 {
		t.Fatalf("expected 0 upstream hits for manually paused members, got %d", hits.Load())
	}
	if recLog.FailoverReason != "all_paused" {
		t.Fatalf("expected failover_reason=all_paused, got %q", recLog.FailoverReason)
	}

	// Simulator must also report all_paused and empty fallback path.
	sim := srv.SimulatePlan(&plan, nil, model.AIIntentConfig{}, nil, model.AIRouteSimulationRequest{}, time.Now())
	if sim.Error != "all_paused" || len(sim.FallbackPath) != 0 {
		t.Fatalf("expected simulator all_paused with empty fallback, got %+v", sim)
	}
	for _, c := range sim.Candidates {
		if !c.Eliminated || c.State != "paused" {
			t.Fatalf("expected every candidate eliminated as paused, got %+v", c)
		}
	}
}

func TestAccountAndModelLevelFailoverCooldown(t *testing.T) {
	var seenKeys []string
	up := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		auth := strings.TrimPrefix(r.Header.Get("Authorization"), "Bearer ")
		seenKeys = append(seenKeys, auth)
		if auth == "k-acct-1" {
			w.Header().Set("Retry-After", "45")
			http.Error(w, "rate limited", http.StatusTooManyRequests)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write(okChatResponse("ok-from-" + auth))
	}))
	defer up.Close()

	pool := &AccountPool{}
	pool.Replace([]Account{
		{ID: "a1", Name: "Account 1", Key: "k-acct-1"},
		{ID: "a2", Name: "Account 2", Key: "k-acct-2"},
	})
	plan := Plan{
		ID:       "r-multi-acct",
		Name:     "Claude Pool",
		Strategy: "priority",
		Entries: []Entry{
			{
				Provider: model.AIProvider{ID: "p-a", Name: "Provider A", Protocol: "openai", BaseURL: up.URL, Enabled: true},
				Accounts: pool,
				Model:    "claude-sonnet",
				Weight:   1,
			},
		},
	}

	srv, key, code := ListenPlan(plan, pickFreePort(t), nil)
	if code != "" {
		t.Fatalf("ListenPlan failed: %s", code)
	}
	defer srv.Close()

	body, _ := json.Marshal(map[string]any{
		"model":    "claude-sonnet",
		"messages": []map[string]any{{"role": "user", "content": "hi"}},
	})
	req := httptest.NewRequest(http.MethodPost, "/v1/chat/completions", bytes.NewReader(body))
	req.Header.Set("Authorization", "Bearer "+key)
	req.Header.Set("Content-Type", "application/json")
	rec := httptest.NewRecorder()
	srv.ServeHTTP(rec, req)

	if rec.Code != 200 {
		t.Fatalf("expected 200 after failing over to account 2, got %d: %s", rec.Code, rec.Body.String())
	}
	if len(seenKeys) != 2 || seenKeys[0] != "k-acct-1" || seenKeys[1] != "k-acct-2" {
		t.Fatalf("expected failover k-acct-1 -> k-acct-2, got %v", seenKeys)
	}

	// Verify Account 1 is cooled down while Account 2 is NOT cooled down.
	now := time.Now()
	if !srv.targetCooldownExpiry("p-a", "a1", "claude-sonnet").After(now) {
		t.Fatal("expected account a1 to be in cooldown")
	}
	if srv.targetCooldownExpiry("p-a", "a2", "claude-sonnet").After(now) {
		t.Fatal("expected account a2 NOT to be in cooldown")
	}

	// Model-level cooldown: 503 on model-x should NOT cool down model-y on same account.
	srv.markTargetCooldown("p-a", "a2", "model-x", 30*time.Second, false)
	if !srv.targetCooldownExpiry("p-a", "a2", "model-x").After(now) {
		t.Fatal("expected model-x in cooldown")
	}
	if srv.targetCooldownExpiry("p-a", "a2", "model-y").After(now) {
		t.Fatal("expected model-y NOT in cooldown")
	}
}

func TestNestedRouteGroupsQuotaAndContextStrategies(t *testing.T) {
	var hitOrder []string
	upSonnet := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		hitOrder = append(hitOrder, "sonnet:"+strings.TrimPrefix(r.Header.Get("Authorization"), "Bearer "))
		http.Error(w, "overloaded", http.StatusServiceUnavailable)
	}))
	defer upSonnet.Close()

	upGPT := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		hitOrder = append(hitOrder, "gpt")
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write(okChatResponse("from-gpt-fallback"))
	}))
	defer upGPT.Close()

	sonnetPool := &AccountPool{}
	sonnetPool.Replace([]Account{
		{ID: "a-low", Name: "Low Quota", Key: "k-low"},
		{ID: "a-high", Name: "High Quota", Key: "k-high"},
		{ID: "a-unknown", Name: "Unknown Quota", Key: "k-unk"},
		{ID: "a-zero", Name: "Exhausted", Key: "k-zero"},
	})

	sonnetGroup := Plan{
		ID:       "r-sonnet",
		Name:     "Claude Sonnet Group",
		Strategy: "quota",
		Entries: []Entry{
			{
				Provider: model.AIProvider{
					ID: "p-sonnet", Name: "Provider A", Protocol: "openai", BaseURL: upSonnet.URL, Enabled: true,
					ModelCatalog: []model.AIModelSpec{{ID: "claude-sonnet", ContextWindow: 200000}},
				},
				Accounts: sonnetPool,
				Model:    "claude-sonnet",
				Weight:   1,
			},
		},
	}
	gptGroup := Plan{
		ID:       "r-gpt",
		Name:     "GPT Fallback Group",
		Strategy: "priority",
		Entries: []Entry{
			{
				Provider: model.AIProvider{
					ID: "p-gpt", Name: "Provider B", Protocol: "openai", BaseURL: upGPT.URL, Enabled: true,
					ModelCatalog: []model.AIModelSpec{{ID: "gpt-5", ContextWindow: 128000}},
				},
				Key:    "k-gpt",
				Model:  "gpt-5",
				Weight: 1,
			},
		},
	}
	rootPlan := Plan{
		ID:       "r-root",
		Name:     "Default Smart Route",
		Strategy: "priority",
		Entries: []Entry{
			{SubPlan: &sonnetGroup, Weight: 1},
			{SubPlan: &gptGroup, Weight: 1},
		},
	}

	srv, key, code := ListenPlan(rootPlan, pickFreePort(t), nil)
	if code != "" {
		t.Fatalf("ListenPlan failed: %s", code)
	}
	defer srv.Close()

	// Seed verified quota snapshots: high=85%, low=20%, zero=0% (exhausted), unknown omitted.
	srv.SetQuotaSnapshots([]model.AIProviderQuota{
		{ProviderID: "p-sonnet", AccountID: "a-low", Supported: true, Windows: []model.AIQuotaWindow{{Name: "Budget", UsedPercent: 80, Amount: 8, Limit: 10, Unit: "USD"}}},
		{ProviderID: "p-sonnet", AccountID: "a-high", Supported: true, Windows: []model.AIQuotaWindow{{Name: "Budget", UsedPercent: 15, Amount: 1.5, Limit: 10, Unit: "USD"}}},
		{ProviderID: "p-sonnet", AccountID: "a-zero", Supported: true, Windows: []model.AIQuotaWindow{{Name: "Budget", UsedPercent: 100, Amount: 10, Limit: 10, Unit: "USD"}}},
	})

	body, _ := json.Marshal(map[string]any{
		"model":    "auto",
		"messages": []map[string]any{{"role": "user", "content": "implement feature"}},
	})
	req := httptest.NewRequest(http.MethodPost, "/v1/chat/completions", bytes.NewReader(body))
	req.Header.Set("Authorization", "Bearer "+key)
	req.Header.Set("Content-Type", "application/json")
	rec := httptest.NewRecorder()
	srv.ServeHTTP(rec, req)

	if rec.Code != 200 {
		t.Fatalf("expected 200 via nested GPT fallback, got %d", rec.Code)
	}
	// Verify quota ordering: high (85%) -> low (20%) -> unknown (not treated as 0!) -> exhausted (0%) -> nested GPT fallback!
	wantOrder := []string{"sonnet:k-high", "sonnet:k-low", "sonnet:k-unk", "sonnet:k-zero", "gpt"}
	if strings.Join(hitOrder, ",") != strings.Join(wantOrder, ",") {
		t.Fatalf("unexpected quota + nested failover order:\ngot:  %v\nwant: %v", hitOrder, wantOrder)
	}

	snap := srv.TelemetrySnapshot()
	if snap == nil || len(snap.Tree) != 1 || len(snap.Tree[0].Children) != 2 {
		t.Fatalf("expected nested topology tree with 2 child routes, got %+v", snap)
	}
	if snap.Tree[0].Children[0].Name != "Claude Sonnet Group" || len(snap.Tree[0].Children[0].Children) != 4 {
		t.Fatalf("expected 4 account leaves under Claude Sonnet Group, got %+v", snap.Tree[0].Children[0])
	}
	if len(snap.Decisions) == 0 || strings.Join(snap.Decisions[0].RoutePath, " > ") != "Default Smart Route > GPT Fallback Group" {
		t.Fatalf("expected nested route_path on decision, got %+v", snap.Decisions)
	}

	// Test context-first strategy: 8K model eliminated when estimated prompt exceeds 8K; 128K picked over 1M as best-fit.
	ctxPlan := Plan{
		ID:       "r-ctx",
		Name:     "Context Route",
		Strategy: "context",
		Entries: []Entry{
			{Provider: model.AIProvider{ID: "p-small", Name: "Small", Protocol: "openai", BaseURL: upGPT.URL, Enabled: true, ModelCatalog: []model.AIModelSpec{{ID: "m-8k", ContextWindow: 8192}}}, Key: "k", Model: "m-8k"},
			{Provider: model.AIProvider{ID: "p-huge", Name: "Huge", Protocol: "openai", BaseURL: upGPT.URL, Enabled: true, ModelCatalog: []model.AIModelSpec{{ID: "m-1m", ContextWindow: 1000000}}}, Key: "k", Model: "m-1m"},
			{Provider: model.AIProvider{ID: "p-med", Name: "Med", Protocol: "openai", BaseURL: upGPT.URL, Enabled: true, ModelCatalog: []model.AIModelSpec{{ID: "m-128k", ContextWindow: 128000}}}, Key: "k", Model: "m-128k"},
		},
	}
	sim := srv.SimulatePlan(&ctxPlan, nil, model.AIIntentConfig{}, nil, model.AIRouteSimulationRequest{
		ContextChars: 40000, // ~11.4k tokens -> exceeds 8k, fits 128k (best-fit) and 1M
	}, time.Now())
	if len(sim.FallbackPath) != 2 || !strings.HasPrefix(sim.FallbackPath[0], "Med/") || !strings.HasPrefix(sim.FallbackPath[1], "Huge/") {
		t.Fatalf("expected context best-fit Med -> Huge (eliminating Small), got fallback=%v candidates=%+v", sim.FallbackPath, sim.Candidates)
	}
}

func TestAdvancedConditionsAndIntentRouting(t *testing.T) {
	// Test weekday, project and intent conditions.
	mon := time.Date(2026, 12, 21, 10, 0, 0, 0, time.Local) // Monday (1)
	sun := time.Date(2026, 12, 20, 10, 0, 0, 0, time.Local) // Sunday (0)
	rule := model.AIConditionRule{
		ID:           "c1",
		Name:         "Weekday Ackrun Coding",
		Enabled:      true,
		Weekdays:     []int{1, 2, 3, 4, 5},
		Project:      "ackrun",
		Intent:       "coding",
		TargetSource: "r-coding",
	}
	if !MatchesConditionContext(rule, ConditionInput{Project: `H:\tools\ackrun`, Intent: "coding", Now: mon}) {
		t.Fatal("expected weekday+project+intent condition to match")
	}
	if MatchesConditionContext(rule, ConditionInput{Project: `H:\tools\ackrun`, Intent: "coding", Now: sun}) {
		t.Fatal("expected Sunday NOT to match Mon-Fri condition")
	}
	if MatchesConditionContext(rule, ConditionInput{Project: `H:\other`, Intent: "coding", Now: mon}) {
		t.Fatal("expected other project NOT to match")
	}

	// Test heuristic + LLM intent routing with graceful failure fallback.
	var targetHit string
	upDefault := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		targetHit = "default"
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write(okChatResponse("default"))
	}))
	defer upDefault.Close()
	upCoding := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		targetHit = "coding"
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write(okChatResponse("coding"))
	}))
	defer upCoding.Close()

	var classifierFail atomic.Bool
	upClassifier := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if classifierFail.Load() {
			http.Error(w, "classifier down", http.StatusInternalServerError)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write(okChatResponse("coding"))
	}))
	defer upClassifier.Close()

	defaultPlan := Plan{
		ID: "p-def", Name: "Default", Strategy: "priority",
		Entries: []Entry{{Provider: model.AIProvider{ID: "p-def", Name: "Default", Protocol: "openai", BaseURL: upDefault.URL, Enabled: true}, Key: "k", Model: "m-def"}},
	}
	codingPlan := Plan{
		ID: "p-code", Name: "Coding", Strategy: "priority",
		Entries: []Entry{{Provider: model.AIProvider{ID: "p-code", Name: "Coding", Protocol: "openai", BaseURL: upCoding.URL, Enabled: true}, Key: "k", Model: "m-code"}},
	}
	classifierPlan := Plan{
		ID: "p-cls", Name: "Classifier", Strategy: "priority",
		Entries: []Entry{{Provider: model.AIProvider{ID: "p-cls", Name: "Classifier", Protocol: "openai", BaseURL: upClassifier.URL, Enabled: true}, Key: "k", Model: "m-fast"}},
	}

	srv, key, code := ListenPlan(defaultPlan, pickFreePort(t), nil)
	if code != "" {
		t.Fatalf("ListenPlan failed: %s", code)
	}
	defer srv.Close()

	sendChat := func(prompt string) int {
		targetHit = ""
		body, _ := json.Marshal(map[string]any{
			"model":    "auto",
			"messages": []map[string]any{{"role": "user", "content": prompt}},
		})
		req := httptest.NewRequest(http.MethodPost, "/v1/chat/completions", bytes.NewReader(body))
		req.Header.Set("Authorization", "Bearer "+key)
		req.Header.Set("Content-Type", "application/json")
		rec := httptest.NewRecorder()
		srv.ServeHTTP(rec, req)
		return rec.Code
	}

	// Default disabled: coding prompt still hits defaultPlan.
	if status := sendChat("please refactor this Go func main()"); status != 200 || targetHit != "default" {
		t.Fatalf("expected default when intent disabled, status=%d hit=%q", status, targetHit)
	}

	// Enable heuristic mode: coding prompt routes to codingPlan.
	srv.SetIntentConfig(model.AIIntentConfig{Enabled: true, Mode: "heuristic"}, map[string]*Plan{"coding": &codingPlan}, nil)
	if status := sendChat("please refactor this Go func main()"); status != 200 || targetHit != "coding" {
		t.Fatalf("expected heuristic coding intent -> codingPlan, status=%d hit=%q", status, targetHit)
	}

	// Enable LLM mode: classifier succeeds -> routes to codingPlan.
	srv.SetIntentConfig(model.AIIntentConfig{Enabled: true, Mode: "llm", TimeoutMs: 2000}, map[string]*Plan{"coding": &codingPlan}, &classifierPlan)
	if status := sendChat("ambiguous prompt"); status != 200 || targetHit != "coding" {
		t.Fatalf("expected llm coding intent -> codingPlan, status=%d hit=%q", status, targetHit)
	}

	// LLM classifier fails -> gracefully falls back to defaultPlan without failing request!
	classifierFail.Store(true)
	if status := sendChat("ambiguous prompt"); status != 200 || targetHit != "default" {
		t.Fatalf("expected graceful fallback to default when classifier fails, status=%d hit=%q", status, targetHit)
	}
}
