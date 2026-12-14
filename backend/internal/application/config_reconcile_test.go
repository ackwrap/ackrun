package application

import (
	"bytes"
	"encoding/json"
	"net/http/httptest"
	"os"
	"strings"
	"testing"
	"time"

	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/paths"
	"github.com/ackwrap/ackrun/internal/service"
)

func TestRuleWriteAutomaticallyPublishesThroughManagementAPI(t *testing.T) {
	p := paths.ForDataDir(t.TempDir())
	app, err := New(Options{Paths: p})
	if err != nil {
		t.Fatal(err)
	}
	defer app.Close()
	if err := app.store.SetInboundMode("mixed"); err != nil {
		t.Fatal(err)
	}
	if err := app.store.SetProxyMode("rule"); err != nil {
		t.Fatal(err)
	}
	request := func(method, path, body string, want int) []byte {
		t.Helper()
		req := httptest.NewRequest(method, "/api/v1"+path, strings.NewReader(body))
		req.Header.Set("Content-Type", "application/json")
		rec := httptest.NewRecorder()
		app.Handler().ServeHTTP(rec, req)
		if rec.Code != want {
			t.Fatalf("%s %s: status %d, want %d", method, path, rec.Code, want)
		}
		return rec.Body.Bytes()
	}
	request("PUT", "/settings/general", `{"device_protection_enabled":false}`, 409)
	request("POST", "/config/reconcile", `{"revision":"obsolete"}`, 409)
	request("POST", "/rules", `{"name":"Fixture domain","enabled":true,"rule_type":"domain_suffix","values":["fixture.example"],"outbound":"block"}`, 200)
	var state service.ConfigReconcileState
	deadline := time.Now().Add(10 * time.Second)
	for time.Now().Before(deadline) {
		if err := json.Unmarshal(request("GET", "/config/reconcile", "", 200), &state); err != nil {
			t.Fatal(err)
		}
		if state.Status == "succeeded" || state.Status == "failed" {
			break
		}
		time.Sleep(100 * time.Millisecond)
	}
	if state.Status != "failed" || state.Error != "missing_nodes" {
		t.Fatalf("unsafe initial state: %+v", state)
	}
	if _, err := os.Stat(p.AppliedCoreConfigPath()); !os.IsNotExist(err) {
		t.Fatal("published without a required node")
	}
	sub, err := app.store.CreateSubscription(&model.SubscriptionRequest{Name: "Fixture", URL: "manual://local"})
	if err != nil {
		t.Fatal(err)
	}
	if err := app.store.UpsertSubscriptionNodes(sub.ID, []model.ParsedNode{{
		UID: "fixture-a", Name: "Fixture A", Type: "socks", Server: "192.0.2.33", ServerPort: 1080,
		RawJSON: `{"type":"socks","server":"192.0.2.33","server_port":1080}`,
	}}); err != nil {
		t.Fatal(err)
	}
	state = service.ConfigReconcileState{}
	if err := json.Unmarshal(request("POST", "/config/reconcile", "{}", 200), &state); err != nil {
		t.Fatal(err)
	}
	if state.Status != "succeeded" || !state.Stopped {
		t.Fatalf("expected automatic publication while stopped: %+v", state)
	}
	selected, err := os.ReadFile(p.ConfigPath)
	if err != nil || !bytes.Contains(selected, []byte("fixture.example")) {
		t.Fatalf("initial selection missing rule: %v", err)
	}
	if _, err := os.Stat(p.AppliedCoreConfigPath()); err != nil {
		t.Fatal(err)
	}
}

func (f *embeddedBridgeFixture) approveRestart() {
	f.t.Helper()
	f.api("POST", "/core/reload-config", nil, bridgeAdminToken, 409)
	var review service.ConfigReconcileState
	if err := json.Unmarshal(f.api("GET", "/config/reconcile", nil, bridgeAdminToken, 200), &review); err != nil || review.Status != "confirmation_required" || review.Changes == nil || !review.Changes.Restart || review.Revision == "" {
		f.t.Fatal("structural reload did not request restart approval")
	}
	var applied service.ConfigReconcileState
	if err := json.Unmarshal(f.api("POST", "/config/reconcile", map[string]string{"revision": review.Revision}, bridgeAdminToken, 200), &applied); err != nil || applied.Status != "succeeded" || applied.Applied != "restart" {
		f.t.Errorf("approved restart did not complete: %v (%s)", err, applied.Status)
	}
}
