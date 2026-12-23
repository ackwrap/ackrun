//go:build with_ai

package service

import (
	"context"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/ackwrap/ackrun/internal/model"
)

func TestPhase17WarmupSettingsAndRunNow(t *testing.T) {
	gw := newPhase9AIGateway(t)
	defer gw.Close()

	var hits int
	var gotBody string
	up := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		hits++
		b, _ := io.ReadAll(r.Body)
		gotBody = string(b)
		w.Header().Set("Content-Type", "application/json")
		_, _ = io.WriteString(w, `{"id":"chat-wu","object":"chat.completion","model":"gpt-5-mini","choices":[{"index":0,"message":{"role":"assistant","content":"ok"},"finish_reason":"stop"}]}`)
	}))
	defer up.Close()

	if _, code := gw.EditWithResult(model.AIEdit{
		Action: "provider",
		APIKey: "sk-warmup-test",
		Provider: model.AIProvider{
			Name:     "WarmupProv",
			Protocol: "openai",
			BaseURL:  up.URL,
			Enabled:  true,
			Models:   []string{"gpt-5-mini"},
		},
	}); code != "" {
		t.Fatalf("save provider failed: %s", code)
	}
	provID := gw.Status().Workspace.Providers[0].ID

	// Reject invalid schedule time.
	if _, code := gw.EditWithResult(model.AIEdit{
		Action: "warmup_settings",
		Warmup: model.AIWarmupSettings{
			Enabled: true,
			Rules: []model.AIWarmupRule{{
				Name:       "Bad",
				ProviderID: provID,
				Model:      "gpt-5-mini",
				ScheduleHM: "25:99",
				Enabled:    true,
			}},
		},
	}); code != "AI_INVALID" {
		t.Fatalf("expected AI_INVALID for bad schedule_hm, got %q", code)
	}

	// Save valid warmup rule (disabled scheduler by default; explicit run works on demand).
	if _, code := gw.EditWithResult(model.AIEdit{
		Action: "warmup_settings",
		Warmup: model.AIWarmupSettings{
			Enabled: false,
			Rules: []model.AIWarmupRule{{
				Name:            "Morning 5h window",
				ProviderID:      provID,
				Model:           "gpt-5-mini",
				ScheduleHM:      "07:30",
				IntervalMinutes: 300,
				Enabled:         true,
			}},
		},
	}); code != "" {
		t.Fatalf("warmup_settings failed: %s", code)
	}
	rules := gw.Status().Workspace.Settings.Warmup.Rules
	if len(rules) != 1 || rules[0].ID == "" {
		t.Fatalf("expected 1 saved warmup rule, got %+v", rules)
	}
	if hits != 0 {
		t.Fatalf("disabled warmup must not send background requests, hits=%d", hits)
	}

	// Trigger manual run now.
	res, code := gw.RunWarmup(context.Background(), rules[0].ID)
	if code != "" {
		t.Fatalf("RunWarmup failed: %s", code)
	}
	wu := res["warmup"].(map[string]any)
	if wu["ok"] != true || hits != 1 || !strings.Contains(gotBody, `"max_tokens":1`) {
		t.Fatalf("unexpected warmup result: res=%+v hits=%d body=%s", wu, hits, gotBody)
	}
	updated := gw.Status().Workspace.Settings.Warmup.Rules[0]
	if updated.LastStatus != "ok" || updated.LastRunAt == 0 {
		t.Fatalf("expected persisted last_status=ok, got %+v", updated)
	}
}
