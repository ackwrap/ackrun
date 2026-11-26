package application

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"testing"
	"time"

	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/paths"
	"github.com/ackwrap/ackrun/internal/service"
)

const (
	bridgeAdminToken  = "embedded-bridge-fixture-admin"
	bridgeRuntimeAddr = "127.0.0.1:9097"
)

type embeddedBridgeFixture struct {
	t            *testing.T
	app          *Application
	paths        *paths.Paths
	runtimeToken string
	client       *http.Client
}

func newEmbeddedBridgeFixture(t *testing.T) *embeddedBridgeFixture {
	t.Helper()
	t.Setenv("ACKWRAP_DATA_DIR", t.TempDir())
	assertListenerReleased(t, bridgeRuntimeAddr)
	p := paths.Default()
	app, err := New(Options{Paths: p, APIToken: bridgeAdminToken})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		if err := app.Close(); err != nil {
			t.Error(err)
		}
	})
	runtimeToken, err := service.LoadOrCreateCoreAPIToken(p)
	if err != nil {
		t.Fatal(err)
	}
	return &embeddedBridgeFixture{
		t:            t,
		app:          app,
		paths:        p,
		runtimeToken: runtimeToken,
		client: &http.Client{
			Transport: &http.Transport{DisableKeepAlives: true},
			Timeout:   5 * time.Second,
		},
	}
}

func (f *embeddedBridgeFixture) config(options map[string]any) {
	f.t.Helper()
	if options["services"] == nil {
		options["services"] = []map[string]any{f.runtimeAPIConfig()}
	}
	data, err := json.Marshal(options)
	if err != nil {
		f.t.Fatal(err)
	}
	if err := os.WriteFile(f.paths.ConfigPath, data, 0600); err != nil {
		f.t.Fatal(err)
	}
}

func (f *embeddedBridgeFixture) runtimeAPIConfig() map[string]any {
	return map[string]any{
		"type": "api", "tag": "fixture-runtime", "listen": "127.0.0.1", "listen_port": 9097, "secret": f.runtimeToken,
	}
}

func (f *embeddedBridgeFixture) node(port int) model.Node {
	f.t.Helper()
	db := f.app.store
	subscription, err := db.CreateSubscription(&model.SubscriptionRequest{
		Name: "Fixture subscription", URL: "https://example.invalid/subscription",
	})
	if err != nil {
		f.t.Fatal(err)
	}
	raw, err := json.Marshal(map[string]any{"type": "http", "server": "127.0.0.1", "server_port": port})
	if err != nil {
		f.t.Fatal(err)
	}
	if err := db.ReplaceSubscriptionNodes(subscription.ID, []model.ParsedNode{{
		Name: "Fixture node", Type: "http", Server: "127.0.0.1", ServerPort: port,
		RawJSON: string(raw),
	}}); err != nil {
		f.t.Fatal(err)
	}
	nodes, err := db.ListEnabledNodes()
	if err != nil || len(nodes) != 1 {
		f.t.Fatalf("fixture nodes: got %d, error: %v", len(nodes), err)
	}
	return nodes[0]
}

func (f *embeddedBridgeFixture) api(method, path string, data any, token string, status int) []byte {
	f.t.Helper()
	return f.apiWithContext(f.t.Context(), method, path, data, token, status)
}

func (f *embeddedBridgeFixture) apiWithContext(ctx context.Context, method, path string, data any, token string, status int) []byte {
	f.t.Helper()
	var body []byte
	if data != nil {
		var err error
		body, err = json.Marshal(data)
		if err != nil {
			f.t.Fatal(err)
		}
	}
	req := httptest.NewRequestWithContext(ctx, method, "/api/v1"+path, bytes.NewReader(body))
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	req.Header.Set("Content-Type", "application/json")
	rec := httptest.NewRecorder()
	f.app.Handler().ServeHTTP(rec, req)
	if rec.Code != status {
		f.t.Fatalf("%s %s returned %d, want %d: %s", method, path, rec.Code, status, rec.Body)
	}
	return rec.Body.Bytes()
}

func (f *embeddedBridgeFixture) core(method, endpoint, token string, status int) []byte {
	f.t.Helper()
	req, err := http.NewRequestWithContext(f.t.Context(), method, endpoint, nil)
	if err != nil {
		f.t.Fatal(err)
	}
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	resp, err := f.client.Do(req)
	if err != nil {
		f.t.Fatal(err)
	}
	defer resp.Body.Close()
	data, err := io.ReadAll(resp.Body)
	if err != nil || resp.StatusCode != status {
		f.t.Fatalf("%s %s returned %d, want %d (read error: %v): %s", method, endpoint, resp.StatusCode, status, err, data)
	}
	return data
}
