//go:build with_ai

package gateway

import (
	"bytes"
	"encoding/json"
	"net"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/ackwrap/ackrun/internal/model"
)

func pickFreePort(t *testing.T) int {
	t.Helper()
	ln, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("listen ephemeral port: %v", err)
	}
	port := ln.Addr().(*net.TCPAddr).Port
	_ = ln.Close()
	return port
}

func TestClientBindingsAndNamedGatewayKeys(t *testing.T) {
	codexHits := 0
	claudeHits := 0
	codexUp := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		codexHits++
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"id":"chatcmpl-1","object":"chat.completion","choices":[{"index":0,"message":{"role":"assistant","content":"from-codex"},"finish_reason":"stop"}],"usage":{"prompt_tokens":10,"completion_tokens":5}}`))
	}))
	defer codexUp.Close()

	claudeUp := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		claudeHits++
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"id":"msg_1","type":"message","role":"assistant","content":[{"type":"text","text":"from-claude"}],"stop_reason":"end_turn","usage":{"input_tokens":10,"output_tokens":5}}`))
	}))
	defer claudeUp.Close()

	defaultPlan := Plan{
		ID: "p-codex",
		Entries: []Entry{{
			Provider: model.AIProvider{ID: "p-codex", Name: "CodexUp", Protocol: "openai", BaseURL: codexUp.URL, Enabled: true},
			Key:      "k-codex",
			Model:    "gpt-5",
		}},
	}
	claudePlan := Plan{
		ID: "p-claude",
		Entries: []Entry{{
			Provider: model.AIProvider{ID: "p-claude", Name: "ClaudeUp", Protocol: "anthropic", BaseURL: claudeUp.URL, Enabled: true},
			Key:      "k-claude",
			Model:    "claude-sonnet-4-5",
		}},
	}

	var recorded []model.AIRequest
	srv, primaryKey, code := ListenPlan(defaultPlan, 0, func(r model.AIRequest) {
		recorded = append(recorded, r)
	})
	if code == "AI_INVALID" {
		// ListenPlan rejects port 0; pick an ephemeral port explicitly.
		srv, primaryKey, code = ListenPlan(defaultPlan, pickFreePort(t), func(r model.AIRequest) {
			recorded = append(recorded, r)
		})
	}
	if code != "" {
		t.Fatalf("ListenPlan failed: %s", code)
	}
	defer srv.Close()

	srv.SetClientPlans(map[string]*Plan{"claude": &claudePlan})

	namedPlain := "ak_gw_test_secret_token_123456"
	srv.SetGatewayKeys([]model.AIGatewayKey{{
		ID:             "key-1",
		Name:           "ClaudeOnlyKey",
		Prefix:         "ak_gw_test…",
		KeyHash:        HashGatewayKey(namedPlain),
		AllowedClients: []string{"claude"},
		AllowedModels:  []string{"claude-sonnet-4-5"},
		DailyReqLimit:  1,
		Enabled:        true,
	}})

	post := func(token, ua, path, modelID string) *http.Response {
		body, _ := json.Marshal(map[string]any{
			"model":    modelID,
			"messages": []map[string]any{{"role": "user", "content": "hi"}},
		})
		req := httptest.NewRequest(http.MethodPost, path, bytes.NewReader(body))
		req.Header.Set("Authorization", "Bearer "+token)
		req.Header.Set("Content-Type", "application/json")
		req.Header.Set("User-Agent", ua)
		rec := httptest.NewRecorder()
		srv.ServeHTTP(rec, req)
		return rec.Result()
	}

	// 1. Codex uses default plan with primary key.
	if resp := post(primaryKey, "codex-cli/0.40", "/v1/chat/completions", "gpt-5"); resp.StatusCode != 200 {
		t.Fatalf("expected 200 for codex primary key, got %d", resp.StatusCode)
	}
	if codexHits != 1 {
		t.Fatalf("expected codex upstream hit=1, got %d", codexHits)
	}

	// 2. Named key rejected for codex (client restriction).
	if resp := post(namedPlain, "codex-cli/0.40", "/v1/chat/completions", "claude-sonnet-4-5"); resp.StatusCode != 403 {
		t.Fatalf("expected 403 for disallowed client, got %d", resp.StatusCode)
	}

	// 3. Named key rejected for disallowed model.
	if resp := post(namedPlain, "claude-code/2.0", "/v1/messages", "other-model"); resp.StatusCode != 403 {
		t.Fatalf("expected 403 for disallowed model, got %d", resp.StatusCode)
	}

	// 4. Named key allowed for claude + routes to claudePlan independently.
	if resp := post(namedPlain, "claude-code/2.0", "/v1/messages", "claude-sonnet-4-5"); resp.StatusCode != 200 {
		t.Fatalf("expected 200 for claude named key, got %d", resp.StatusCode)
	}
	if claudeHits != 1 {
		t.Fatalf("expected claude upstream hit=1, got %d", claudeHits)
	}

	// 5. Second call exceeds DailyReqLimit=1 -> 429.
	if resp := post(namedPlain, "claude-code/2.0", "/v1/messages", "claude-sonnet-4-5"); resp.StatusCode != 429 {
		t.Fatalf("expected 429 for daily req limit, got %d", resp.StatusCode)
	}

	// 6. Recorded log captures named key.
	foundKeyName := false
	for _, r := range recorded {
		if r.KeyName == "ClaudeOnlyKey" && r.Status == 200 {
			foundKeyName = true
		}
	}
	if !foundKeyName {
		t.Fatalf("expected recorded request with KeyName=ClaudeOnlyKey, got %+v", recorded)
	}
}
