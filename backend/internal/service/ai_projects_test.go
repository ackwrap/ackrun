//go:build with_ai

package service

import (
	"encoding/json"
	"fmt"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/ackwrap/ackrun/internal/ai/gateway"
	"github.com/ackwrap/ackrun/internal/model"
)

func TestAIProjectLifecycle(t *testing.T) {
	svc, db := newWorkbenchFixture(t)
	edit := func(action string, p model.AIProject, want string) {
		t.Helper()
		if got := svc.Edit(model.AIEdit{Action: action, Project: p}); got != want {
			t.Fatalf("%s: %s, want %s", action, got, want)
		}
	}
	load := func() []model.AIProject {
		t.Helper()
		w, err := svc.workspace()
		if err != nil {
			t.Fatal(err)
		}
		return w.Settings.Projects
	}
	p := model.AIProject{Environment: "native", Name: "Demo", Client: "codex", Directory: t.TempDir(), LaunchModel: "ignored", LastLaunch: 42}
	edit("project_save", p, "")
	edit("project_save", p, "AI_PROJECT_DUPLICATE")
	old := load()[0]
	if old.LaunchModel != "" || old.LastLaunch != 0 || old.Revision != 1 || old.ID == "" {
		t.Fatal("unexpected initial project")
	}
	if _, code := svc.Preview(model.AIEdit{Action: "project_launch_preview", Project: old}); code != "" {
		t.Fatal(code)
	}
	edit("project_launched", old, "")
	old.Source, old.Model, old.ReasoningEffort = "first", "same", "high"
	edit("project_save", old, "")
	edit("project_remove", old, "AI_PROJECT_CHANGED")
	p = load()[0]
	if !strings.HasPrefix(p.LaunchModel, gateway.ProjectModelPrefix) || p.LastLaunch <= 0 {
		t.Fatal("lost project launch information")
	}
	if _, code := svc.Preview(model.AIEdit{Action: "project_launch_preview", Project: p}); code != "AI_STOPPED" {
		t.Fatal("bound launch permitted without gateway", code)
	}
	if code := svc.Edit(model.AIEdit{Action: "delete_provider", ID: "first"}); code != "AI_REFERENCED" {
		t.Fatal("project reference lost", code)
	}
	withoutModel := load()[0]
	provider := model.AIProvider{ID: withoutModel.Source, Name: "first", Protocol: "openai", BaseURL: "http://127.0.0.1:18081/v1", Enabled: true}
	if code := svc.Edit(model.AIEdit{Action: "provider", Provider: provider}); code != "AI_REFERENCED" {
		t.Fatal("removed a model used by a project", code)
	}
	p.Favorite = true
	edit("project_save", p, "")
	if next := load()[0]; next.LaunchModel != p.LaunchModel || !next.Favorite {
		t.Fatal("favorite broke the running terminal")
	} else {
		p = next
	}
	if err := db.SaveAIRoute(model.AIRoute{ID: "group", Name: "Group", Strategy: "priority", Members: []model.AITarget{{Provider: "second", Model: "same", Weight: 1}}}); err != nil {
		t.Fatal(err)
	}
	p.Source, p.Model = "group", ""
	edit("project_save", p, "")
	next := load()[0]
	if next.LaunchModel == p.LaunchModel || next.LaunchModel == "" {
		t.Fatal("old terminal silently retargeted")
	}
	edit("project_launched", p, "AI_PROJECT_CHANGED")
	edit("project_remove", next, "")
	edit("project_save", next, "AI_PROJECT_CHANGED")
	if len(load()) != 0 {
		t.Fatal("deleted project returned")
	}
}

func TestAIProjectEnvironmentValidation(t *testing.T) {
	svc, _ := newWorkbenchFixture(t)
	p := model.AIProject{Environment: "wsl:Ubuntu", Name: "Sample", Directory: "/home/demo/app", Client: "gemini"}
	for _, bad := range []string{"relative", "C:\\demo", "/a;other", "/app\nnext"} {
		p2 := p
		p2.Directory = bad
		if code := svc.Edit(model.AIEdit{Action: "project_save", Project: p2}); code != "AI_INVALID" {
			t.Fatal("unsafe directory accepted")
		}
	}
	for _, bad := range []string{"wsl:", "wsl:--exec", "wsl:a/b", "remote"} {
		p2 := p
		p2.Environment = bad
		if code := svc.Edit(model.AIEdit{Action: "project_save", Project: p2}); code != "AI_INVALID" {
			t.Fatal("invalid environment accepted")
		}
	}
	for _, env := range []string{"wsl:Ubuntu", "wsl:Debian"} {
		p.Environment = env
		if code := svc.Edit(model.AIEdit{Action: "project_save", Project: p}); code != "" {
			t.Fatal(code)
		}
	}
	p.ReasoningEffort = "high"
	if code := svc.Edit(model.AIEdit{Action: "project_save", Project: p}); code != "AI_INVALID" {
		t.Fatal("invalid effort accepted")
	}
}

func TestAIProjectRestoresAfterRestartAndRejectsRemovedAliases(t *testing.T) {
	svc, db := newWorkbenchFixture(t)
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var req struct {
			Model string `json:"model"`
		}
		if json.NewDecoder(r.Body).Decode(&req) != nil || req.Model != "actual-model" {
			t.Error("project model was not resolved before forwarding")
			w.WriteHeader(400)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		fmt.Fprint(w, `{"model":"actual-model","choices":[{"message":{"role":"assistant","content":"ok"}}]}`)
	}))
	defer upstream.Close()
	if err := db.SaveAIProvider(model.AIProvider{ID: "mock", Name: "Mock", Enabled: true, BaseURL: upstream.URL + "/v1", Protocol: "openai", Models: []string{"actual-model", "default-model"}}, nil, nil); err != nil {
		t.Fatal(err)
	}
	p := model.AIProject{Name: "Sample", Client: "codex", Environment: "native", Directory: t.TempDir(), Source: "mock", Model: "actual-model"}
	if code := svc.Edit(model.AIEdit{Action: "project_save", Project: p}); code != "" {
		t.Fatal(code)
	}
	p = svc.Status().Workspace.Settings.Projects[0]
	start := func() model.AIStatus {
		t.Helper()
		for range 4 {
			ln, err := net.Listen("tcp4", "127.0.0.1:0")
			if err != nil {
				t.Fatal(err)
			}
			port := ln.Addr().(*net.TCPAddr).Port
			ln.Close()
			st, code := svc.Start(model.AIStart{Source: "mock", Model: "default-model", Port: port})
			if code == "AI_LISTEN" {
				continue
			}
			if code != "" {
				t.Fatal(code)
			}
			preview, code := svc.Preview(model.AIEdit{Action: "project_launch_preview", Project: p})
			if code != "" || preview["instance"] != st.Instance || preview["port"] != port {
				t.Fatal("launch preview does not match active gateway")
			}
			return st
		}
		t.Fatal("could not allocate test port")
		return model.AIStatus{}
	}
	request := func(st model.AIStatus) int {
		r := httptest.NewRequest("POST", "/v1/chat/completions", strings.NewReader(`{"model":"`+p.LaunchModel+`","messages":[{"role":"user","content":"test"}]}`))
		r.Header.Set("Authorization", "Bearer "+st.AccessKey)
		r.Header.Set("X-Ackwrap-Client", "codex")
		r.Header.Set("Session_id", "20262026-0000-4000-b000-000000000007")
		out := httptest.NewRecorder()
		svc.active.ServeHTTP(out, r)
		return out.Code
	}
	st := start()
	if code := request(st); code != 200 {
		t.Fatal("initial launch", code)
	}
	svc.Stop()
	next := start()
	if next.Instance == st.Instance || request(st) != 401 || request(next) != 200 {
		t.Fatal("invalid project or gateway lifecycle")
	}
	h, code := svc.History(7, model.AIHistoryFilter{View: "sessions", Client: "codex", ProjectID: p.ID})
	if code != "" || h.Sessions == nil || len(h.Sessions.Items) != 1 || !h.Sessions.Items[0].CanResume || h.Sessions.Items[0].Requests != 2 {
		t.Fatal("missing resumable project session after restart", code)
	}
	raw, _ := json.Marshal(h)
	if strings.Contains(string(raw), "20262026-") || strings.Contains(string(raw), p.Directory) {
		t.Fatal("private session metadata in list")
	}
	preview := model.AIEdit{Action: "project_launch_preview", Project: p, ResumeSession: h.Sessions.Items[0].Latest.SessionKey}
	if data, code := svc.Preview(preview); code != "" || data["resume_id"] != "20262026-0000-4000-b000-000000000007" {
		t.Fatal("explicit resume failed", code)
	}
	invalid := preview
	invalid.ResumeSession = strings.Repeat("a", 32)
	if _, code := svc.Preview(invalid); code != "AI_SESSION_UNAVAILABLE" {
		t.Fatal("unrelated conversation accepted", code)
	}
	if code := svc.Edit(model.AIEdit{Action: "project_remove", Project: p}); code != "" {
		t.Fatal(code)
	}
	if _, code := svc.Preview(preview); code != "AI_PROJECT_CHANGED" {
		t.Fatal("removed project was resumed", code)
	}
	if request(next) != 409 || svc.Status().Model != "default-model" {
		t.Fatal("removed project reached provider or changed default")
	}
}
