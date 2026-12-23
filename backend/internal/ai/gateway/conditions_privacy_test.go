//go:build with_ai

package gateway

import (
	"bytes"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/ackwrap/ackrun/internal/model"
)

func TestConditionalRoutingAndPrivacyProtection(t *testing.T) {
	var visionBody string
	visionHits := 0
	defaultHits := 0

	defaultUp := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		defaultHits++
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"id":"c-def","object":"chat.completion","choices":[{"index":0,"message":{"role":"assistant","content":"def"},"finish_reason":"stop"}]}`))
	}))
	defer defaultUp.Close()

	visionUp := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		visionHits++
		b, _ := io.ReadAll(r.Body)
		visionBody = string(b)
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"id":"c-vis","object":"chat.completion","choices":[{"index":0,"message":{"role":"assistant","content":"vis"},"finish_reason":"stop"}]}`))
	}))
	defer visionUp.Close()

	defaultPlan := Plan{
		ID: "p-def",
		Entries: []Entry{{
			Provider: model.AIProvider{ID: "p-def", Name: "Default", Protocol: "openai", BaseURL: defaultUp.URL, Enabled: true},
			Key:      "k-def",
			Model:    "gpt-5-mini",
		}},
	}
	visionPlan := Plan{
		ID: "p-vis",
		Entries: []Entry{{
			Provider: model.AIProvider{ID: "p-vis", Name: "VisionPro", Protocol: "openai", BaseURL: visionUp.URL, Enabled: true},
			Key:      "k-vis",
			Model:    "gpt-5",
		}},
	}

	srv, key, code := ListenPlan(defaultPlan, pickFreePort(t), nil)
	if code != "" {
		t.Fatalf("ListenPlan failed: %s", code)
	}
	defer srv.Close()

	srv.SetConditionPlans([]struct {
		Rule model.AIConditionRule
		Plan *Plan
	}{{
		Rule: model.AIConditionRule{
			ID:           "cond-1",
			Name:         "Images to VisionPro",
			Enabled:      true,
			HasImage:     true,
			TargetSource: "p-vis",
			TargetModel:  "gpt-5",
		},
		Plan: &visionPlan,
	}})

	srv.SetPrivacyConfig(model.AIPrivacyConfig{
		Enabled:        true,
		Action:         "redact",
		BuiltinAPIKeys: true,
	})

	// 1. Image payload routes to VisionPro AND redacts leaked sk-... key before forwarding.
	imgPayload, _ := json.Marshal(map[string]any{
		"model": "gpt-5-mini",
		"messages": []map[string]any{{
			"role": "user",
			"content": []map[string]any{
				{"type": "text", "text": "my key is sk-secret1234567890abcdef"},
				{"type": "image_url", "image_url": map[string]string{"url": "data:image/png;base64,AAAA"}},
			},
		}},
	})
	req := httptest.NewRequest(http.MethodPost, "/v1/chat/completions", bytes.NewReader(imgPayload))
	req.Header.Set("Authorization", "Bearer "+key)
	req.Header.Set("Content-Type", "application/json")
	rec := httptest.NewRecorder()
	srv.ServeHTTP(rec, req)
	if rec.Code != 200 {
		t.Fatalf("expected 200, got %d (%s)", rec.Code, rec.Body.String())
	}
	if visionHits != 1 || defaultHits != 0 {
		t.Fatalf("expected conditional route to visionUp (vision=%d, default=%d)", visionHits, defaultHits)
	}
	if strings.Contains(visionBody, "sk-secret1234567890abcdef") {
		t.Fatalf("expected secret key to be redacted before forwarding, got: %s", visionBody)
	}
	if !strings.Contains(visionBody, "[REDACTED:api_key]") {
		t.Fatalf("expected redaction marker, got: %s", visionBody)
	}

	// 2. Switch privacy action to block and verify request is blocked with 400.
	srv.SetPrivacyConfig(model.AIPrivacyConfig{
		Enabled:        true,
		Action:         "block",
		BuiltinAPIKeys: true,
	})
	plainPayload, _ := json.Marshal(map[string]any{
		"model":    "gpt-5-mini",
		"messages": []map[string]any{{"role": "user", "content": "leaked sk-another1234567890abcd"}},
	})
	req2 := httptest.NewRequest(http.MethodPost, "/v1/chat/completions", bytes.NewReader(plainPayload))
	req2.Header.Set("Authorization", "Bearer "+key)
	req2.Header.Set("Content-Type", "application/json")
	rec2 := httptest.NewRecorder()
	srv.ServeHTTP(rec2, req2)
	if rec2.Code != 400 {
		t.Fatalf("expected 400 blocked by privacy rule, got %d", rec2.Code)
	}

	snap := srv.TelemetrySnapshot()
	if snap == nil || snap.Privacy == nil {
		t.Fatal("expected privacy stats in telemetry")
	}
	if snap.Privacy.Redacted != 1 || snap.Privacy.Blocked != 1 {
		t.Fatalf("unexpected privacy stats: %+v", snap.Privacy)
	}
}
