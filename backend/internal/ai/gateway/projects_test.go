//go:build with_ai

package gateway

import (
	"context"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/ackwrap/ackrun/internal/model"
)

func TestAIProjectOverridesOnlyExplicitRequests(t *testing.T) {
	s := &Server{lifetime: context.Background(), port: 11880, record: func(model.AIRequest) {}}
	e := Entry{Provider: model.AIProvider{ID: "provider", Name: "Demo", Protocol: "openai", BaseURL: "https://demo.invalid/v1"}, Model: "default", Key: "fixture"}
	main := Plan{ID: "main", Entries: []Entry{e}}
	e.Model = "selected"
	alias := ProjectModelPrefix + "fixture"
	s.SetProjectPlans(map[string]*Plan{alias: {ID: "group", Name: "project-group", Entries: []Entry{e}}})
	hits := 0
	want := "selected"
	s.client.Transport = scriptedTransport(func(r *http.Request) (*http.Response, error) {
		defer r.Body.Close()
		hits++
		body, _ := io.ReadAll(r.Body)
		if strings.Contains(string(body), alias) || !strings.Contains(string(body), want) {
			t.Fatal("incorrect upstream model")
		}
		return &http.Response{StatusCode: 200, Header: http.Header{"Content-Type": {"application/json"}}, Body: io.NopCloser(strings.NewReader(string(okChatResponse("ok"))))}, nil
	})
	send := func(m string, allowed string) int {
		w := httptest.NewRecorder()
		r := httptest.NewRequest("POST", "/v1/chat/completions", strings.NewReader(`{"model":"`+m+`","messages":[{"role":"user","content":"hello"}]}`))
		s.forwardWithAuth(w, r, &main, false, authResult{rule: &model.AIGatewayKey{AllowedModels: []string{allowed}}})
		return w.Code
	}
	if send(alias, "default") != 403 || send(alias, "project-group") != 200 || hits != 1 {
		t.Fatal("project route or allowed model check failed")
	}
	want = "default"
	if send("default", "default") != 200 || hits != 2 {
		t.Fatal("client default changed")
	}
	s.SetProjectPlans(nil)
	if send(alias, "project-group") != 409 || hits != 2 {
		t.Fatal("removed project fell back to default")
	}
}
