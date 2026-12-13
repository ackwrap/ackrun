//go:build linux || windows || darwin || android || ios

package application

import (
	"bytes"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/ackwrap/ackrun/internal/acktier"
	"github.com/ackwrap/ackrun/internal/paths"
	"github.com/ackwrap/ackrun/internal/service"
	"github.com/gorilla/websocket"
)

func TestAckTierP2PManagement(t *testing.T) {
	app := testApplication(t)
	defer app.Close()
	p := paths.Default()
	if err := os.WriteFile(p.AckTierP2PStatePath(), []byte(`{"decentralized":{"enabled":true}}`), 0600); err != nil {
		t.Fatal(err)
	}
	for _, tc := range []struct {
		method, path, body string
		remote             bool
		want               int
	}{
		{"POST", "recovery/export", `{"passphrase":"fixture-secret"}`, true, 403},
		{"POST", "recovery/export", `{"passphrase":"fixture-secret"}`, false, 403},
		{"POST", "recovery/import", `{"recovery":"fixture-secret","passphrase":"test"}`, false, 400},
		{"POST", "recovery/import", `{"recovery":{"version":1},"passphrase":"fixture-secret"}`, false, 409},
		{"POST", "init", `null`, false, 400},
		{"POST", "init", `{} {}`, false, 400},
		{"POST", "init", `{"hostname":"node","autoIpv6":true}`, false, 409},
		{"POST", "join", `{"invite":"fixture-secret"}`, false, 400},
		{"POST", "invite", `{"ttlSeconds":-1}`, false, 400},
		{"POST", "invite", `{"ttlSeconds":900}`, false, 403},
		{"GET", "policy", ``, true, 403},
		{"GET", "policy", ``, false, 403},
		{"PUT", "policy", `{"policy":{},"networkId":"net","expectedVersion":"1"}`, false, 400},
		{"PUT", "policy", `{"policy":{"acls":[]},"networkId":"","expectedVersion":"1"}`, false, 400},
		{"PUT", "policy", `{"policy":{"acls":[]},"networkId":"net","expectedVersion":"0"}`, false, 400},
		{"PUT", "policy", `{"policy":{"acls":[]},"networkId":"net","expectedVersion":"1"}`, false, 403},
		{"POST", "approve", `{"nodeKey":"bad"}`, false, 400},
		{"POST", "revoke", `{"nodeKey":"bad"}`, false, 400},
		{"DELETE", "enrollment", `{"confirm":true}`, true, 403},
		{"DELETE", "enrollment", `{"confirm":false}`, false, 400},
		{"DELETE", "enrollment", `{"confirm":true}`, false, 200},
		{"POST", "resume", ``, false, 502},
	} {
		req := httptest.NewRequest(tc.method, "http://127.0.0.1/api/v1/acktier/p2p/"+tc.path, strings.NewReader(tc.body))
		req.Header.Set("Content-Type", "application/json")
		if !tc.remote {
			req.RemoteAddr = "127.0.0.1:12345"
		}
		rec := httptest.NewRecorder()
		app.Handler().ServeHTTP(rec, req)
		if rec.Code != tc.want || rec.Header().Get("Cache-Control") != "no-store" || strings.Contains(rec.Body.String(), "fixture-secret") {
			t.Fatalf("%s %s (remote=%t): unsafe response or status %d, want %d", tc.method, tc.path, tc.remote, rec.Code, tc.want)
		}
	}
}

func testP2PRendezvous(t *testing.T) string {
	t.Helper()
	upgrader := websocket.Upgrader{Subprotocols: []string{"mqtt"}}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		conn, err := upgrader.Upgrade(w, r, nil)
		if err != nil {
			return
		}
		defer conn.Close()
		for {
			_, frame, err := conn.ReadMessage()
			if err != nil || len(frame) < 2 {
				return
			}
			switch frame[0] >> 4 {
			case 1:
				err = conn.WriteMessage(websocket.BinaryMessage, []byte{0x20, 2, 0, 0})
			case 8:
				i := 2
				for frame[i-1]&0x80 != 0 {
					i++
				}
				ack := []byte{0x90, 2, frame[i], frame[i+1]}
				for i += 2; i < len(frame); {
					i += 3 + int(frame[i])*256 + int(frame[i+1])
					ack = append(ack, 0)
					ack[1]++
				}
				err = conn.WriteMessage(websocket.BinaryMessage, ack)
			case 12:
				err = conn.WriteMessage(websocket.BinaryMessage, []byte{0xd0, 0})
			}
			if err != nil {
				return
			}
		}
	}))
	t.Cleanup(srv.Close)
	return "ws" + strings.TrimPrefix(srv.URL, "http") + "/mqtt"
}

func TestAckTierP2PPolicyAdminReadPublishAndConflict(t *testing.T) {
	relay := testP2PRendezvous(t)
	dir := filepath.Join(t.TempDir(), "p2p-policy")
	app, err := New(Options{Paths: paths.ForDataDir(dir)})
	if err != nil {
		t.Fatal(err)
	}
	defer app.Close()

	call := func(method, path, body string) *httptest.ResponseRecorder {
		t.Helper()
		req := httptest.NewRequest(method, "http://127.0.0.1/api/v1/acktier/p2p/"+path, strings.NewReader(body))
		req.RemoteAddr = "127.0.0.1:12345"
		req.Header.Set("Content-Type", "application/json")
		rec := httptest.NewRecorder()
		app.Handler().ServeHTTP(rec, req)
		return rec
	}

	// Non-admin / stopped state returns 403 ACKTIER_P2P_ADMIN.
	denied := call(http.MethodGet, "policy", "")
	if denied.Code != http.StatusForbidden || !strings.Contains(denied.Body.String(), "ACKTIER_P2P_ADMIN") {
		t.Fatalf("expected 403 ACKTIER_P2P_ADMIN when stopped, got %d: %s", denied.Code, denied.Body.String())
	}

	// Attach a fake MobileVPN so P2P init runs with an in-memory TUNCustom device on any OS without Wintun/root!
	app.singbox.SetMobileVPN(&noopTestMobileVPN{})
	initRec := call(http.MethodPost, "init", `{"hostname":"policy-admin","autoIpv6":true,"relays":["`+relay+`"]}`)
	if initRec.Code != http.StatusOK {
		t.Fatalf("POST init = %d: %s", initRec.Code, initRec.Body.String())
	}

	// Read active policy snapshot as P2P admin.
	getRec := call(http.MethodGet, "policy", "")
	if getRec.Code != http.StatusOK {
		t.Fatalf("GET policy = %d: %s", getRec.Code, getRec.Body.String())
	}
	var snap acktier.P2PPolicySnapshot
	if err := json.Unmarshal(getRec.Body.Bytes(), &snap); err != nil {
		t.Fatal(err)
	}
	if snap.NetworkID == "" || snap.Version == 0 || snap.VersionText == "" || snap.ExpiresAt.Before(time.Now()) || !bytes.HasPrefix(bytes.TrimSpace(snap.Policy), []byte("{")) {
		t.Fatalf("unexpected P2P policy snapshot: %+v", snap)
	}

	// Unknown top-level field in policy JSON is rejected with 400 INVALID_REQUEST.
	invalidSchemaBody, _ := json.Marshal(map[string]any{
		"policy":          map[string]any{"unknownField": true},
		"networkId":       snap.NetworkID,
		"expectedVersion": snap.VersionText,
	})
	if badRec := call(http.MethodPut, "policy", string(invalidSchemaBody)); badRec.Code != http.StatusBadRequest {
		t.Fatalf("expected 400 on invalid policy schema, got %d: %s", badRec.Code, badRec.Body.String())
	}

	// Update ACL grants on the existing policy JSON and publish with matching networkId + expectedVersion.
	var policyDoc map[string]any
	if err := json.Unmarshal(snap.Policy, &policyDoc); err != nil {
		t.Fatal(err)
	}
	policyDoc["acl"] = map[string]any{
		"acls": []map[string]any{{
			"action": "accept",
			"src":    []string{"*"},
			"proto":  "tcp",
			"dst":    []string{"*:443"},
		}},
	}
	editedPolicy, err := json.Marshal(policyDoc)
	if err != nil {
		t.Fatal(err)
	}
	putBody, err := json.Marshal(map[string]any{
		"policy":          json.RawMessage(editedPolicy),
		"networkId":       snap.NetworkID,
		"expectedVersion": snap.VersionText,
	})
	if err != nil {
		t.Fatal(err)
	}
	putRec := call(http.MethodPut, "policy", string(putBody))
	if putRec.Code != http.StatusOK {
		t.Fatalf("PUT policy = %d: %s", putRec.Code, putRec.Body.String())
	}
	var updatedStatus acktier.P2PStatus
	if err := json.Unmarshal(putRec.Body.Bytes(), &updatedStatus); err != nil {
		t.Fatal(err)
	}
	if !updatedStatus.IsAdmin || updatedStatus.PolicyVersion <= snap.Version {
		t.Fatalf("expected incremented policyVersion > %d, got %+v", snap.Version, updatedStatus)
	}

	// Re-submitting stale expectedVersion MUST return 409 ACKTIER_P2P_POLICY_CONFLICT!
	conflictRec := call(http.MethodPut, "policy", string(putBody))
	if conflictRec.Code != http.StatusConflict || !strings.Contains(conflictRec.Body.String(), "ACKTIER_P2P_POLICY_CONFLICT") {
		t.Fatalf("expected 409 ACKTIER_P2P_POLICY_CONFLICT on stale version, got %d: %s", conflictRec.Code, conflictRec.Body.String())
	}

	// Verify GET /policy reflects the newly published ACL and version!
	verifyRec := call(http.MethodGet, "policy", "")
	if verifyRec.Code != http.StatusOK {
		t.Fatalf("GET policy after publish = %d: %s", verifyRec.Code, verifyRec.Body.String())
	}
	var verifySnap acktier.P2PPolicySnapshot
	if err := json.Unmarshal(verifyRec.Body.Bytes(), &verifySnap); err != nil {
		t.Fatal(err)
	}
	if verifySnap.Version != updatedStatus.PolicyVersion || !bytes.Contains(verifySnap.Policy, []byte("*:443")) {
		t.Fatalf("GET policy did not reflect published ACL or version: %+v", verifySnap)
	}
}

type noopTestMobileVPN struct{}

func (*noopTestMobileVPN) Open(service.MobileTunnelSettings) (int, error) { return 42, nil }
func (*noopTestMobileVPN) Protect(int) error                              { return nil }
func (*noopTestMobileVPN) Close() error                                   { return nil }
