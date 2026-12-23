//go:build with_ai

package api

import (
	"bytes"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"path/filepath"
	"strings"
	"testing"

	"github.com/ackwrap/ackrun/internal/handler"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/paths"
	"github.com/ackwrap/ackrun/internal/service"
	"github.com/ackwrap/ackrun/internal/store"
	"github.com/gin-gonic/gin"
)

type accountExchangeFixture struct {
	challenge          string
	exchanges, queries int
	onQuery            func()
}

func (f *accountExchangeFixture) RoundTrip(r *http.Request) (*http.Response, error) {
	if r.Body != nil {
		defer r.Body.Close()
	}
	result := func(status int, data string) *http.Response {
		return &http.Response{Request: r, StatusCode: status, Header: make(http.Header), Body: io.NopCloser(strings.NewReader(data))}
	}
	switch r.Method + " " + r.URL.String() {
	case "GET https://1.1.1.1/cdn-cgi/trace":
		if len(r.Header.Values("Authorization")) != 0 || r.Header.Get("Proxy-Authorization") != "" {
			return nil, errors.New("unexpected authorization")
		}
		return result(200, "ip=192.0.2.9\nloc=XX\n"), nil
	case "POST https://openrouter.ai/api/v1/auth/keys":
		f.exchanges++
		var in map[string]string
		if r.Body == nil || json.NewDecoder(r.Body).Decode(&in) != nil || in["code_challenge_method"] != "S256" || len(in["code_verifier"]) < 43 {
			return nil, errors.New("invalid exchange request")
		}
		digest := sha256.Sum256([]byte(in["code_verifier"]))
		if base64.RawURLEncoding.EncodeToString(digest[:]) != f.challenge {
			return nil, errors.New("challenge mismatch")
		}
		if in["code"] != "fixture-approved" {
			return result(400, `{"error":"fixture-private-message"}`), nil
		}
		return result(200, `{"key":"fixture-stored-value"}`), nil
	case "GET https://openrouter.ai/api/v1/key":
		f.queries++
		if f.onQuery != nil {
			f.onQuery()
		}
		if r.Header.Get("Authorization") != "Bearer fixture-stored-value" {
			return result(401, ""), nil
		}
		return result(200, `{"data":{"limit":20,"limit_remaining":5,"expires_at":"2099-12-31T00:00:00Z"}}`), nil
	default:
		return nil, errors.New("unexpected provider request")
	}
}

func TestAIAccountAuthorizationAndQuotaAPI(t *testing.T) {
	// This test is sequential. No HTTP client in the test process can reach an
	// upstream through the default transport while the fixture is installed.
	fixture := &accountExchangeFixture{}
	original := http.DefaultTransport
	http.DefaultTransport = fixture
	t.Cleanup(func() { http.DefaultTransport = original })
	dir := t.TempDir()
	db, err := store.Open(filepath.Join(dir, "fixture.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	var svc service.AIGateway
	svc.Configure(db, &paths.Paths{DataDir: dir})
	svc.ConfigureNetwork(nil, fixture)
	defer svc.Close()
	h := handler.AIHandler{Gateway: &svc}
	routes := gin.New()
	routes.POST("/accounts/authorize", requireLocalAI, h.Authorize)
	routes.POST("/workspace", requireLocalAI, h.Edit)
	routes.POST("/preview", requireLocalAI, h.Preview)
	routes.GET("/quotas", requireLocalAI, h.Quotas)
	routes.GET("/status", requireLocalAI, h.Status)
	routes.POST("/history", requireLocalAI, h.History)
	call := func(path string, body any, status int, out any) {
		t.Helper()
		method := http.MethodGet
		if body != nil {
			method = http.MethodPost
		}
		raw, err := json.Marshal(body)
		if err != nil {
			t.Fatal(err)
		}
		req := httptest.NewRequest(method, "http://127.0.0.1"+path, bytes.NewReader(raw))
		req.RemoteAddr = "127.0.0.1:12345"
		req.Header.Set("Content-Type", "application/json")
		rec := httptest.NewRecorder()
		routes.ServeHTTP(rec, req)
		if rec.Code != status || rec.Header().Get("Cache-Control") != "no-store" {
			t.Fatalf("%s returned %d or missing no-store", path, rec.Code)
		}
		for _, private := range []string{"fixture-stored-value", "fixture-replacement", "fixture-approved", "fixture-private-message", "code_verifier"} {
			if strings.Contains(rec.Body.String(), private) {
				t.Fatal("management response disclosed private data")
			}
		}
		if err := json.Unmarshal(rec.Body.Bytes(), out); err != nil {
			t.Fatal(err)
		}
	}
	var resourceStatus model.AIStatus
	call("/workspace", map[string]any{"action": "resource_save", "resource": map[string]any{"name": "api-sample", "kind": "instruction", "body": "fixture-private-message"}}, 200, &resourceStatus)
	var catalog struct {
		Resources []model.AIResourceInfo `json:"resources"`
	}
	call("/preview", map[string]any{"action": "resource_list"}, 200, &catalog)
	if len(catalog.Resources) != 1 || catalog.Resources[0].Name != "api-sample" {
		t.Fatal("invalid library index")
	}
	var resourceFailure map[string]any
	call("/workspace", map[string]any{"action": "resource_remove", "resource": map[string]any{"id": catalog.Resources[0].ID, "revision": 55}}, 409, &resourceFailure)
	if resourceFailure["error"].(map[string]any)["code"] != "AI_RESOURCE_CHANGED" {
		t.Fatal("missing conflict code")
	}
	call("/workspace", map[string]any{"action": "resource_remove", "resource": catalog.Resources[0]}, 200, &resourceStatus)
	var history model.AIHistory
	call("/history", map[string]any{"view": "sessions"}, 200, &history)
	if history.Sessions == nil || history.Sessions.Total != 0 {
		t.Fatal("missing empty session report")
	}
	for _, filter := range []map[string]any{{"view": "other"}, {"view": "sessions", "before_id": 1, "before_time": 1}, {"view": "sessions", "client": strings.Repeat("x", 130)}, {"snapshot_id": -1}} {
		var fail model.ErrorResponse
		call("/history", filter, 400, &fail)
		if fail.Error.Code != "AI_INVALID" {
			t.Fatal("bad history filter accepted")
		}
	}
	var options map[string]any
	var probe map[string]any
	call("/preview", model.AIEdit{Action: "network_probe"}, 200, &probe)
	if probe["ok"] != true || probe["ip"] != "192.0.2.9" || probe["network"].(map[string]any)["actual"] != "direct" {
		t.Fatal("network probe did not use fixture transport")
	}
	call("/preview", model.AIEdit{Action: "network_options"}, 200, &options)
	if options["running"] != false || options["mixed"] != false {
		t.Fatal("unavailable core advertised")
	}
	var blocked model.ErrorResponse
	call("/workspace", model.AIEdit{Action: "network_exit", NetworkExit: model.AIExit{Mode: "mixed"}}, 409, &blocked)
	if blocked.Error.Code != "AI_MIXED_REQUIRED" {
		t.Fatal("Mixed must be enabled")
	}
	call("/workspace", model.AIEdit{Action: "network_exit", NetworkExit: model.AIExit{Mode: "node", NodeUID: "fixture-node"}}, 503, &blocked)
	if blocked.Error.Code != "AI_EXIT_UNAVAILABLE" {
		t.Fatal("unavailable node accepted")
	}
	var state model.AIStatus
	call("/workspace", model.AIEdit{Action: "provider", Provider: model.AIProvider{Name: "Fixture", Protocol: "openai", BaseURL: "https://openrouter.ai/api/v1", Enabled: true}}, 200, &state)
	id := state.Workspace.Providers[0].ID
	var flow map[string]string
	call("/accounts/authorize", model.AIAuthorization{Action: "begin", ProviderID: id, Name: "Primary"}, 200, &flow)
	link, err := url.Parse(flow["url"])
	if err != nil || link.Host != "openrouter.ai" || link.Query().Get("code_challenge_method") != "S256" || link.Query().Has("callback_url") {
		t.Fatal("invalid manual authorization link")
	}
	fixture.challenge = link.Query().Get("code_challenge")
	complete := model.AIAuthorization{Action: "complete", FlowID: flow["flow_id"], Code: "fixture-invalid"}
	var failure model.ErrorResponse
	// Simulate reopening with a saved policy while the core is stopped.
	stale := state.Workspace.Settings
	stale.NetworkExit = model.AIExit{Mode: "mixed"}
	if err := db.SaveAISettings(stale); err != nil {
		t.Fatal(err)
	}
	call("/status", nil, 200, &state)
	call("/accounts/authorize", complete, 503, &failure)
	if failure.Error.Code != "AI_EXIT_UNAVAILABLE" || fixture.exchanges != 0 {
		t.Fatal("exchange used a direct fallback")
	}
	call("/workspace", model.AIEdit{Action: "network_exit", NetworkExit: model.AIExit{Mode: "direct"}}, 200, &state)
	call("/accounts/authorize", complete, 502, &failure)
	if failure.Error.Code != "AI_AUTH_FAILED" || svc.Status().Workspace.Providers[0].HasKey {
		t.Fatal("failed authorization changed account")
	}
	complete.Code = "fixture-approved"
	var result map[string]bool
	call("/accounts/authorize", complete, 200, &result)
	if !result["saved"] {
		t.Fatal("missing confirmation")
	}
	call("/accounts/authorize", complete, 409, &failure)
	if failure.Error.Code != "AI_AUTH_EXPIRED" || fixture.exchanges != 2 {
		t.Fatal("used challenge was accepted")
	}
	if err := db.SaveAISettings(stale); err != nil {
		t.Fatal(err)
	}
	var deniedQuota model.AIQuotas
	call("/quotas", nil, 200, &deniedQuota)
	if len(deniedQuota.Providers) != 1 || deniedQuota.Providers[0].Error != "AI_EXIT_UNAVAILABLE" || fixture.queries != 0 {
		t.Fatal("quota used a direct fallback")
	}
	call("/workspace", model.AIEdit{Action: "network_exit", ID: id, NetworkExit: model.AIExit{Mode: "direct"}}, 200, &state)
	var quotas model.AIQuotas
	call("/quotas", nil, 200, &quotas)
	call("/status", nil, 200, &state)
	if len(quotas.Providers) != 1 || len(state.Workspace.Providers[0].Accounts) != 1 {
		t.Fatal("account not saved")
	}
	q := quotas.Providers[0]
	account := state.Workspace.Providers[0].Accounts[0]
	if account.Kind != "openrouter_oauth" || account.Name != "Primary" || q.AccountID != account.ID || q.AccountRevision != account.Revision || q.ExpiresAt == 0 || q.ExpiresAt != account.ExpiresAt || len(q.Windows) != 1 || q.Windows[0].UsedPercent != 75 {
		t.Fatal("account quota and provider metadata disagree")
	}
	account.Enabled = false
	call("/workspace", model.AIEdit{Action: "account_save", ID: id, Account: account}, 200, &state)
	var disabled model.AIQuotas
	call("/quotas", nil, 200, &disabled)
	if len(disabled.Providers) != 1 || disabled.Providers[0].Error != "AI_ACCOUNT_DISABLED" || fixture.queries != 1 {
		t.Fatal("disabled account queried")
	}

	// Replace the second account's key after the quota request has left the
	// service, but before the old key's quota and expiration arrive.
	edit := model.AIEdit{Action: "account_save", ID: id, Account: model.AIAccount{Name: "Secondary"}, APIKey: "fixture-stored-value"}
	call("/workspace", edit, 200, &state)
	edit.Account = state.Workspace.Providers[0].Accounts[1]
	edit.APIKey = "fixture-replacement"
	fixture.onQuery = func() {
		if code := svc.Edit(edit); code != "" {
			t.Errorf("account update during quota request failed: %s", code)
		}
	}
	var changed model.AIQuotas
	call("/quotas", nil, 200, &changed)
	var after model.AIStatus
	call("/status", nil, 200, &after)
	current := after.Workspace.Providers[0].Accounts[1]
	if current.Revision != edit.Account.Revision+1 || current.ExpiresAt != 0 {
		t.Fatal("old expiry persisted after changing the key")
	}
	if len(changed.Providers) != 2 || fixture.queries != 2 {
		t.Fatal("unexpected quota requests after changing the key")
	}
	row := changed.Providers[1]
	if row.Error != "AI_ACCOUNT_CHANGED" || len(row.Windows) != 0 || row.ExpiresAt != 0 || row.AccountRevision != current.Revision {
		t.Fatal("old quota returned after changing the key")
	}
}
