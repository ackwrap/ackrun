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
