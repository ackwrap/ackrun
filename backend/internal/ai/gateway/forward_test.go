//go:build with_ai

package gateway

import (
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/ackwrap/ackrun/internal/model"
)

type scriptedTransport func(*http.Request) (*http.Response, error)

func (f scriptedTransport) RoundTrip(r *http.Request) (*http.Response, error) {
	return f(r)
}

func TestForwardRouting(t *testing.T) {
	p := &Plan{Name: "group", Entries: []Entry{
		{Provider: model.AIProvider{Name: "A", Protocol: "openai", BaseURL: "https://a.invalid/v1"}, Model: "first"},
		{Provider: model.AIProvider{Name: "B", Protocol: "openai", BaseURL: "https://b.invalid/v1"}, Model: "second"},
	}}
	for _, tc := range []struct {
		name          string
		first, status int
		want          []string
	}{
		{"rate limited", 429, 200, []string{"first", "second"}},
		{"unavailable", 503, 200, []string{"first", "second"}},
		{"denied", 403, 403, []string{"first"}},
		{"disconnect", 0, 502, []string{"first"}},
		{"success", 200, 200, []string{"first"}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			var seen []string
			var records []model.AIRequest
			s := &Server{lifetime: context.Background(), record: func(r model.AIRequest) { records = append(records, r) }}
			s.client.Transport = scriptedTransport(func(r *http.Request) (*http.Response, error) {
				defer r.Body.Close()
				var body struct{ Model string }
				if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
					t.Fatal(err)
				}
				seen = append(seen, body.Model)
				code := 200
				if len(seen) == 1 {
					code = tc.first
				}
				if code == 0 {
					return nil, io.ErrUnexpectedEOF
				}
				return &http.Response{StatusCode: code, Header: make(http.Header), Body: io.NopCloser(strings.NewReader("{}"))}, nil
			})
			w := httptest.NewRecorder()
			s.forward(w, httptest.NewRequest("POST", "/v1/responses", strings.NewReader(`{"model":"client"}`)), p, false)
			if w.Code != tc.status || !slices.Equal(seen, tc.want) || len(records) != 1 || records[0].Attempts != len(tc.want) || records[0].Status != tc.status {
				t.Fatalf("status %d, models %v, records %+v", w.Code, seen, records)
			}
		})
	}
}

func TestForward429CooldownAndRecovery(t *testing.T) {
	now := time.Unix(1700000000, 0)
	p := &Plan{Name: "group", Entries: []Entry{
		{Provider: model.AIProvider{ID: "p-a", Name: "A", Protocol: "openai", BaseURL: "https://a.invalid/v1"}, Model: "first"},
		{Provider: model.AIProvider{ID: "p-b", Name: "B", Protocol: "openai", BaseURL: "https://b.invalid/v1"}, Model: "second"},
	}}
	var seen []string
	var records []model.AIRequest
	failA := true
	s := &Server{
		lifetime: context.Background(),
		record:   func(r model.AIRequest) { records = append(records, r) },
		now:      func() time.Time { return now },
	}
	s.client.Transport = scriptedTransport(func(r *http.Request) (*http.Response, error) {
		defer r.Body.Close()
		var body struct{ Model string }
		_ = json.NewDecoder(r.Body).Decode(&body)
		seen = append(seen, body.Model)
		if body.Model == "first" && failA {
			h := make(http.Header)
			h.Set("Retry-After", "20")
			return &http.Response{StatusCode: 429, Header: h, Body: io.NopCloser(strings.NewReader("{}"))}, nil
		}
		return &http.Response{StatusCode: 200, Header: make(http.Header), Body: io.NopCloser(strings.NewReader("{}"))}, nil
	})

	// Request 1: A hits 429 -> falls over to B and cools A for 20s.
	w1 := httptest.NewRecorder()
	s.forward(w1, httptest.NewRequest("POST", "/v1/responses", strings.NewReader(`{"model":"x"}`)), p, false)
	if w1.Code != 200 || !slices.Equal(seen, []string{"first", "second"}) || records[0].FailoverReason != "rate_limited" {
		t.Fatalf("req1 code=%d seen=%v rec=%+v", w1.Code, seen, records[0])
	}

	// Request 2 (10s later): A is still cooling -> skips straight to B.
	seen = nil
	now = now.Add(10 * time.Second)
	w2 := httptest.NewRecorder()
	s.forward(w2, httptest.NewRequest("POST", "/v1/responses", strings.NewReader(`{"model":"x"}`)), p, false)
	if w2.Code != 200 || !slices.Equal(seen, []string{"second"}) || records[1].Attempts != 1 {
		t.Fatalf("req2 should skip cooling A: code=%d seen=%v rec=%+v", w2.Code, seen, records[1])
	}

	// Request 3 (15s later, past 20s cooldown): A recovers and handles first.
	seen = nil
	failA = false
	now = now.Add(15 * time.Second)
	w3 := httptest.NewRecorder()
	s.forward(w3, httptest.NewRequest("POST", "/v1/responses", strings.NewReader(`{"model":"x"}`)), p, false)
	if w3.Code != 200 || !slices.Equal(seen, []string{"first"}) {
		t.Fatalf("req3 should recover A: code=%d seen=%v", w3.Code, seen)
	}
}
