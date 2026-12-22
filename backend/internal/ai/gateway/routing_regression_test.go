//go:build with_ai

package gateway

import (
	"context"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/ackwrap/ackrun/internal/model"
)

func TestAIClassifierPrivacyAndBilling(t *testing.T) {
	var records []model.AIRequest
	s := &Server{lifetime: context.Background(), port: 11880, record: func(r model.AIRequest) { records = append(records, r) }}
	leaf := Entry{Provider: model.AIProvider{ID: "test", Name: "Test", Protocol: "openai", BaseURL: "https://test.invalid/v1", InputPrice: 2, OutputPrice: 4}, Model: "main", Key: "fixture"}
	main := Plan{ID: "main", Entries: []Entry{leaf}}
	leaf.Model, leaf.AccountID = "classify", "classifier-account"
	s.SetIntentConfig(model.AIIntentConfig{Enabled: true, Mode: "llm"}, nil, &Plan{ID: "classifier", Entries: []Entry{leaf}})
	hits := 0
	s.client.Transport = scriptedTransport(func(r *http.Request) (*http.Response, error) {
		defer r.Body.Close()
		hits++
		body, _ := io.ReadAll(r.Body)
		if strings.Contains(string(body), "private-sample") || !strings.Contains(string(body), "hello") {
			t.Fatal("unredacted or lost text")
		}
		return &http.Response{StatusCode: 200, Header: http.Header{"Content-Type": {"application/json"}}, Body: io.NopCloser(strings.NewReader(string(okChatResponse("coding"))))}, nil
	})
	send := func(action string) int {
		s.SetPrivacyConfig(model.AIPrivacyConfig{Enabled: true, Action: action, CustomRules: []model.AIPrivacyRule{{Enabled: true, Name: "sample", Pattern: "private-sample"}}})
		w := httptest.NewRecorder()
		r := httptest.NewRequest("POST", "/v1/chat/completions", strings.NewReader(`{"model":"main","messages":[{"role":"user","content":"hello private-sample"}]}`))
		s.forwardWithAuth(w, r, &main, false, authResult{keyID: "test-key", keyName: "Fixture"})
		return w.Code
	}
	if send("block") != 400 || hits != 0 || len(records) != 1 {
		t.Fatal("blocked request reached the classifier or provider")
	}
	if send("redact") != 200 || hits != 2 || len(records) != 3 {
		t.Fatal("expected classification and inference")
	}
	rec := records[1]
	if rec.Client != "intent-classifier" || rec.Path != "/internal/intent" || rec.AccountID != "classifier-account" || rec.Model != "classify" || !rec.Priced || rec.Cost != 40.0/1e6 {
		t.Fatal("missing classifier billing record")
	}
	keys := []model.AIGatewayKey{{ID: "test-key"}}
	s.FillUsage(keys)
	if keys[0].TodayRequests != 1 || keys[0].TodayCost != 80.0/1e6 {
		t.Fatal("classification must contribute cost only")
	}
}

func TestAIQuotaVersionAndReset(t *testing.T) {
	now := time.Now()
	s := &Server{}
	pool := &AccountPool{}
	pool.Replace([]Account{{ID: "a", Revision: 1}, {ID: "b", Revision: 1}})
	p := &Plan{ID: "group", Name: "Quota", Strategy: "quota", Entries: []Entry{{Provider: model.AIProvider{ID: "src"}, Accounts: pool}}}
	s.SetQuotaSnapshots([]model.AIProviderQuota{
		{ProviderID: "src", AccountID: "a", AccountRevision: 1, Supported: true, Windows: []model.AIQuotaWindow{{UsedPercent: 5, ResetsAt: now.Add(time.Minute).UnixMilli()}, {UsedPercent: 98, Aside: true}}},
		{ProviderID: "src", AccountID: "b", AccountRevision: 1, Supported: true, Windows: []model.AIQuotaWindow{{UsedPercent: 55}}},
	})
	first := func(at time.Time) string { return s.evaluatePlan(p, planEvalOptions{now: at}).ordered[0].AccountID }
	if first(now) != "a" || first(now.Add(time.Minute)) != "b" {
		t.Fatal("reset window influenced ranking")
	}
	pool.Replace([]Account{{ID: "a", Revision: 2}, {ID: "b", Revision: 1}})
	if first(now) != "b" {
		t.Fatal("replaced key inherited old quota")
	}
}

func TestAISchedulerPreviewAndNestedSticky(t *testing.T) {
	makeLeaf := func(id string, weight int) Entry {
		return Entry{Provider: model.AIProvider{ID: id, Name: id, Protocol: "openai", BaseURL: "https://fixture.invalid/v1"}, Key: "fixture", Model: "m", Weight: weight}
	}
	s := &Server{lifetime: context.Background()}
	child := &Plan{ID: "child", Name: "nested", Strategy: "weighted", Entries: []Entry{makeLeaf("one", 2), makeLeaf("two", 1)}}
	root := &Plan{ID: "root", Name: "top", Strategy: "priority", Entries: []Entry{{SubPlan: child}}}
	sim := func(session string) string {
		return s.SimulatePlan(root, nil, model.AIIntentConfig{}, nil, model.AIRouteSimulationRequest{SessionID: session}, time.Now()).Candidates[0].ProviderID
	}
	if s.selectEntries(root, false, "", "")[0].Provider.ID != "one" || sim("") != "two" || sim("") != "two" || s.selectEntries(root, false, "", "")[0].Provider.ID != "two" {
		t.Fatal("weighted preview diverged or advanced the scheduler")
	}
	var served string
	s.client.Transport = scriptedTransport(func(r *http.Request) (*http.Response, error) {
		defer r.Body.Close()
		return &http.Response{StatusCode: 200, Header: make(http.Header), Body: io.NopCloser(strings.NewReader(string(okChatResponse("ok"))))}, nil
	})
	s.record = func(rec model.AIRequest) { served = rec.Provider }
	request := func() string {
		w := httptest.NewRecorder()
		r := httptest.NewRequest("POST", "/v1/chat/completions", strings.NewReader(`{"model":"m","messages":[]}`))
		r.Header.Set("X-Session-ID", "thread")
		s.forward(w, r, root, false)
		if w.Code != 200 {
			t.Fatal(w.Code)
		}
		return served
	}
	child.Strategy = "sticky"
	if request() != "one" || sim("thread") != "one" || request() != "one" {
		t.Fatal("nested sticky selection diverged")
	}
	s.SetSeatPaused("one|m", true)
	if request() != "two" {
		t.Fatal("sticky selection ignored pause")
	}
	s.SetSeatPaused("one|m", false)
	if request() != "two" || request() != "two" {
		t.Fatal("new successful target was not retained")
	}
}
