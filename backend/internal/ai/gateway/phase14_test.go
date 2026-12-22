//go:build with_ai

package gateway

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/ackwrap/ackrun/internal/model"
)

func freePort(t *testing.T) int {
	t.Helper()
	ln, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	port := ln.Addr().(*net.TCPAddr).Port
	_ = ln.Close()
	return port
}

func TestPhase14PrivacyMaskAndRestore(t *testing.T) {
	secretKey := "sk-live-secret-token-1234567890abcdef"
	secretEmail := "alice.ops@example.com"
	secretPEM := "-----BEGIN PRIVATE KEY-----\nLINE1\nLINE2\n-----END PRIVATE KEY-----"

	// 1. PreviewPrivacy round-trip check.
	cfg := model.AIPrivacyConfig{
		Enabled:            true,
		Action:             "mask_restore",
		BuiltinAPIKeys:     true,
		BuiltinPrivateKeys: true,
		BuiltinEmailPhone:  true,
	}
	sample := "contact " + secretEmail + " with " + secretKey
	prev := PreviewPrivacy(cfg, sample)
	if prev["blocked"] == true {
		t.Fatalf("expected non-blocked preview: %v", prev)
	}
	maskedVal, _ := prev["value"].(string)
	if strings.Contains(maskedVal, secretKey) || strings.Contains(maskedVal, secretEmail) {
		t.Fatalf("preview did not mask secrets: %q", maskedVal)
	}
	if prev["restored"] != sample {
		t.Fatalf("preview restored=%q want %q", prev["restored"], sample)
	}

	// 2. Non-streaming JSON + multiline PEM restoration through live gateway.
	var sawUpstreamBody string
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		b, _ := io.ReadAll(r.Body)
		sawUpstreamBody = string(b)
		if strings.Contains(sawUpstreamBody, secretKey) || strings.Contains(sawUpstreamBody, secretEmail) || strings.Contains(sawUpstreamBody, "LINE1") {
			t.Errorf("upstream received unmasked secret: %s", sawUpstreamBody)
		}
		// Extract the masked user content and echo it back in JSON or split SSE.
		var req map[string]any
		_ = json.Unmarshal(b, &req)
		msgs := req["messages"].([]any)
		echoText := msgs[0].(map[string]any)["content"].(string)
		if req["stream"] == true {
			w.Header().Set("Content-Type", "text/event-stream")
			fl, _ := w.(http.Flusher)
			// Split the echoed masked text into tiny 5-byte chunks so every
			// placeholder crosses multiple chunk boundaries.
			chunkJSON, _ := json.Marshal(map[string]any{
				"id": "chatcmpl-stream", "object": "chat.completion.chunk", "model": "m1",
				"choices": []map[string]any{{"index": 0, "delta": map[string]any{"content": echoText}}},
			})
			full := fmt.Sprintf("data: %s\n\ndata: [DONE]\n\n", chunkJSON)
			for i := 0; i < len(full); i += 5 {
				end := min(i+5, len(full))
				_, _ = io.WriteString(w, full[i:end])
				if fl != nil {
					fl.Flush()
				}
			}
			return
		}
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(map[string]any{
			"id": "chatcmpl-1", "object": "chat.completion", "model": "m1",
			"choices": []map[string]any{{"index": 0, "message": map[string]any{"role": "assistant", "content": echoText}, "finish_reason": "stop"}},
		})
	}))
	defer upstream.Close()

	srv, key, code := ListenPlan(Plan{
		ID: "p1",
		Entries: []Entry{{
			Provider: model.AIProvider{ID: "p1", Name: "Mock", Protocol: "openai", BaseURL: upstream.URL, Enabled: true},
			Key:      "up-key",
			Model:    "m1",
		}},
	}, freePort(t), nil)
	if code != "" {
		t.Fatalf("ListenPlan failed: %s", code)
	}
	defer srv.Close()
	srv.SetPrivacyConfig(cfg)

	send := func(stream bool, content string) string {
		body, _ := json.Marshal(map[string]any{
			"model":    "m1",
			"stream":   stream,
			"messages": []map[string]any{{"role": "user", "content": content}},
		})
		req, _ := http.NewRequest(http.MethodPost, fmt.Sprintf("http://127.0.0.1:%d/v1/chat/completions", srv.port), bytes.NewReader(body))
		req.Header.Set("Authorization", "Bearer "+key)
		req.Header.Set("Content-Type", "application/json")
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		defer resp.Body.Close()
		if resp.StatusCode != 200 {
			t.Fatalf("status=%d", resp.StatusCode)
		}
		out, _ := io.ReadAll(resp.Body)
		return string(out)
	}

	// Non-streaming JSON with multiline PEM key must restore into valid JSON.
	plainPrompt := "Use " + secretKey + " and " + secretEmail + " and:\n" + secretPEM
	jsonResp := send(false, plainPrompt)
	var parsed map[string]any
	if err := json.Unmarshal([]byte(jsonResp), &parsed); err != nil {
		t.Fatalf("restored JSON invalid: %v\nbody=%s", err, jsonResp)
	}
	gotContent := parsed["choices"].([]any)[0].(map[string]any)["message"].(map[string]any)["content"].(string)
	if gotContent != plainPrompt {
		t.Fatalf("restored JSON content mismatch:\ngot:  %q\nwant: %q", gotContent, plainPrompt)
	}

	// Streaming SSE split across 5-byte boundaries must also restore completely.
	sseResp := send(true, "token="+secretKey+" mail="+secretEmail)
	if !strings.Contains(sseResp, secretKey) || !strings.Contains(sseResp, secretEmail) {
		t.Fatalf("streaming SSE did not restore placeholders: %s", sseResp)
	}

	st := srv.Status()
	if st.Telemetry == nil || st.Telemetry.Privacy == nil || st.Telemetry.Privacy.Restored < 2 {
		t.Fatalf("expected privacy restored count >= 2, got %+v", st.Telemetry)
	}
}

func TestPhase14CompactionEndpointAndConditionRouting(t *testing.T) {
	var hitDefault, hitCompact int
	var compactPath string
	defaultUp := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		hitDefault++
		w.Header().Set("Content-Type", "application/json")
		_, _ = io.WriteString(w, `{"id":"resp-def","object":"response","status":"completed","model":"main","output":[]}`)
	}))
	defer defaultUp.Close()

	compactUp := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		hitCompact++
		compactPath = r.URL.Path
		w.Header().Set("Content-Type", "application/json")
		_, _ = io.WriteString(w, `{"id":"resp-cmp","object":"response.compaction","model":"cheap","output":[]}`)
	}))
	defer compactUp.Close()

	srv, key, code := ListenPlan(Plan{
		ID: "p-main",
		Entries: []Entry{{
			Provider: model.AIProvider{ID: "p-main", Name: "Main", Protocol: "openai", BaseURL: defaultUp.URL, Enabled: true},
			Key:      "k1",
			Model:    "main",
		}},
	}, freePort(t), nil)
	if code != "" {
		t.Fatalf("ListenPlan failed: %s", code)
	}
	defer srv.Close()

	compactPlan := Plan{
		ID: "p-cheap",
		Entries: []Entry{{
			Provider: model.AIProvider{ID: "p-cheap", Name: "Cheap", Protocol: "openai", BaseURL: compactUp.URL, Enabled: true},
			Key:      "k2",
			Model:    "cheap",
		}},
	}
	srv.SetConditionPlans([]struct {
		Rule model.AIConditionRule
		Plan *Plan
	}{{
		Rule: model.AIConditionRule{ID: "c1", Name: "Compaction Route", Enabled: true, IsCompact: true, TargetSource: "p-cheap"},
		Plan: &compactPlan,
	}})

	post := func(path, body string) int {
		req, _ := http.NewRequest(http.MethodPost, fmt.Sprintf("http://127.0.0.1:%d%s", srv.port, path), strings.NewReader(body))
		req.Header.Set("Authorization", "Bearer "+key)
		req.Header.Set("Content-Type", "application/json")
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		defer resp.Body.Close()
		return resp.StatusCode
	}

	// Normal request should go to defaultUp.
	if st := post("/v1/responses", `{"model":"main","input":"hello"}`); st != 200 {
		t.Fatalf("normal status=%d", st)
	}
	if hitDefault != 1 || hitCompact != 0 {
		t.Fatalf("normal hitDefault=%d hitCompact=%d", hitDefault, hitCompact)
	}

	// /v1/responses/compact should trigger IsCompact condition and passthrough to /responses/compact.
	if st := post("/v1/responses/compact", `{"model":"main","input":[]}`); st != 200 {
		t.Fatalf("compact endpoint status=%d", st)
	}
	if hitCompact != 1 || compactPath != "/responses/compact" {
		t.Fatalf("hitCompact=%d compactPath=%q", hitCompact, compactPath)
	}

	// /v1/responses/compact against Anthropic upstream should return 422.
	anthSrv, anthKey, code := ListenPlan(Plan{
		ID: "p-anth",
		Entries: []Entry{{
			Provider: model.AIProvider{ID: "p-anth", Name: "Anth", Protocol: "anthropic", BaseURL: defaultUp.URL, Enabled: true},
			Key:      "k3",
			Model:    "claude-sonnet",
		}},
	}, freePort(t), nil)
	if code != "" {
		t.Fatalf("ListenPlan anth failed: %s", code)
	}
	defer anthSrv.Close()
	req, _ := http.NewRequest(http.MethodPost, fmt.Sprintf("http://127.0.0.1:%d/v1/responses/compact", anthSrv.port), strings.NewReader(`{"model":"claude-sonnet","input":[]}`))
	req.Header.Set("Authorization", "Bearer "+anthKey)
	req.Header.Set("Content-Type", "application/json")
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	if resp.StatusCode != http.StatusUnprocessableEntity {
		t.Fatalf("expected 422 for non-responses compact upstream, got %d", resp.StatusCode)
	}
}

func TestPhase14ModelAPIFormatOverride(t *testing.T) {
	var paths []string
	up := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		paths = append(paths, r.URL.Path)
		w.Header().Set("Content-Type", "application/json")
		switch r.URL.Path {
		case "/chat/completions":
			_, _ = io.WriteString(w, `{"id":"chat-1","object":"chat.completion","model":"m-chat","choices":[{"index":0,"message":{"role":"assistant","content":"from-chat"},"finish_reason":"stop"}],"usage":{"prompt_tokens":10,"completion_tokens":5}}`)
		case "/responses":
			_, _ = io.WriteString(w, `{"id":"resp-1","object":"response","status":"completed","model":"m-resp","output":[{"id":"msg_1","type":"message","role":"assistant","content":[{"type":"output_text","text":"from-responses"}]}],"usage":{"input_tokens":12,"output_tokens":6,"total_tokens":18}}`)
		default:
			http.NotFound(w, r)
		}
	}))
	defer up.Close()

	prov := model.AIProvider{
		ID:       "p-mix",
		Name:     "Mixed",
		Protocol: "openai",
		BaseURL:  up.URL,
		Enabled:  true,
		Models:   []string{"m-chat", "m-resp"},
		ModelCatalog: []model.AIModelSpec{
			{ID: "m-chat", APIFormat: "chat"},
			{ID: "m-resp", APIFormat: "responses"},
		},
	}
	srv, key, code := ListenPlan(Plan{
		ID:      "p-mix",
		Entries: []Entry{{Provider: prov, Key: "k1"}},
	}, freePort(t), nil)
	if code != "" {
		t.Fatalf("ListenPlan failed: %s", code)
	}
	defer srv.Close()

	// 1. Client sends /v1/responses for m-chat (api_format="chat") -> goes directly to /chat/completions without 404 probe.
	req1, _ := http.NewRequest(http.MethodPost, fmt.Sprintf("http://127.0.0.1:%d/v1/responses", srv.port), strings.NewReader(`{"model":"m-chat","input":"hi"}`))
	req1.Header.Set("Authorization", "Bearer "+key)
	req1.Header.Set("Content-Type", "application/json")
	r1, err := http.DefaultClient.Do(req1)
	if err != nil {
		t.Fatal(err)
	}
	b1, _ := io.ReadAll(r1.Body)
	r1.Body.Close()
	if r1.StatusCode != 200 || !strings.Contains(string(b1), "from-chat") {
		t.Fatalf("m-chat status=%d body=%s", r1.StatusCode, b1)
	}

	// 2. Client sends /v1/chat/completions for m-resp (api_format="responses") -> translates to /responses and back.
	req2, _ := http.NewRequest(http.MethodPost, fmt.Sprintf("http://127.0.0.1:%d/v1/chat/completions", srv.port), strings.NewReader(`{"model":"m-resp","messages":[{"role":"user","content":"hi"}]}`))
	req2.Header.Set("Authorization", "Bearer "+key)
	req2.Header.Set("Content-Type", "application/json")
	r2, err := http.DefaultClient.Do(req2)
	if err != nil {
		t.Fatal(err)
	}
	b2, _ := io.ReadAll(r2.Body)
	r2.Body.Close()
	if r2.StatusCode != 200 || !strings.Contains(string(b2), "from-responses") {
		t.Fatalf("m-resp status=%d body=%s", r2.StatusCode, b2)
	}

	if len(paths) != 2 || paths[0] != "/chat/completions" || paths[1] != "/responses" {
		t.Fatalf("unexpected upstream paths: %v", paths)
	}
}

func TestPhase14ResponsesIncompatibleTranslationAndFailover(t *testing.T) {
	// 1. Direct translator checks.
	if _, _, _, err := translateResponsesToChatRequest([]byte(`{"model":"m","previous_response_id":"resp_prev","input":"next"}`), ""); err == nil {
		t.Fatal("expected error for previous_response_id")
	}
	if _, _, _, err := translateResponsesToChatRequest([]byte(`{"model":"m","input":"search","tools":[{"type":"web_search_preview"}]}`), ""); err == nil {
		t.Fatal("expected error for built-in web_search_preview tool")
	}
	// Readable reasoning summary is preserved instead of dropped.
	out, _, _, err := translateResponsesToChatRequest([]byte(`{"model":"m","input":[{"type":"reasoning","summary":[{"type":"summary_text","text":"checked plan"}]},{"type":"message","role":"user","content":"go"}]}`), "")
	if err != nil || !strings.Contains(string(out), "checked plan") {
		t.Fatalf("reasoning summary lost: err=%v out=%s", err, out)
	}

	// 2. Route group [Anthropic, OpenAI] fails over incompatible built-in tool request to native OpenAI upstream.
	var hitAnth, hitOpenAI int
	anthUp := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		hitAnth++
		w.WriteHeader(200)
	}))
	defer anthUp.Close()
	openaiUp := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		hitOpenAI++
		w.Header().Set("Content-Type", "application/json")
		_, _ = io.WriteString(w, `{"id":"resp-ok","object":"response","status":"completed","model":"gpt-5","output":[]}`)
	}))
	defer openaiUp.Close()

	srv, key, code := ListenPlan(Plan{
		ID:       "r-compat",
		Name:     "Compat Group",
		Strategy: "priority",
		Entries: []Entry{
			{Provider: model.AIProvider{ID: "p-a", Name: "Anth", Protocol: "anthropic", BaseURL: anthUp.URL, Enabled: true}, Key: "ka", Model: "claude-sonnet"},
			{Provider: model.AIProvider{ID: "p-o", Name: "OpenAI", Protocol: "openai", BaseURL: openaiUp.URL, Enabled: true}, Key: "ko", Model: "gpt-5"},
		},
	}, freePort(t), nil)
	if code != "" {
		t.Fatalf("ListenPlan failed: %s", code)
	}
	defer srv.Close()

	req, _ := http.NewRequest(http.MethodPost, fmt.Sprintf("http://127.0.0.1:%d/v1/responses", srv.port), strings.NewReader(`{"model":"gpt-5","input":"news","tools":[{"type":"web_search_preview"}]}`))
	req.Header.Set("Authorization", "Bearer "+key)
	req.Header.Set("Content-Type", "application/json")
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	if resp.StatusCode != 200 || hitAnth != 0 || hitOpenAI != 1 {
		t.Fatalf("status=%d hitAnth=%d hitOpenAI=%d", resp.StatusCode, hitAnth, hitOpenAI)
	}
}
