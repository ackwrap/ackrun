//go:build (linux && !android) || windows || (darwin && !ios)

package application

import (
	"net/http/httptest"
	"os"
	"strings"
	"testing"

	"github.com/ackwrap/ackrun/internal/paths"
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
