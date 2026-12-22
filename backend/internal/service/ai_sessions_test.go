//go:build with_ai

package service

import (
	"fmt"
	"testing"
	"time"

	"github.com/ackwrap/ackrun/internal/model"
)

func TestAISessionReportSnapshot(t *testing.T) {
	svc, db := newWorkbenchFixture(t)
	ts := time.Now().UnixMilli()
	record := func(r model.AIRequest) {
		t.Helper()
		r.Time = ts
		if err := db.RecordAI(r, 30); err != nil {
			t.Fatal(err)
		}
	}
	record(model.AIRequest{Path: "/internal/intent", Status: 200, Client: "intent-classifier"})
	record(model.AIRequest{Client: "codex", Status: 200})
	record(model.AIRequest{Client: "gemini-cli", SessionKey: "other", Status: 502})
	for i := 0; i < 3; i++ {
		record(model.AIRequest{Client: "codex", ProjectID: "p", SessionKey: fmt.Sprint(i), Status: 200})
	}
	f := model.AIHistoryFilter{View: "sessions", Client: "codex", Limit: 2}
	list := func() model.AIHistory {
		t.Helper()
		h, code := svc.History(7, f)
		if code != "" || h.Sessions == nil {
			t.Fatal("session query", code)
		}
		return h
	}
	h := list()
	if h.Sessions.Total != 3 || h.Sessions.Summary.Requests != 4 || h.Sessions.Unassigned != 1 ||
		h.Sessions.Summary.InputSamples != 0 || len(h.Sessions.Items) != 2 || h.Sessions.Items[0].Latest.SessionKey != "2" || h.NextID == 0 {
		t.Fatal("missing, unassigned or tied records")
	}
	f.SnapshotID, f.BeforeTime, f.BeforeID = h.Sessions.SnapshotID, h.NextTime, h.NextID
	record(model.AIRequest{Client: "codex", SessionKey: "0", ProjectID: "p", Status: 200})
	page := list()
	if len(page.Sessions.Items) != 1 || page.Sessions.Items[0].Requests != 1 || page.Sessions.Items[0].Latest.SessionKey != "0" || page.NextID != 0 {
		t.Fatal("cursor drift")
	}
	f = model.AIHistoryFilter{View: "sessions", ProjectID: "p"}
	h = list()
	if h.Sessions.Summary.Requests != 4 || h.Sessions.Unassigned != 0 || h.Sessions.Items[0].Requests != 2 {
		t.Fatal("project filter or refresh")
	}
	f = model.AIHistoryFilter{View: "sessions"}
	if list().Sessions.Summary.Requests != 6 {
		t.Fatal("internal classifier was counted as a turn")
	}
}

// Covers the side-call and missing-cache examples of internal/gui/context_test.go
// in yetone/magpie at 757c20deefb6a63d4462174c5f91a192145c65c5 (MIT, (c) 2026 yetone).
func TestAIContextTimelineAndCache(t *testing.T) {
	svc, db := newWorkbenchFixture(t)
	now := time.Now().UnixMilli()
	add := func(n, cache int64, tools, known, confirmed, asked bool) {
		t.Helper()
		r := model.AIRequest{Time: now, SessionKey: "session", Client: "codex", Status: 200, Input: n - cache, CacheRead: cache, Output: 3, Metered: true,
			Context: &model.AIRequestContext{InputKnown: true, OutputKnown: true, Window: 64000, ReadKnown: known, WithTools: tools, Compacted: confirmed, CompactRequest: asked}}
		if err := db.RecordAI(r, 30); err != nil {
			t.Fatal(err)
		}
	}
	add(40000, 30000, true, true, false, false)
	add(100, 0, false, false, false, false)
	add(30000, 0, true, true, false, false)
	add(12000, 0, true, false, false, false)
	add(9000, 0, false, false, false, true)
	add(8000, 0, true, false, true, false)
	h, code := svc.History(30, model.AIHistoryFilter{View: "sessions"})
	if code != "" || len(h.Sessions.Items) != 1 {
		t.Fatal("missing conversation", code)
	}
	a := h.Sessions.Items[0]
	if a.Input != 99100 || a.Hits != 30000 || a.CacheBase != 70000 || a.ReadSamples != 2 || a.WriteSamples != 0 || a.Compactions != 1 || a.CompactRequests != 1 {
		t.Fatal("invalid measurements")
	}
	if len(a.Points) != 5 || a.Points[1].Inferred || !a.Points[2].Inferred || !a.Points[3].CompactRequest || !a.Points[4].Compacted {
		t.Fatal("side call, inference or confirmed event mismatch")
	}
	details, code := svc.History(30, model.AIHistoryFilter{Dimension: "session", Value: "session", CompactionsOnly: true, PageOnly: true})
	if code != "" || len(details.Recent) != 2 {
		t.Fatal("event drilldown", code)
	}
	for i := 0; i < 40; i++ {
		add(1200, 0, true, false, false, false)
	}
	h, code = svc.History(30, model.AIHistoryFilter{View: "sessions"})
	if code != "" || len(h.Sessions.Items[0].Points) != 32 || h.Sessions.Items[0].Requests != 46 {
		t.Fatal("timeline truncated aggregate")
	}
}
