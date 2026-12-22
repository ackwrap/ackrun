package aictl

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/ackwrap/ackrun/internal/model"
)

func TestPhase18CLIAndTUI(t *testing.T) {
	var switchedTo string
	var appliedProfile string
	var sawToken string

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		sawToken = r.Header.Get("Authorization")
		w.Header().Set("Content-Type", "application/json")
		switch {
		case r.Method == http.MethodGet && r.URL.Path == "/api/v1/ai/status":
			_ = json.NewEncoder(w).Encode(model.AIStatus{
				Available:      true,
				Running:        true,
				Port:           3426,
				Protocol:       "openai",
				Source:         "p1",
				Model:          "gpt-5",
				Instance:       "inst-1",
				SwitchRevision: "rev-1",
				Requests:       12,
				Budget:         &model.AIBudget{Day: 0.42, Month: 3.14},
				Workspace: &model.AIWorkspace{
					Providers: []model.AIProvider{
						{ID: "p1", Name: "OpenAI", Protocol: "openai", Enabled: true, Models: []string{"gpt-5"}},
					},
					Routes: []model.AIRoute{
						{ID: "r1", Name: "Coding Group", Strategy: "latency"},
					},
					Settings: model.AISettings{
						Profiles: []model.AIConfigProfile{
							{ID: "prof-1", Name: "Save Cost", DefaultSource: "r1", UpdatedAt: 999},
						},
					},
				},
			})
		case r.Method == http.MethodGet && r.URL.Path == "/api/v1/ai/quotas":
			_ = json.NewEncoder(w).Encode(model.AIQuotas{
				Providers: []model.AIProviderQuota{{
					ProviderID:   "p1",
					ProviderName: "OpenAI",
					AccountName:  "Primary",
					Supported:    true,
					Windows:      []model.AIQuotaWindow{{Name: "5h", UsedPercent: 20}},
				}},
			})
		case r.Method == http.MethodPost && r.URL.Path == "/api/v1/ai/gateway/switch":
			var req model.AIStart
			_ = json.NewDecoder(r.Body).Decode(&req)
			if req.Instance != "inst-1" || req.Revision != "rev-1" {
				http.Error(w, "stale", 409)
				return
			}
			switchedTo = req.Source + "/" + req.Model
			_ = json.NewEncoder(w).Encode(model.AIStatus{Running: true, Source: req.Source, Model: req.Model})
		case r.Method == http.MethodPost && r.URL.Path == "/api/v1/ai/workspace":
			var req model.AIEdit
			_ = json.NewDecoder(r.Body).Decode(&req)
			if req.Action == "profile_apply" && req.UpdatedAt == 999 {
				appliedProfile = req.ID
				_ = json.NewEncoder(w).Encode(model.AIStatus{Running: true, Source: "r1"})
				return
			}
			http.Error(w, "bad edit", 400)
		default:
			http.NotFound(w, r)
		}
	}))
	defer srv.Close()

	run := func(stdin string, args ...string) (int, string, string) {
		var out, errBuf bytes.Buffer
		full := append([]string{"-addr", srv.URL, "-token", "tok-local"}, args...)
		code := Run(context.Background(), full, strings.NewReader(stdin), &out, &errBuf)
		return code, out.String(), errBuf.String()
	}

	// 1. status
	code, out, errOut := run("", "status")
	if code != 0 || !strings.Contains(out, "OpenAI / gpt-5") || !strings.Contains(out, "today=$0.4200") {
		t.Fatalf("status failed: code=%d out=%q err=%q", code, out, errOut)
	}
	if sawToken != "Bearer tok-local" {
		t.Fatalf("token header not sent: %q", sawToken)
	}

	// 2. quotas
	code, out, _ = run("", "quotas")
	if code != 0 || !strings.Contains(out, "5h=80% left") {
		t.Fatalf("quotas failed: code=%d out=%q", code, out)
	}

	// 3. switch by route name
	code, out, errOut = run("", "switch", "Coding Group")
	if code != 0 || switchedTo != "r1/" {
		t.Fatalf("switch failed: code=%d switchedTo=%q out=%q err=%q", code, switchedTo, out, errOut)
	}

	// 4. use profile by name
	code, out, errOut = run("", "use", "Save Cost")
	if code != 0 || appliedProfile != "prof-1" {
		t.Fatalf("use failed: code=%d applied=%q out=%q err=%q", code, appliedProfile, out, errOut)
	}

	// 5. interactive TUI: query quotas, apply #1 profile, then exit
	appliedProfile = ""
	code, out, errOut = run("q\n1\nx\n", "tui")
	if code != 0 || appliedProfile != "prof-1" || !strings.Contains(out, "5h=80% left") {
		t.Fatalf("tui failed: code=%d applied=%q out=%q err=%q", code, appliedProfile, out, errOut)
	}
}
