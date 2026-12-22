//go:build with_ai

package gateway

import (
	"context"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/ackwrap/ackrun/internal/model"
	"github.com/gorilla/websocket"
)

func TestAIRoutingStrategies(t *testing.T) {
	now := time.Unix(1700000000, 0)
	s := &Server{lifetime: context.Background(), now: func() time.Time { return now }}
	makePlan := func(strategy string) *Plan {
		return &Plan{
			ID:       "r-" + strategy,
			Name:     strategy,
			Strategy: strategy,
			Entries: []Entry{
				{Provider: model.AIProvider{ID: "p1", Name: "P1", Protocol: "openai", BaseURL: "https://a.invalid/v1", InputPrice: 5, OutputPrice: 15}, Model: "m1", Weight: 3},
				{Provider: model.AIProvider{ID: "p2", Name: "P2", Protocol: "openai", BaseURL: "https://b.invalid/v1", InputPrice: 1, OutputPrice: 2}, Model: "m2", Weight: 1},
			},
		}
	}

	// 1. Weighted smooth round-robin (3:1 over 4 picks -> 3x p1, 1x p2, never 3 consecutive before interleaving).
	wPlan := makePlan("weighted")
	var wPicks []string
	for i := 0; i < 4; i++ {
		ord := s.selectEntries(wPlan, false, "", "")
		wPicks = append(wPicks, ord[0].Provider.ID)
	}
	if !slices.Equal(wPicks, []string{"p1", "p1", "p2", "p1"}) {
		t.Fatalf("smooth weighted picks got %v want [p1 p1 p2 p1]", wPicks)
	}

	// 2. Cost strategy prefers cheaper p2 first.
	cOrd := s.selectEntries(makePlan("cost"), false, "", "")
	if cOrd[0].Provider.ID != "p2" {
		t.Fatalf("cost strategy picked %s want p2", cOrd[0].Provider.ID)
	}

	// 3. Latency strategy prefers faster seat and probes unmeasured seat every ProbeEvery requests.
	lPlan := makePlan("latency")
	s.routes.recordSpeed(entrySeatKey(lPlan.Entries[0]), 900, 15, now)
	s.routes.recordSpeed(entrySeatKey(lPlan.Entries[1]), 120, 80, now)
	if got := s.selectEntries(lPlan, false, "", "")[0].Provider.ID; got != "p2" {
		t.Fatalf("latency strategy picked %s want p2", got)
	}
	// Add a 3rd unmeasured member and verify ProbeEvery probes it.
	lPlan.Entries = append(lPlan.Entries, Entry{Provider: model.AIProvider{ID: "p3", Name: "P3", Protocol: "openai", BaseURL: "https://c.invalid/v1"}, Model: "m3", Weight: 1})
	probedP3 := false
	for i := 0; i < routeProbeEvery; i++ {
		if s.selectEntries(lPlan, false, "", "")[0].Provider.ID == "p3" {
			probedP3 = true
		}
	}
	if !probedP3 {
		t.Fatal("latency strategy failed to probe unmeasured member")
	}

	// 4. Sticky strategy keeps session pinned until cooldown.
	stPlan := makePlan("sticky")
	s.routes.stickyBind("hdr:session-42", entrySeatKey(stPlan.Entries[1]), now)
	if got := s.selectEntries(stPlan, false, "", "hdr:session-42")[0].Provider.ID; got != "p2" {
		t.Fatalf("sticky session picked %s want p2", got)
	}
	s.markCooldown("p2", 30*time.Second)
	if got := s.selectEntries(stPlan, false, "", "hdr:session-42")[0].Provider.ID; got != "p1" {
		t.Fatalf("sticky should fail over when pinned seat is cooling, got %s", got)
	}
}

func TestAIPlanQuotaParsers(t *testing.T) {
	// Zhipu GLM
	plan, ws, err := readZhipuPlanQuota([]byte(`{"success":true,"data":{"level":"pro","limits":[{"type":"TOKENS_LIMIT","unit":3,"number":5,"percentage":25,"nextResetTime":1760000000000},{"type":"TIME_LIMIT","unit":5,"number":1,"percentage":10}]}}`))
	if err != nil || plan != "pro" || len(ws) != 2 || ws[0].Name != "5 hours" || ws[0].UsedPercent != 25 || !ws[1].Aside {
		t.Fatalf("zhipu parse failed: plan=%q ws=%+v err=%v", plan, ws, err)
	}

	// OpenCode Go
	_, ws, err = readOpenCodeGoQuota([]byte(`{"usage":{"rolling":{"percent":40,"resetsAt":"2026-12-22T00:00:00Z"},"weekly":{"percent":15}}}`))
	if err != nil || len(ws) != 2 || ws[0].UsedPercent != 40 || ws[0].ResetsAt == 0 {
		t.Fatalf("opencode go parse failed: ws=%+v err=%v", ws, err)
	}

	// Xiaomi MiMo
	plan, ws, err = readXiaomiTokenPlanQuota([]byte(`{"plan_code":"pro","period":{"end_at":"2027-01-01 00:00:00"},"quota":{"total_credits":1000,"used_credits":250}}`))
	if err != nil || plan != "pro" || len(ws) != 1 || ws[0].UsedPercent != 25 || ws[0].Limit != 1000 {
		t.Fatalf("xiaomi parse failed: plan=%q ws=%+v err=%v", plan, ws, err)
	}

	// Synthetic
	_, ws, err = readSyntheticPlanQuota([]byte(`{"planWeeklyLimit":{"percentRemaining":80,"nextRegenAt":"2026-12-25T00:00:00Z"}}`))
	if err != nil || len(ws) != 1 || ws[0].UsedPercent != 20 {
		t.Fatalf("synthetic parse failed: ws=%+v err=%v", ws, err)
	}

	// MiniMax
	_, ws, err = readMiniMaxPlanQuota([]byte(`{"base_resp":{"status_code":0},"model_remains":[{"model_name":"MiniMax-M1","current_interval_status":1,"current_interval_remaining_percent":70,"current_interval_total_count":100,"current_interval_usage_count":30,"end_time":1760000000}]}`))
	if err != nil || len(ws) != 1 || ws[0].UsedPercent != 30 || ws[0].Limit != 100 {
		t.Fatalf("minimax parse failed: ws=%+v err=%v", ws, err)
	}

	// Kimi Code
	_, ws, err = readKimiCodeQuota([]byte(`{"limits":[{"window":{"duration":5,"timeUnit":"TIME_UNIT_HOUR"},"detail":{"limit":200,"used":50,"resetTime":"2026-12-22T01:00:00Z"}}]}`))
	if err != nil || len(ws) != 1 || ws[0].UsedPercent != 25 || ws[0].Name != "5 hours" {
		t.Fatalf("kimi parse failed: ws=%+v err=%v", ws, err)
	}

	// Unsupported provider reports Supported=false without making network calls.
	q := FetchProviderQuota(context.Background(), Entry{
		Provider: model.AIProvider{ID: "p-custom", Name: "Custom", BaseURL: "https://example.invalid/v1"},
		Key:      "k",
	})
	if q.Supported {
		t.Fatal("custom provider must not be marked quota-supported")
	}
}

func TestGeminiTranslationAndModelAliasDisable(t *testing.T) {
	var seenPaths []string
	var records []model.AIRequest
	s := &Server{
		lifetime: context.Background(),
		record:   func(r model.AIRequest) { records = append(records, r) },
	}
	s.client.Transport = scriptedTransport(func(r *http.Request) (*http.Response, error) {
		seenPaths = append(seenPaths, r.URL.Path)
		defer r.Body.Close()
		h := make(http.Header)
		h.Set("Content-Type", "application/json")
		if strings.HasPrefix(r.URL.Path, "/v1beta/models/") {
			if r.Header.Get("x-goog-api-key") != "gem-key" {
				t.Fatalf("missing x-goog-api-key header")
			}
			resp := `{"modelVersion":"gemini-2.5-pro","candidates":[{"content":{"role":"model","parts":[{"text":"plan","thought":true},{"text":"answer"}]},"finishReason":"STOP"}],"usageMetadata":{"promptTokenCount":20,"candidatesTokenCount":10,"cachedContentTokenCount":8}}`
			return &http.Response{StatusCode: 200, Header: h, Body: io.NopCloser(strings.NewReader(resp))}, nil
		}
		if r.URL.Path == "/v1/chat/completions" {
			resp := `{"id":"c1","model":"gpt-5","choices":[{"index":0,"message":{"role":"assistant","content":"hi from openai"},"finish_reason":"stop"}],"usage":{"prompt_tokens":12,"completion_tokens":6,"prompt_tokens_details":{"cached_tokens":4}}}`
			return &http.Response{StatusCode: 200, Header: h, Body: io.NopCloser(strings.NewReader(resp))}, nil
		}
		t.Fatalf("unexpected upstream path %s", r.URL.Path)
		return nil, nil
	})

	// 1. OpenAI Chat client -> Gemini upstream with model alias & disabled model check.
	geminiPlan := &Plan{Entries: []Entry{{
		Provider: model.AIProvider{
			ID:             "pg",
			Name:           "Gemini",
			Protocol:       "gemini",
			BaseURL:        "https://generativelanguage.googleapis.com/v1beta",
			InputPrice:     2,
			OutputPrice:    4,
			CacheReadPrice: 0.5,
			ModelCatalog: []model.AIModelSpec{
				{ID: "gemini-2.5-pro", Alias: "fast-pro", InputPrice: 1, OutputPrice: 3, CacheReadPrice: 0.25},
				{ID: "gemini-disabled", Disabled: true},
			},
		},
		Key: "gem-key",
	}}}

	// Disabled model is rejected immediately with 403 without hitting upstream.
	wDis := httptest.NewRecorder()
	s.forward(wDis, httptest.NewRequest("POST", "/v1/chat/completions", strings.NewReader(`{"model":"gemini-disabled","messages":[{"role":"user","content":"hi"}]}`)), geminiPlan, false)
	if wDis.Code != 403 || len(seenPaths) != 0 {
		t.Fatalf("disabled model got %d paths=%v", wDis.Code, seenPaths)
	}

	// Alias "fast-pro" resolves to "gemini-2.5-pro", translates to Gemini and prices cache tokens.
	wOk := httptest.NewRecorder()
	req := httptest.NewRequest("POST", "/v1/chat/completions", strings.NewReader(`{"model":"fast-pro","messages":[{"role":"user","content":"hi"}]}`))
	req.Header.Set("User-Agent", "codex-cli/1.0")
	s.forward(wOk, req, geminiPlan, false)
	if wOk.Code != 200 || !strings.Contains(wOk.Body.String(), `"answer"`) || !strings.Contains(wOk.Body.String(), `"reasoning_content":"plan"`) {
		t.Fatalf("chat->gemini got %d: %s", wOk.Code, wOk.Body.String())
	}
	lastRec := records[len(records)-1]
	if lastRec.RequestedModel != "fast-pro" || lastRec.Model != "gemini-2.5-pro" || lastRec.Client != "codex" || lastRec.CacheRead != 8 {
		t.Fatalf("unexpected record metadata: %+v", lastRec)
	}

	if !lastRec.Priced || lastRec.Cost != 44.0/1e6 || lastRec.Input != 12 || lastRec.Billing == nil || lastRec.Billing.ReportedInput != 20 {
		t.Fatal("translated Gemini usage double counted cache")
	}

	// 2. Gemini CLI client (/v1beta/models/gpt-5:generateContent) -> OpenAI upstream.
	openaiPlan := &Plan{Entries: []Entry{{
		Provider: model.AIProvider{ID: "po", Name: "OpenAI", Protocol: "openai", BaseURL: "https://api.openai.com/v1"},
		Key:      "ok",
	}}}
	wGem := httptest.NewRecorder()
	s.forward(wGem, httptest.NewRequest("POST", "/v1beta/models/gpt-5:generateContent", strings.NewReader(`{"contents":[{"role":"user","parts":[{"text":"hello"}]}]}`)), openaiPlan, false)
	if wGem.Code != 200 || !strings.Contains(wGem.Body.String(), `"hi from openai"`) {
		t.Fatalf("gemini->openai got %d: %s", wGem.Code, wGem.Body.String())
	}
	lastRec = records[len(records)-1]
	if lastRec.CacheRead != 4 || lastRec.Input != 8 || lastRec.Priced {
		t.Fatal("translated OpenAI cache usage or price mismatch")
	}
}

func TestResponsesWebSocketAndConcurrency(t *testing.T) {
	var mu sync.Mutex
	var receivedInputs []string
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		body, _ := io.ReadAll(r.Body)
		mu.Lock()
		receivedInputs = append(receivedInputs, string(body))
		turnNum := len(receivedInputs)
		mu.Unlock()
		w.Header().Set("Content-Type", "text/event-stream")
		fmt.Fprintf(w, "event: response.output_text.delta\ndata: {\"type\":\"response.output_text.delta\",\"delta\":\"reply-%d\"}\n\n", turnNum)
		fmt.Fprintf(w, "event: response.completed\ndata: {\"type\":\"response.completed\",\"response\":{\"id\":\"resp_%d\",\"status\":\"completed\",\"output\":[{\"type\":\"message\",\"role\":\"assistant\",\"content\":[{\"type\":\"output_text\",\"text\":\"reply-%d\"}]}],\"usage\":{\"input_tokens\":4,\"output_tokens\":2}}}\n\n", turnNum, turnNum)
	}))
	defer upstream.Close()

	plan := Plan{
		ID: "p-ws",
		Entries: []Entry{{
			Provider: model.AIProvider{ID: "p-ws", Name: "WS", Protocol: "openai", BaseURL: upstream.URL + "/v1"},
			Key:      "k",
		}},
	}
	gw, key, code := ListenPlan(plan, 0, nil)
	// ListenPlan requires a concrete port 1..65535; pick an ephemeral port via httptest server wrapper instead.
	if code == "" {
		gw.Close()
	}
	// Construct a Server on httptest.Server to test ServeHTTP WebSocket & concurrent HTTP turns cleanly.
	srv := &Server{key: "ws-secret-key", instance: "ws-inst", client: *upstream.Client()}
	srv.lifetime, srv.cancel = context.WithCancel(context.Background())
	defer srv.cancel()
	srv.plan.Store(&plan)
	ts := httptest.NewServer(srv)
	defer ts.Close()

	wsURL := "ws" + strings.TrimPrefix(ts.URL, "http") + "/v1/responses"
	hdr := http.Header{"Authorization": []string{"Bearer ws-secret-key"}}
	conn, _, err := websocket.DefaultDialer.Dial(wsURL, hdr)
	if err != nil {
		t.Fatalf("ws dial failed: %v", err)
	}
	defer conn.Close()

	// Turn 1
	if err := conn.WriteMessage(websocket.TextMessage, []byte(`{"type":"response.create","model":"gpt-5","input":"first"}`)); err != nil {
		t.Fatal(err)
	}
	var gotCompleted bool
	for !gotCompleted {
		_, msg, err := conn.ReadMessage()
		if err != nil {
			t.Fatal(err)
		}
		if strings.Contains(string(msg), `"response.completed"`) {
			gotCompleted = true
		}
	}

	// Turn 2 referencing previous_response_id=resp_1 must expand full conversation.
	if err := conn.WriteMessage(websocket.TextMessage, []byte(`{"type":"response.create","model":"gpt-5","previous_response_id":"resp_1","input":"second"}`)); err != nil {
		t.Fatal(err)
	}
	gotCompleted = false
	for !gotCompleted {
		_, msg, err := conn.ReadMessage()
		if err != nil {
			t.Fatal(err)
		}
		if strings.Contains(string(msg), `"response.completed"`) {
			gotCompleted = true
		}
	}
	mu.Lock()
	if len(receivedInputs) != 2 || !strings.Contains(receivedInputs[1], "first") || !strings.Contains(receivedInputs[1], "reply-1") || !strings.Contains(receivedInputs[1], "second") {
		mu.Unlock()
		t.Fatalf("turn 2 did not expand previous_response_id: %v", receivedInputs)
	}
	mu.Unlock()

	// Unknown previous_response_id returns structured previous_response_not_found error.
	if err := conn.WriteMessage(websocket.TextMessage, []byte(`{"type":"response.create","model":"gpt-5","previous_response_id":"resp_missing","input":"third"}`)); err != nil {
		t.Fatal(err)
	}
	_, errFrame, err := conn.ReadMessage()
	if err != nil || !strings.Contains(string(errFrame), `"previous_response_not_found"`) {
		t.Fatalf("expected previous_response_not_found got %q err=%v", errFrame, err)
	}

	// Concurrent HTTP bursts against the same Server must stay race-free.
	var wg sync.WaitGroup
	for i := 0; i < 12; i++ {
		wg.Add(1)
		go func(n int) {
			defer wg.Done()
			req, _ := http.NewRequest("POST", ts.URL+"/v1/responses", strings.NewReader(fmt.Sprintf(`{"model":"gpt-5","input":"burst-%d"}`, n)))
			req.Header.Set("Authorization", "Bearer ws-secret-key")
			res, err := ts.Client().Do(req)
			if err != nil {
				t.Errorf("burst %d failed: %v", n, err)
				return
			}
			_, _ = io.ReadAll(res.Body)
			res.Body.Close()
			if res.StatusCode != 200 {
				t.Errorf("burst %d status %d", n, res.StatusCode)
			}
		}(i)
	}
	wg.Wait()
	_ = key
}

func TestAntigravityEndpointUsesClientBinding(t *testing.T) {
	var logged model.AIRequest
	s := &Server{port: 3426, lifetime: context.Background(), record: func(r model.AIRequest) { logged = r }}
	s.client.Transport = scriptedTransport(func(r *http.Request) (*http.Response, error) {
		if r.URL.Host != "selected.invalid" || r.URL.Path != "/v1beta/models/selected:generateContent" {
			t.Fatalf("unexpected route %s", r.URL.Path)
		}
		return &http.Response{StatusCode: 200, Header: http.Header{"Content-Type": []string{"application/json"}}, Body: io.NopCloser(strings.NewReader(`{"candidates":[{"content":{"parts":[{"text":"ok"}]}}]}`))}, nil
	})
	plan := func(name string) *Plan {
		return &Plan{Name: name, Entries: []Entry{{Provider: model.AIProvider{ID: name, Protocol: "gemini", BaseURL: "https://" + name + ".invalid/v1beta"}, Key: "synthetic", Model: name}}}
	}
	s.plan.Store(plan("default"))
	s.SetClientPlans(map[string]*Plan{"agy": plan("selected")})
	s.SetGatewayKeys([]model.AIGatewayKey{{ID: "local", Name: "local", Enabled: true, KeyHash: HashGatewayKey("synthetic")}})
	r := httptest.NewRequest("POST", "/agy/v1beta/models/initial:generateContent", strings.NewReader(`{"contents":[{"role":"user","parts":[{"text":"hello"}]}]}`))
	r.Header.Set("User-Agent", "google-genai-sdk/fixture")
	r.Header.Set("x-goog-api-key", "synthetic")
	w := httptest.NewRecorder()
	s.ServeHTTP(w, r)
	if w.Code != 200 || logged.Client != "agy" {
		t.Fatalf("status=%d client=%s", w.Code, logged.Client)
	}
}
