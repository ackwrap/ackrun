//go:build with_ai

package service

import (
	"bytes"
	"encoding/json"
	"fmt"
	"net"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/paths"
	"github.com/ackwrap/ackrun/internal/store"
)

func TestAITraySwitchUsesObservedInstanceAndDestination(t *testing.T) {
	a, db := newWorkbenchFixture(t)
	hits := make(chan string, 6)
	for _, id := range []string{"first", "second"} {
		srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			var input struct {
				Model string `json:"model"`
			}
			if json.NewDecoder(r.Body).Decode(&input) != nil {
				w.WriteHeader(400)
				return
			}
			hits <- id + "/" + input.Model
			w.Header().Set("Content-Type", "application/json")
			fmt.Fprint(w, `{"choices":[{"message":{"role":"assistant","content":"test"}}]}`)
		}))
		defer srv.Close()
		if err := db.SaveAIProvider(model.AIProvider{ID: id, Name: id, Enabled: true, Models: []string{"one", "two"}, Protocol: "openai", BaseURL: srv.URL + "/v1"}, nil, nil); err != nil {
			t.Fatal(err)
		}
	}
	if err := db.SaveAIRoute(model.AIRoute{ID: "group", Name: "Group", Strategy: "priority", Members: []model.AITarget{{Provider: "second", Model: "one"}}}); err != nil {
		t.Fatal(err)
	}
	cfg := model.AISettings{RetentionDays: 30, ClientBindings: []model.AIClientBinding{{Client: "codex", Enabled: true, Source: "first", Model: "two"}}}
	if err := db.SaveAISettings(cfg); err != nil {
		t.Fatal(err)
	}
	start := func() model.AIStatus {
		t.Helper()
		for range 4 {
			ln, err := net.Listen("tcp4", "127.0.0.1:0")
			if err != nil {
				t.Fatal(err)
			}
			port := ln.Addr().(*net.TCPAddr).Port
			ln.Close()
			s, code := a.Start(model.AIStart{Port: port, Source: "first", Model: "one"})
			if code == "AI_LISTEN" {
				continue
			}
			if code != "" {
				t.Fatal(code)
			}
			return s
		}
		t.Fatal("port")
		return model.AIStatus{}
	}
	st := start()
	send := func(client, expected string) {
		t.Helper()
		req := httptest.NewRequest("POST", "/v1/chat/completions", strings.NewReader(`{"model":"input","messages":[{"role":"user","content":"test"}]}`))
		req.Header.Set("Authorization", "Bearer "+st.AccessKey)
		if client != "" {
			req.Header.Set("X-Ackwrap-Client", client)
		}
		rw := httptest.NewRecorder()
		a.active.ServeHTTP(rw, req)
		if rw.Code != 200 {
			t.Fatal("inference status", rw.Code)
		}
		select {
		case got := <-hits:
			if got != expected {
				t.Fatalf("got %s want %s", got, expected)
			}
		default:
			t.Fatal("no mock hit")
		}
	}
	send("", "first/one")
	command := func(id, m string) model.AIStart {
		state := a.Status()
		return model.AIStart{Source: id, Model: m, Instance: state.Instance, Revision: state.SwitchRevision}
	}
	stale := command("first", "two")
	if code := a.SwitchChecked(stale); code != "" {
		t.Fatal(code)
	}
	send("", "first/two")
	if a.SwitchChecked(stale) != "AI_CHANGED" {
		t.Fatal("accepted stale selection")
	}
	if code := a.SwitchChecked(command("group", "")); code != "" {
		t.Fatal(code)
	}
	send("", "second/one")
	send("codex", "first/two")
	if code := a.Edit(model.AIEdit{Action: "profile_apply", Instance: st.Instance, SwitchRevision: stale.Revision, ID: "absent"}); code != "AI_CHANGED" {
		t.Fatal("stale profile", code)
	}
	current := command("first", "one")
	a.Stop()
	if a.SwitchChecked(current) != "AI_STOPPED" {
		t.Fatal("implicitly started stopped gateway")
	}
	st = start()
	if a.SwitchChecked(current) != "AI_CHANGED" {
		t.Fatal("accepted previous instance")
	}
}

func TestAIAlertsBudgetAndFailures(t *testing.T) {
	a, db := newWorkbenchFixture(t)
	settings := model.AISettings{RetentionDays: 1, DailyBudgetUSD: 1, MonthlyBudgetUSD: 2, Alerts: model.AIAlertSettings{Budget: true, Quota: true, Failures: 3}}
	if err := db.SaveAISettings(settings); err != nil {
		t.Fatal(err)
	}
	record := a.recorder()
	r := model.AIRequest{Time: time.Now().UnixMilli(), Provider: "first", Model: "one", Status: 200, Cost: 1, Priced: true}
	var wg sync.WaitGroup
	for range 8 {
		wg.Go(func() { record(r) })
	}
	wg.Wait()
	s := a.Status()
	if len(s.Alerts) != 2 || s.Budget == nil || s.Budget.Day != 8 || s.Budget.Month != 8 || s.Budget.MonthPriced != 8 {
		t.Fatalf("alerts %d totals %+v", len(s.Alerts), s.Budget)
	}
	r.Priced = false
	r.Cost = 10
	r.Status = 503
	for range 5 {
		record(r)
	}
	s = a.Status()
	if len(s.Alerts) != 3 || s.Alerts[0].Kind != "failures" || s.Budget.DayUnknown != 5 || s.Budget.Day != 8 {
		t.Fatal("failure dedup or unknown cost")
	}
	r.Status = 200
	r.Cost = 0
	r.Priced = true
	record(r)
	r.Status = 503
	for range 3 {
		record(r)
	}
	if n := len(a.Status().Alerts); n != 4 {
		t.Fatal("did not rearm", n)
	}
	q := model.AIProviderQuota{ProviderID: "first", CheckedAt: time.Now().UnixMilli(), Supported: true, Windows: []model.AIQuotaWindow{{Name: "daily", ResetsAt: time.Now().Add(10 * time.Minute).Unix()}}}
	for range 2 {
		if _, code := a.currentQuotaResults([]model.AIProviderQuota{q}); code != "" {
			t.Fatal(code)
		}
		q.Windows[0].ResetsAt++
	}
	q.Error = "failed"
	q.Windows[0].ResetsAt = time.Now().Add(time.Minute).UnixMilli()
	_, _ = a.currentQuotaResults([]model.AIProviderQuota{q})
	if n := len(a.Status().Alerts); n != 5 {
		t.Fatal("quota dedup", n)
	}
	if err := db.InitAI(); err != nil {
		t.Fatal(err)
	}
	second := AIGateway{}
	second.Configure(db, a.paths)
	defer second.Close()
	second.recorder()(r)
	if n := len(second.Status().Alerts); n != 5 {
		t.Fatal("restart replayed alerts", n)
	}
	if code := a.Edit(model.AIEdit{Action: "alert_settings"}); code != "" {
		t.Fatal(code)
	}
	record(r)
	if len(a.Status().Alerts) != 0 {
		t.Fatal("disabled reminders reappeared")
	}
}

func emptyAIMigrationTarget(t *testing.T) (*AIGateway, *store.Store) {
	dir := t.TempDir()
	db, err := store.Open(filepath.Join(dir, "empty.db"))
	if err != nil {
		t.Fatal(err)
	}
	a := &AIGateway{}
	a.Configure(db, &paths.Paths{DataDir: dir})
	t.Cleanup(func() { a.Close(); db.Close() })
	return a, db
}

func TestAIBackupConflictsAndRevocation(t *testing.T) {
	a, db := newWorkbenchFixture(t)
	w, err := db.AIWorkspace()
	if err != nil {
		t.Fatal(err)
	}
	p := w.Providers[0]
	p.Enabled = false
	if err = db.SaveAIProvider(p, nil, nil); err != nil {
		t.Fatal(err)
	}
	p.Models = []string{"new"}
	b := aiBundle{Providers: []model.AIProvider{portableProvider(p, false)}, Routes: []model.AIRoute{{ID: "group", Name: "Team", Strategy: "round_robin", Members: []model.AITarget{{Provider: p.ID, Model: "new"}}}}}
	backup, code := exportAI(b, model.AIBackupRequest{})
	if code != "" {
		t.Fatal(code)
	}
	req := model.AIBackupRequest{Action: "preview", Archive: backup.Archive}
	preview, code := a.Backup(req)
	if code != "" || preview.Items[0].Choice != "skip" || preview.Items[0].State != "conflict" || !slices.Contains(preview.Items[0].Differences, "models") {
		t.Fatal("conflict not shown", code)
	}
	req.Choices = map[string]string{preview.Items[0].Key: "copy"}
	req.Action = "apply"
	req.Plan = preview.Plan
	if _, code = a.Backup(req); code != "AI_PLAN_CHANGED" {
		t.Fatal("changed selection accepted", code)
	}
	req.Action = "preview"
	preview, code = a.Backup(req)
	if code != "" {
		t.Fatal(code)
	}
	req.Action = "apply"
	req.Plan = preview.Plan
	if _, code = a.Backup(req); code != "" {
		t.Fatal(code)
	}
	st := a.Status()
	copy := st.Workspace.Providers[2]
	if st.Workspace.Providers[0].Enabled || copy.Enabled || copy.Name == p.Name || copy.ID == p.ID || st.Workspace.Routes[0].Members[0].Provider != copy.ID {
		t.Fatal("broken copy or revoked access")
	}
	if _, code = a.Backup(model.AIBackupRequest{Action: "undo"}); code != "" {
		t.Fatal(code)
	}
	req.Action = "preview"
	req.Choices["provider-0"] = "replace"
	preview, code = a.Backup(req)
	if code != "" {
		t.Fatal(code)
	}
	req.Action = "apply"
	req.Plan = preview.Plan
	if _, code = a.Backup(req); code != "" {
		t.Fatal(code)
	}
	st = a.Status()
	if st.Workspace.Providers[0].Enabled || st.Workspace.Providers[0].Models[0] != "new" {
		t.Fatal("replacement did not respect local state")
	}
	if err = db.SaveAISettings(model.AISettings{RetentionDays: 5}); err != nil {
		t.Fatal(err)
	}
	if _, code = a.Backup(model.AIBackupRequest{Action: "undo"}); code != "AI_PLAN_CHANGED" {
		t.Fatal("undo overwrote later changes", code)
	}
	if a.Status().Workspace.Settings.RetentionDays != 5 {
		t.Fatal("later changes lost")
	}
	missing := b
	missing.Routes = []model.AIRoute{{ID: "broken", Name: "Missing", Strategy: "round_robin", Members: []model.AITarget{{Provider: "gone", Model: "a"}}}}
	missing.Profiles = []model.AIConfigProfile{{ID: "profile", Name: "Example", DefaultSource: "broken"}}
	file, _ := exportAI(missing, model.AIBackupRequest{})
	view, errCode := a.Backup(model.AIBackupRequest{Action: "preview", Archive: file.Archive})
	if errCode != "" || view.Items[1].State != "missing" || view.Items[2].State != "missing" {
		t.Fatal("dependency preview", errCode)
	}
	bad := b
	bad.Routes = []model.AIRoute{{ID: "cycle", Name: "Cycle", Strategy: "round_robin", Members: []model.AITarget{{Route: "cycle"}}}}
	result, _ := exportAI(bad, model.AIBackupRequest{})
	if _, code = a.Backup(model.AIBackupRequest{Action: "preview", Archive: result.Archive}); code != "AI_ROUTE_CYCLE" {
		t.Fatal("cycle accepted", code)
	}
	result.Archive[1] ^= 1
	if _, code = a.Backup(model.AIBackupRequest{Action: "preview", Archive: result.Archive}); code != "AI_ARCHIVE" {
		t.Fatal("corrupt archive", code)
	}
}
func TestAIBackupSelectedParts(t *testing.T) {
	a, db := newWorkbenchFixture(t)
	route := model.AIRoute{ID: "auto", Name: "Auto", Strategy: "round_robin", Members: []model.AITarget{{Provider: "first", Model: "same"}}}
	if err := db.SaveAIRoute(route); err != nil {
		t.Fatal(err)
	}
	settings := model.AISettings{RetentionDays: 30, DailyBudgetUSD: 8, Profiles: []model.AIConfigProfile{{ID: "prof", Name: "Fixture", DefaultSource: "auto"}}}
	if err := db.SaveAISettings(settings); err != nil {
		t.Fatal(err)
	}
	view, code := a.Backup(model.AIBackupRequest{Action: "manifest"})
	if code != "" || view.Plan == "" || view.Counts["route"] != 1 || !slices.Contains(view.Requires["route"], "provider") || !slices.Contains(view.Requires["profile"], "route") {
		t.Fatal("dependency manifest", code)
	}
	req := model.AIBackupRequest{Action: "export", Plan: view.Plan}
	for _, parts := range [][]string{{}, {"unknown"}, {"provider", "provider"}, {"profile"}, {"route", "profile"}} {
		req.Parts = parts
		if _, code := a.Backup(req); code != "AI_ARCHIVE" {
			t.Fatal("invalid selection", parts, code)
		}
	}
	req.Parts = []string{"provider", "route"}
	res, code := a.Backup(req)
	if code != "" {
		t.Fatal(code)
	}
	importReq := model.AIBackupRequest{Action: "preview", Archive: res.Archive}
	b, _, code := openAI(importReq)
	if code != "" || len(b.Counts) != 2 || len(b.Profiles) != 0 || b.Day != 0 || !slices.Contains(b.Omitted, "budget") || !slices.Contains(b.Omitted, "profile") {
		t.Fatal("scope leaked", code)
	}
	dst, d := emptyAIMigrationTarget(t)
	if _, err := dst.workspace(); err != nil {
		t.Fatal(err)
	}
	if err := d.SaveAISettings(model.AISettings{RetentionDays: 30, DailyBudgetUSD: 4}); err != nil {
		t.Fatal(err)
	}
	preview, code := dst.Backup(importReq)
	if code != "" || slices.ContainsFunc(preview.Items, func(row model.AIBackupItem) bool { return row.Kind == "budget" || row.Kind == "profile" }) {
		t.Fatal("excluded part in preview", code)
	}
	importReq.Action, importReq.Plan = "apply", preview.Plan
	if _, code = dst.Backup(importReq); code != "" {
		t.Fatal(code)
	}
	w := dst.Status().Workspace
	if w.Settings.DailyBudgetUSD != 4 || len(w.Routes) != 1 || len(w.Settings.Profiles) != 0 {
		t.Fatal("wrong import scope")
	}
	settings.DailyBudgetUSD++
	if err := db.SaveAISettings(settings); err != nil {
		t.Fatal(err)
	}
	if _, code := a.Backup(req); code != "AI_PLAN_CHANGED" {
		t.Fatal("outdated manifest accepted", code)
	}
}

func TestAIBackupRoundTripAndUndo(t *testing.T) {
	src, db := newWorkbenchFixture(t)
	route := model.AIRoute{ID: "group", Name: "Auto", Strategy: "round_robin", Members: []model.AITarget{{Provider: "first", Model: "same"}}}
	if err := db.SaveAIRoute(route); err != nil {
		t.Fatal(err)
	}
	if err := db.SaveAIRoute(model.AIRoute{ID: "outer", Name: "Outer", Strategy: "round_robin", Members: []model.AITarget{{Route: "group"}}}); err != nil {
		t.Fatal(err)
	}
	settings := model.AISettings{RetentionDays: 30, DailyBudgetUSD: 5, Profiles: []model.AIConfigProfile{{ID: "profile", Name: "Profile", DefaultSource: "outer", Description: "private-description"}}, Projects: []model.AIProject{{ID: "project", Client: "codex", Directory: filepath.Join(t.TempDir(), "synthetic-private-path"), Environment: "native", Source: "outer", Name: "Example"}}, GatewayKeys: []model.AIGatewayKey{{ID: "hidden-key", Name: "private-key"}}}
	if err := db.SaveAISettings(settings); err != nil {
		t.Fatal(err)
	}
	if code := src.Edit(model.AIEdit{Action: "resource_save", Resource: model.AIResource{AIResourceInfo: model.AIResourceInfo{Name: "skill", Kind: "skill"}, AIResourceDefinition: model.AIResourceDefinition{Description: "Task", Body: "private-definition"}}}); code != "" {
		t.Fatal(code)
	}
	for _, private := range []bool{false, true} {
		result, code := src.Backup(model.AIBackupRequest{Action: "export", Private: private, Password: "test-phrase"})
		if code != "" {
			t.Fatal(code)
		}
		for _, v := range []string{"private-description", "private-definition", "private-key", "hidden-key", "test-phrase", "127.0.0.1", "synthetic-private-path"} {
			if bytes.Contains(result.Archive, []byte(v)) {
				t.Fatal("unexpected private data")
			}
		}
		dst, d := emptyAIMigrationTarget(t)
		req := model.AIBackupRequest{Action: "preview", Archive: result.Archive}
		if private {
			req.Password = "incorrect"
			if _, code := dst.Backup(req); code != "AI_ARCHIVE" {
				t.Fatal("wrong phrase accepted", code)
			}
			req.Password = "test-phrase"
		}
		preview, code := dst.Backup(req)
		if code != "" || preview.Changes < 7 {
			t.Fatal(code, preview.Changes)
		}
		if len(dst.Status().Workspace.Providers) != 0 || d.HasAIUndo() {
			t.Fatal("preview wrote changes")
		}
		req.Action = "apply"
		req.Plan = preview.Plan
		if _, code = dst.Backup(req); code != "" {
			t.Fatal(code)
		}
		st := dst.Status()
		if st.Running || !st.CanUndo || len(st.Workspace.Settings.GatewayKeys) != 0 || st.Workspace.Providers[0].Enabled || st.Workspace.Settings.Profiles[0].DefaultSource != st.Workspace.Routes[1].ID || st.Workspace.Routes[1].Members[0].Route != st.Workspace.Routes[0].ID {
			t.Fatal("restore scope")
		}
		if _, code := dst.Preview(model.AIEdit{Action: "project_launch_preview", Project: st.Workspace.Settings.Projects[0]}); code != "AI_PROJECT_CHANGED" {
			t.Fatal("imported project is launchable", code)
		}
		items, err := d.AIResources()
		if err != nil || private != (len(items) == 1) {
			t.Fatal("definition scope", err, len(items))
		}
		if private {
			data, c := dst.readResource(st.Workspace, items[0])
			if c != "" || data.Current.Body != "private-definition" {
				t.Fatal("resource restore", c)
			}
		}
		if _, code = dst.Backup(req); code != "AI_PLAN_CHANGED" {
			t.Fatal("duplicate apply", code)
		}
		req.Action = "preview"
		again, code := dst.Backup(req)
		if code != "" || again.Changes != 0 {
			t.Fatal("reimport", code, again.Changes)
		}
		if _, code = dst.Backup(model.AIBackupRequest{Action: "undo"}); code != "" {
			t.Fatal(code)
		}
		if len(dst.Status().Workspace.Providers) != 0 || d.HasAIUndo() {
			t.Fatal("undo did not restore empty workspace")
		}
	}
}
