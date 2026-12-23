//go:build with_ai

package gateway

import (
	"context"
	"crypto/rand"
	"crypto/rsa"
	"crypto/x509"
	"encoding/json"
	"encoding/pem"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/ackwrap/ackrun/internal/model"
)

func TestFailoverPreflightDropsPreviousTrace(t *testing.T) {
	for _, preflight := range []string{"incompatible", "auth"} {
		t.Run(preflight, func(t *testing.T) {
			var rec model.AIRequest
			s := &Server{lifetime: t.Context(), record: func(r model.AIRequest) { rec = r }}
			calls := 0
			s.client.Transport = scriptedTransport(func(r *http.Request) (*http.Response, error) {
				calls++
				NetworkTrace(r.Context()).Node = "previous"
				return &http.Response{StatusCode: 429, Body: http.NoBody}, nil
			})
			p := &Plan{Entries: []Entry{
				{Provider: model.AIProvider{ID: "a", Name: "A", Protocol: "openai", BaseURL: "https://a.invalid"}, AccountID: "first", Model: "first"},
				{Provider: model.AIProvider{ID: "b", Name: "B", Protocol: "anthropic", BaseURL: "https://b.invalid"}, Model: "second"},
			}}
			want := 422
			if preflight == "auth" {
				p.Entries[1].Provider.Protocol = "openai"
				p.Entries[1].AccountKind = AccountKindGCPServiceAccount
				want = 401
			}
			w := httptest.NewRecorder()
			s.forward(w, httptest.NewRequest("POST", "/v1/responses", strings.NewReader(`{"model":"m","input":"hi","tools":[{"type":"web_search_preview"}]}`)), p, false)
			if calls != 1 || w.Code != want || rec.Provider != "B" || rec.AccountID != "" || rec.Attempts != 2 || (rec.Network != nil && rec.Network.Node != "") {
				t.Fatalf("calls=%d status=%d provider=%s attempts=%d stale=%t", calls, w.Code, rec.Provider, rec.Attempts, rec.Network != nil && rec.Network.Node != "")
			}
		})
	}
}

func TestClassifierUsesCloudAuthorization(t *testing.T) {
	var rec model.AIRequest
	s := &Server{lifetime: t.Context(), record: func(r model.AIRequest) { rec = r }}
	e := Entry{
		Provider:    model.AIProvider{Name: "cloud", Protocol: "anthropic", BaseURL: "https://bedrock-runtime.us-east-1.amazonaws.com"},
		AccountKind: AccountKindAWSSigV4, Model: "model-1",
		Key: `{"access_key_id":"example","secret_access_key":"example","region":"us-east-1"}`,
		Transport: scriptedTransport(func(r *http.Request) (*http.Response, error) {
			NetworkTrace(r.Context()).Mode = "test"
			var doc map[string]any
			if r.URL.Path != "/model/model-1/invoke" || !strings.HasPrefix(r.Header.Get("Authorization"), "AWS4-HMAC-SHA256 ") ||
				r.Header.Get("X-Api-Key") != "" || json.NewDecoder(r.Body).Decode(&doc) != nil || doc["model"] != nil || doc["anthropic_version"] == nil {
				t.Fatal("classifier did not use the adapted cloud request")
			}
			return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(`{"content":[{"type":"text","text":"coding"}]}`))}, nil
		}),
	}
	intent, err := s.callIntentClassifierLLM(t.Context(), e, "test", authResult{})
	if err != nil || intent != "coding" || rec.Status != 200 || rec.Network == nil || rec.Network.Mode != "test" {
		t.Fatalf("intent=%s status=%d", intent, rec.Status)
	}
}

func TestCloudAuthNetworkFailures(t *testing.T) {
	priv, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		t.Fatal(err)
	}
	raw, _ := json.Marshal(gcpServiceAccountCred{
		ClientEmail: "test@example.invalid", TokenURI: "https://auth.invalid/token",
		PrivateKey: string(pem.EncodeToMemory(&pem.Block{Type: "RSA PRIVATE KEY", Bytes: x509.MarshalPKCS1PrivateKey(priv)})),
	})
	for _, tc := range []struct {
		err    error
		code   string
		status int
	}{
		{ErrExitUnavailable, "AI_EXIT_UNAVAILABLE", 502},
		{context.DeadlineExceeded, "AI_NETWORK_TIMEOUT", 502},
		{io.ErrUnexpectedEOF, "AI_NETWORK_FAILED", 502},
		{context.Canceled, "AI_NETWORK_CANCELLED", 499},
	} {
		t.Run(tc.code, func(t *testing.T) {
			var rec model.AIRequest
			s := &Server{lifetime: t.Context(), record: func(r model.AIRequest) { rec = r }}
			e := Entry{
				Provider:    model.AIProvider{ID: "offline-auth", Name: "test", Protocol: "gemini", BaseURL: "https://service.invalid"},
				AccountKind: AccountKindGCPServiceAccount, Model: "test", Key: string(raw),
				Transport: scriptedTransport(func(r *http.Request) (*http.Response, error) {
					if r.URL.Hostname() != "auth.invalid" {
						t.Fatal("request sent after failed authentication")
					}
					if trace := NetworkTrace(r.Context()); trace != nil {
						trace.Mode = "node"
					}
					return nil, tc.err
				}),
			}
			check := func() {
				t.Helper()
				if rec.Status != tc.status || rec.Network == nil || rec.Network.Mode != "node" || rec.Network.Error != tc.code {
					t.Fatalf("wrong authentication result: status=%d", rec.Status)
				}
			}
			_, _ = s.callIntentClassifierLLM(t.Context(), e, "test", authResult{})
			check()
			rec = model.AIRequest{}
			w := httptest.NewRecorder()
			s.sendAttempt(w, httptest.NewRequest("POST", "/", nil), e, "/generate", nil, &rec)
			check()
			if result := ProbeProvider(t.Context(), e); result.Code != tc.code {
				t.Errorf("probe: %s", result.Code)
			}
			if status, code := WarmupEntry(t.Context(), e, "test"); status != 0 || code != tc.code {
				t.Errorf("warmup: %d %s", status, code)
			}
		})
	}
}

func TestResponsesStreamTermination(t *testing.T) {
	const delta = "data: {\"type\":\"response.output_text.delta\",\"delta\":\"hi\"}\n\n"
	for _, tc := range []struct{ name, tail, finish string }{
		{"completed", "event: response.completed\r\ndata: {\"response\":{}}\r\n\r\n", "stop"},
		{"incomplete", "data: {\"type\":\"response.incomplete\"}", "length"},
		{"filtered", "data: {\"type\":\"response.incomplete\",\"response\":{\"incomplete_details\":{\"reason\":\"content_filter\"}}}", "content_filter"},
		{"failed", "data: {\"type\":\"response.failed\",\"message\":\"private\"}\n\n", ""},
		{"status", "data: {\"type\":\"response.completed\",\"response\":{\"status\":\"failed\"}}\n\n", ""},
		{"error", "event: error\ndata: {\"message\":\"private\"}\n\n", ""},
		{"malformed", "data: {bad\n\ndata: {\"type\":\"response.completed\"}\n\n", ""},
		{"truncated", "", ""},
		{"premature done", "data: [DONE]\n\n", ""},
	} {
		t.Run(tc.name, func(t *testing.T) {
			w := httptest.NewRecorder()
			err := streamResponsesToChat(w, strings.NewReader(delta+tc.tail), "model", nil)
			out := w.Body.String()
			if tc.finish == "" {
				if err == nil || strings.Contains(out, "[DONE]") || strings.Contains(out+err.Error(), "private") {
					t.Fatal("invalid stream completed successfully or leaked upstream error")
				}
			} else if err != nil || strings.Count(out, "[DONE]") != 1 || !strings.Contains(out, `"finish_reason":"`+tc.finish+`"`) {
				t.Errorf("missing terminal chunk: %v", err)
			}
		})
	}
}

func TestResponsesPipelineAbortsAndJoins(t *testing.T) {
	for _, mode := range []translateMode{translateChatToResponses, translateMessagesToResponses, translateGeminiToResponses} {
		for _, started := range []bool{false, true} {
			stream := "data: {\"type\":\"response.failed\"}\n\n"
			if started {
				stream = "data: {\"type\":\"response.output_text.delta\",\"delta\":\"x\"}\n\n" + stream
			}
			w := httptest.NewRecorder()
			rec := &model.AIRequest{}
			resp := &http.Response{Header: http.Header{"Content-Type": {"text/event-stream"}}, Body: io.NopCloser(strings.NewReader(stream))}
			func() {
				defer func() {
					if p := recover(); p != nil && p != http.ErrAbortHandler {
						panic(p)
					}
				}()
				(&Server{}).writeTranslatedResponse(t.Context(), w, resp, 200, mode, Entry{}, nil, time.Now(), rec)
			}()
			if rec.Status != 502 || (!started && w.Code != 502) || strings.Contains(w.Body.String(), "[DONE]") || strings.Contains(w.Body.String(), "message_stop") {
				t.Fatalf("mode=%d started=%t status=%d wire=%d", mode, started, rec.Status, w.Code)
			}
		}
	}
	for _, blockedRead := range []bool{true, false} {
		pr, pw := io.Pipe()
		done := make(chan error, 1)
		go func() {
			done <- viaResponsesChat(pr, func() { _ = pr.Close() }, "test", func(r io.Reader) error {
				if blockedRead {
					_, _ = newSSEReader(r).next()
				} else {
					_, _ = io.ReadFull(r, make([]byte, 1))
				}
				return context.Canceled
			})
		}()
		// Leave the upstream open. The producer must be released both
		// during a partial pipe write and while waiting for a new event.
		_, _ = io.WriteString(pw, "data: {\"type\":\"response.output_text.delta\",\"delta\":\"hi\"}\n\n")
		select {
		case err := <-done:
			if !errors.Is(err, context.Canceled) {
				t.Fatal("downstream error lost")
			}
		case <-time.After(2 * time.Second):
			t.Fatal("producer did not exit")
		}
		_ = pw.Close()
	}
}
