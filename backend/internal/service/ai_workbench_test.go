//go:build with_ai

package service

import (
	"fmt"
	"path/filepath"
	"testing"
	"time"

	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/paths"
	"github.com/ackwrap/ackrun/internal/store"
)

func newWorkbenchFixture(t *testing.T) (*AIGateway, *store.Store) {
	t.Helper()
	dir := t.TempDir()
	db, err := store.Open(filepath.Join(dir, "fixture.db"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { db.Close() })
	var svc AIGateway
	svc.Configure(db, &paths.Paths{DataDir: dir})
	t.Cleanup(svc.Close)
	if err = db.InitAI(); err != nil {
		t.Fatal(err)
	}
	for _, id := range []string{"first", "second"} {
		if err = db.SaveAIProvider(model.AIProvider{ID: id, Name: id, Enabled: true, BaseURL: "http://127.0.0.1:18081/v1", Protocol: "openai", Models: []string{"same"}}, nil, nil); err != nil {
			t.Fatal(err)
		}
	}
	return &svc, db
}

func TestAIWorkbenchCursorAndWindow(t *testing.T) {
	svc, db := newWorkbenchFixture(t)
	now := time.Now()
	insert := func(i int, provider string, when time.Time, status int) {
		t.Helper()
		if err := db.RecordAI(model.AIRequest{Time: when.UnixMilli(), Provider: provider, Model: "same", Client: "codex", Route: fmt.Sprint(i), Status: status, KeyID: "fixture-key"}, 365); err != nil {
			t.Fatal(err)
		}
	}
	for i := 0; i < 205; i++ {
		insert(i, "first", now, 429)
	}
	insert(205, "first-extra", now, 429)
	insert(206, "first", now, 200)
	insert(207, "first", now.AddDate(0, 0, -10), 429)
	summary, code := svc.History(90, model.AIHistoryFilter{SummaryDays: 7})
	if code != "" || len(summary.Days) != 2 || len(summary.ByKey) != 1 || summary.ByKey[0].Count != 207 || len(summary.Recent) != 200 {
		t.Fatalf("unexpected summary code %q, %d days, %d keys, %d recent", code, len(summary.Days), len(summary.ByKey), len(summary.Recent))
	}
	f := model.AIHistoryFilter{PageOnly: true, Dimension: "provider", Value: "first", Query: "CoDeX", Failed: true, Limit: 12}
	seen := map[string]bool{}
	for {
		page, code := svc.History(7, f)
		if code != "" || len(page.Recent) > f.Limit || len(page.Days) != 0 {
			t.Fatal("invalid page", code)
		}
		for _, r := range page.Recent {
			if seen[r.Route] || r.Provider != "first" || r.Status != 429 {
				t.Fatal("page filter or cursor mismatch")
			}
			seen[r.Route] = true
		}
		if page.NextID == 0 {
			break
		}
		if f.BeforeID == 0 {
			insert(208, "first", now, 429)
		}
		f.BeforeTime, f.BeforeID = page.NextTime, page.NextID
	}
	if len(seen) != 205 || seen["208"] || seen["207"] {
		t.Fatalf("cursor lost or duplicated requests: %d", len(seen))
	}
}

func TestAIWorkbenchPreviewAndOrdering(t *testing.T) {
	svc, _ := newWorkbenchFixture(t)
	privacy := model.AIPrivacyConfig{Enabled: true, Action: "redact", CustomRules: []model.AIPrivacyRule{{Enabled: true, Name: "label", Pattern: "EXAMPLE-[0-9]+"}}}
	preview := model.AIEdit{Action: "privacy_preview", Sample: "sample EXAMPLE-123", Privacy: privacy}
	res, code := svc.Preview(preview)
	if code != "" || res["value"] != "sample [REDACTED:label]" || svc.Status().Workspace.Settings.Privacy.Enabled {
		t.Fatal("privacy preview must be isolated", code)
	}
	preview.Privacy.Action = "block"
	res, code = svc.Preview(preview)
	if code != "" || res["blocked"] != true || res["value"] != "" {
		t.Fatal("blocked preview", code)
	}
	preview.Privacy.CustomRules[0].Pattern = "["
	if _, code = svc.Preview(preview); code != "AI_INVALID" {
		t.Fatal("invalid pattern", code)
	}
	for _, id := range []string{"first", "second"} {
		code = svc.Edit(model.AIEdit{Action: "condition_rule_save", ConditionRule: model.AIConditionRule{
			Enabled: true, Name: id, TargetSource: id, TargetModel: "same", Client: "codex", HasImage: true, MinContextChars: 50, TimeWindow: "23:00-01:00",
		}})
		if code != "" {
			t.Fatal(code)
		}
	}
	check := model.AIEdit{Action: "condition_preview", ConditionRule: model.AIConditionRule{Client: "codex", HasImage: true, MinContextChars: 50, TimeWindow: "00:30"}}
	match := func() string {
		t.Helper()
		r, code := svc.Preview(check)
		if code != "" {
			t.Fatal(code)
		}
		if r["match"] == nil {
			return ""
		}
		return r["match"].(model.AIConditionRule).TargetSource
	}
	if match() != "first" {
		t.Fatal("expected first enabled match")
	}
	second := svc.Status().Workspace.Settings.ConditionRules[1]
	if code = svc.Edit(model.AIEdit{Action: "condition_rule_move", ID: second.ID, Position: 0}); code != "" || match() != "second" {
		t.Fatal("rule move", code)
	}
	second.Enabled = false
	if code = svc.Edit(model.AIEdit{Action: "condition_rule_save", ConditionRule: second}); code != "" || match() != "first" {
		t.Fatal("rule edit", code)
	}
	check.ConditionRule.TimeWindow = "02:00"
	if match() != "" {
		t.Fatal("outside window")
	}
}

func TestAIWorkbenchKeyRotationAndProfileRejection(t *testing.T) {
	svc, db := newWorkbenchFixture(t)
	old, code := svc.EditWithResult(model.AIEdit{Action: "gateway_key_create", GatewayKey: model.AIGatewayKey{Name: "fixture", DailyReqLimit: 3, AllowedClients: []string{"codex"}}})
	if code != "" || old == "" {
		t.Fatal("key creation", code)
	}
	key := svc.Status().Workspace.Settings.GatewayKeys[0]
	if err := db.RecordAI(model.AIRequest{Time: time.Now().UnixMilli(), Status: 200, KeyID: key.ID, KeyName: key.Name, Cost: 0.5}, 30); err != nil {
		t.Fatal(err)
	}
	key.Name = "renamed"
	if code = svc.Edit(model.AIEdit{Action: "gateway_key_update", GatewayKey: key}); code != "" {
		t.Fatal(code)
	}
	next, code := svc.EditWithResult(model.AIEdit{Action: "gateway_key_rotate", ID: key.ID})
	st := svc.Status()
	k := st.Workspace.Settings.GatewayKeys[0]
	if code != "" || next == "" || next == old || k.Name != "renamed" || k.ID != key.ID || k.KeyHash != "" || k.DailyReqLimit != 3 || k.TodayRequests != 1 || k.TodayCost != 0.5 || st.CreatedKey != "" {
		t.Fatal("rotation lost scope or counters, or exposed a key")
	}
	bind := model.AIClientBinding{Client: "codex", Enabled: true, Source: "first", Model: "same"}
	if code = svc.Edit(model.AIEdit{Action: "client_binding", ClientBinding: bind}); code != "" {
		t.Fatal(code)
	}
	bind.Source = "second"
	if code = svc.Edit(model.AIEdit{Action: "profile_save", Profile: model.AIConfigProfile{Name: "restore", Bindings: []model.AIClientBinding{bind}, Clients: []model.AIClientSnapshot{{Client: "codex", Model: "same", ReasoningEffort: "high"}}}}); code != "" {
		t.Fatal(code)
	}
	p := svc.Status().Workspace.Settings.Profiles[0]
	if len(p.Clients) != 1 || p.Clients[0].ReasoningEffort != "high" {
		t.Fatal("snapshot was lost")
	}
	if err := db.DeleteAIItem("second", false); err != nil {
		t.Fatal(err)
	}
	if code = svc.Edit(model.AIEdit{Action: "profile_apply", ID: p.ID, UpdatedAt: p.UpdatedAt}); code != "AI_CHANGED" {
		t.Fatal("invalid target accepted", code)
	}
	if svc.Status().Workspace.Settings.ClientBindings[0].Source != "first" {
		t.Fatal("failed profile changed the active binding")
	}
}
