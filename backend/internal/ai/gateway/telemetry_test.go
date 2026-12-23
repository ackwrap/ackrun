//go:build with_ai

package gateway

import (
	"bytes"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/ackwrap/ackrun/internal/model"
)

func TestRouteTelemetryPauseAndDecisionTrace(t *testing.T) {
	hitsA := 0
	hitsB := 0
	upA := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		hitsA++
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"id":"c1","object":"chat.completion","choices":[{"index":0,"message":{"role":"assistant","content":"A"},"finish_reason":"stop"}],"usage":{"prompt_tokens":5,"completion_tokens":5}}`))
	}))
	defer upA.Close()

	upB := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		hitsB++
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"id":"c2","object":"chat.completion","choices":[{"index":0,"message":{"role":"assistant","content":"B"},"finish_reason":"stop"}],"usage":{"prompt_tokens":5,"completion_tokens":5}}`))
	}))
	defer upB.Close()

	plan := Plan{
		ID:       "r-coding",
		Name:     "Coding Group",
		Strategy: "priority",
		Entries: []Entry{
			{Provider: model.AIProvider{ID: "pa", Name: "Alpha", Protocol: "openai", BaseURL: upA.URL, Enabled: true}, Key: "ka", Model: "m-a", Weight: 1},
			{Provider: model.AIProvider{ID: "pb", Name: "Beta", Protocol: "openai", BaseURL: upB.URL, Enabled: true}, Key: "kb", Model: "m-b", Weight: 1},
		},
	}

	srv, key, code := ListenPlan(plan, pickFreePort(t), nil)
	if code != "" {
		t.Fatalf("ListenPlan failed: %s", code)
	}
	defer srv.Close()

	// Pause Alpha; requests should route to Beta and trace skip reason.
	srv.SetSeatPaused("pa|m-a", true)

	body, _ := json.Marshal(map[string]any{
		"model":    "gpt-5",
		"messages": []map[string]any{{"role": "user", "content": "hi"}},
	})
	req := httptest.NewRequest(http.MethodPost, "/v1/chat/completions", bytes.NewReader(body))
	req.Header.Set("Authorization", "Bearer "+key)
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("User-Agent", "codex-cli/0.45")
	rec := httptest.NewRecorder()
	srv.ServeHTTP(rec, req)
	if rec.Code != 200 {
		t.Fatalf("expected 200, got %d", rec.Code)
	}
	if hitsA != 0 || hitsB != 1 {
		t.Fatalf("expected paused Alpha skipped (hitsA=%d, hitsB=%d)", hitsA, hitsB)
	}

	snap := srv.TelemetrySnapshot()
	if snap == nil {
		t.Fatal("expected telemetry snapshot")
	}
	if len(snap.Members) != 2 {
		t.Fatalf("expected 2 members, got %d", len(snap.Members))
	}
	if !snap.Members[0].Paused || snap.Members[0].State != "paused" {
		t.Fatalf("expected member 0 paused, got %+v", snap.Members[0])
	}
	if snap.Members[1].Hits != 1 {
		t.Fatalf("expected member 1 hits=1, got %+v", snap.Members[1])
	}
	if len(snap.Decisions) != 1 {
		t.Fatalf("expected 1 decision trace, got %d", len(snap.Decisions))
	}
	joined := strings.Join(snap.Decisions[0].Steps, " | ")
	if !strings.Contains(joined, "skip Alpha/m-a (paused)") || !strings.Contains(joined, "Beta/m-b -> 200") {
		t.Fatalf("unexpected decision steps: %s", joined)
	}
}
