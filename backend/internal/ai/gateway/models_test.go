//go:build with_ai

package gateway

import (
	"context"
	"net/http"
	"net/http/httptest"
	"slices"
	"testing"

	"github.com/ackwrap/ackrun/internal/model"
)

func TestProviderModelDirectory(t *testing.T) {
	for _, tc := range []struct {
		status     int
		body, code string
	}{
		{200, `{"data":[{"id":"nova"},{"id":"atlas"},{"id":"nova"},{"id":""}],"has_more":true}`, ""},
		{200, `{"error":"invalid"}`, "AI_MODELS_FORMAT"},
		{401, "", "AI_MODELS_AUTH"},
		{404, "", "AI_MODELS_FORMAT"},
		{429, "", "AI_MODELS_LIMIT"},
		{504, "", "AI_MODELS_TIMEOUT"},
	} {
		upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if r.Method != http.MethodGet || r.URL.Path != "/v1/models" || r.Header.Get("Authorization") != "Bearer synthetic" {
				t.Error("unexpected directory request")
			}
			w.WriteHeader(tc.status)
			w.Write([]byte(tc.body))
		}))
		s := Server{lifetime: context.Background(), instance: "fixture", client: *upstream.Client()}
		s.plan.Store(&Plan{Entries: []Entry{{Provider: model.AIProvider{BaseURL: upstream.URL + "/v1", Protocol: "openai"}, Key: "synthetic"}}})
		result, code := s.Models(context.Background())
		upstream.Close()
		if code != tc.code {
			t.Errorf("status %d: got %q want %q", tc.status, code, tc.code)
		}
		if code == "" && (!result.More || result.Instance != "fixture" || !slices.Equal(result.IDs, []string{"atlas", "nova"})) {
			t.Error("unexpected directory")
		}
		if s.Status().Requests != 0 {
			t.Error("directory changed request counter")
		}
	}
}
