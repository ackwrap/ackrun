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

func TestAIUsageAccountingByProtocol(t *testing.T) {
	e := Entry{Provider: model.AIProvider{InputPrice: 2, OutputPrice: 4, CacheReadPrice: 1, CacheWritePrice: 3, PriceUpdatedAt: 2}}
	for _, tc := range []struct {
		raw             string
		write, rawInput int64
	}{
		{`{"usage":{"prompt_tokens":100,"completion_tokens":20,"prompt_tokens_details":{"cached_tokens":30,"cache_write_tokens":10}}}`, 10, 100},
		{`{"response":{"usage":{"input_tokens":100,"output_tokens":20,"input_tokens_details":{"cached_tokens":30,"cache_write_tokens":10}}}}`, 10, 100},
		{`{"usage":{"input_tokens":60,"output_tokens":20,"cache_read_input_tokens":30,"cache_creation_input_tokens":10}}`, 10, 60},
		{`{"usageMetadata":{"promptTokenCount":90,"candidatesTokenCount":15,"thoughtsTokenCount":5,"cachedContentTokenCount":30}}`, 0, 90},
	} {
		for _, stream := range []bool{true, false} {
			var m meter
			if stream {
				data := "data: " + tc.raw + "\n\n"
				m.Write([]byte(data[:8]))
				m.Write([]byte(data[8:] + data))
			} else {
				m.feed([]byte(tc.raw), false)
			}
			m.finish()
			var rec model.AIRequest
			billUsage(e, nil, m.stats(), &rec)
			if !m.reported || !rec.Priced || rec.Input != 60 || rec.Output != 20 || rec.CacheRead != 30 || rec.CacheWrite != tc.write || rec.Billing.ReportedInput != tc.rawInput || rec.Cost != float64(230+3*tc.write)/1e6 || *rec.Billing.CacheSavings != 30.0/1e6 {
				t.Fatal("cache or usage double counted")
			}
		}
	}
}

func TestAIRatesDistinguishFreeAndUnknown(t *testing.T) {
	var empty meter
	empty.feed([]byte(`{"usage":{},"usageMetadata":{}}`), false)
	empty.finish()
	if empty.reported {
		t.Fatal("empty usage reported as free")
	}
	entry := Entry{Provider: model.AIProvider{InputPrice: 1, OutputPrice: 5}}
	s := usageStats{input: 20, output: 30, cacheRead: 10, reported: true}
	var rec model.AIRequest
	billUsage(entry, nil, s, &rec)
	if rec.Priced || rec.Billing.Rates.CacheRead != nil {
		t.Fatal("unknown cache price billed as zero")
	}
	spec := model.AIModelSpec{PriceFields: []string{"input", "output", "cache_read"}, PriceUpdatedAt: 123}
	billUsage(entry, &spec, s, &rec)
	if !rec.Priced || rec.Cost != 0 || rec.Billing.EffectiveAt != 123 || rec.Billing.Rates.Input == nil || *rec.Billing.Rates.Input != 0 {
		t.Fatal("free model did not override provider")
	}
}

func TestAIAccountSwitchDuringRequest(t *testing.T) {
	pool := &AccountPool{}
	pool.Replace([]Account{{ID: "first", Name: "First", Key: "fixture-first"}})
	plan := &Plan{Entries: []Entry{{
		Accounts: pool,
		Provider: model.AIProvider{
			ID: "p", Name: "Provider", Protocol: "openai", BaseURL: "https://fixture.invalid/v1",
			InputPrice: 2, OutputPrice: 4, CacheReadPrice: 1,
		},
	}}}
	ctx, cancel := context.WithTimeout(t.Context(), 5*time.Second)
	defer cancel()
	started, release := make(chan struct{}, 1), make(chan struct{})
	records := make(chan model.AIRequest, 3)
	s := &Server{lifetime: ctx, record: func(r model.AIRequest) { records <- r }}
	s.client.Transport = scriptedTransport(func(r *http.Request) (*http.Response, error) {
		defer r.Body.Close()
		kind := "application/json"
		var body string
		switch r.Header.Get("Authorization") {
		case "Bearer fixture-first":
			started <- struct{}{}
			select {
			case <-release:
			case <-ctx.Done():
				return nil, ctx.Err()
			}
			kind = "text/event-stream"
			body = `data: {"id":"c1","model":"m","choices":[{"index":0,"delta":{"role":"assistant","content":"ok"},"finish_reason":null}]}

data: {"id":"c1","model":"m","choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}

data: {"id":"c1","model":"m","choices":[],"usage":{"prompt_tokens":12,"completion_tokens":6,"prompt_tokens_details":{"cached_tokens":4}}}

data: [DONE]

`
		case "Bearer fixture-second":
			body = `{"id":"c2","model":"m","choices":[{"index":0,"message":{"role":"assistant","content":"ok"},"finish_reason":"stop"}],"usage":{"prompt_tokens":10,"completion_tokens":1}}`
		default:
			t.Error("unexpected upstream identity")
		}
		return &http.Response{StatusCode: http.StatusOK, Header: http.Header{"Content-Type": {kind}}, Body: io.NopCloser(strings.NewReader(body))}, nil
	})
	send := func(path, body string) *httptest.ResponseRecorder {
		w := httptest.NewRecorder()
		s.forward(w, httptest.NewRequestWithContext(ctx, "POST", path, strings.NewReader(body)), plan, false)
		return w
	}
	next := func() model.AIRequest {
		t.Helper()
		select {
		case rec := <-records:
			return rec
		default:
			t.Fatal("missing request record")
			return model.AIRequest{}
		}
	}

	done := make(chan *httptest.ResponseRecorder, 1)
	go func() {
		done <- send("/v1/messages", `{"model":"m","stream":true,"messages":[{"role":"user","content":"hi"}]}`)
	}()
	select {
	case <-started:
	case <-ctx.Done():
		t.Fatal("first request never reached transport")
	}
	pool.Replace([]Account{{ID: "expired", ExpiresAt: 1}, {ID: "second", Name: "Second", Key: "fixture-second"}})
	const chat = `{"model":"m","messages":[{"role":"user","content":"hi"}]}`
	if w := send("/v1/chat/completions", chat); w.Code != http.StatusOK {
		t.Fatalf("second request returned %d", w.Code)
	}
	if rec := next(); rec.AccountID != "second" || rec.AccountName != "Second" || !rec.Priced || rec.Cost != 24.0/1e6 {
		t.Fatal("new request did not use the new active account and its own usage")
	}
	pool.Replace(nil)
	if w := send("/v1/chat/completions", chat); w.Code != http.StatusServiceUnavailable {
		t.Fatalf("empty pool returned %d", w.Code)
	}
	if rec := next(); rec.AccountID != "" || rec.Metered || rec.FailoverReason != "account_unavailable" {
		t.Fatal("request with no active account was attributed or billed")
	}
	close(release)
	w := <-done
	if w.Code != http.StatusOK || !strings.Contains(w.Body.String(), "message_stop") {
		t.Fatal("first translated stream failed to finish")
	}
	if rec := next(); rec.AccountID != "first" || rec.AccountName != "First" || !rec.Priced || rec.Input != 8 || rec.CacheRead != 4 || rec.Cost != 44.0/1e6 {
		t.Fatal("in-flight request lost its account or upstream cache usage")
	}
}

func TestOpenRouterQuotaWindows(t *testing.T) {
	var q model.AIProviderQuota
	if !readOpenRouterQuota([]byte(`{"data":{"limit":null,"limit_remaining":null}}`), &q) || len(q.Windows) != 0 {
		t.Fatal("unknown limit converted to zero")
	}
	if !readOpenRouterQuota([]byte(`{"data":{"expires_at":"2031-01-01T00:00:00Z","effective_budget":{"limit_usd":5,"remaining_usd":0,"resets_at":"2030-01-01T00:00:00Z"},"free_model_daily_requests":{"limit":10,"remaining":8}}}`), &q) {
		t.Fatal("quota parse failed")
	}
	if len(q.Windows) != 2 || q.Windows[0].UsedPercent != 100 || q.Windows[0].ResetsAt != time.Date(2030, 1, 1, 0, 0, 0, 0, time.UTC).UnixMilli() || q.ExpiresAt <= q.Windows[0].ResetsAt {
		t.Fatal("missing reset or expiration")
	}
}
