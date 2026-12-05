package api

import (
	"crypto/ed25519"
	"crypto/rand"
	"encoding/json"
	"encoding/pem"
	"fmt"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/gin-gonic/gin"
	"golang.org/x/crypto/ssh"

	"github.com/ackwrap/ackrun/internal/handler"
	"github.com/ackwrap/ackrun/internal/model"
)

func TestRevealSSHCredentialPassword(t *testing.T) {
	router, _, hosts, mcpToken := newMCPTestRouter(t)
	sshHandler := handler.NewSSHHostHandler(hosts)
	registerSSHHostRoutes(router.Group("/api/v1"), sshHandler)
	local := gin.New()
	local.Use(SecurityMiddleware(""))
	registerSSHHostRoutes(local.Group("/api/v1"), sshHandler)

	const password = "  密码<>&\"\t\n "
	saved, err := hosts.CreateCredential(model.SSHCredentialRequest{
		Name: "password fixture", AuthType: "password", Secret: password,
	})
	if err != nil {
		t.Fatal(err)
	}
	_, privateKey, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	key, err := ssh.MarshalPrivateKey(privateKey, "")
	if err != nil {
		t.Fatal(err)
	}
	savedKey, err := hosts.CreateCredential(model.SSHCredentialRequest{
		Name: "key fixture", AuthType: "private_key", Secret: string(pem.EncodeToMemory(key)),
	})
	if err != nil {
		t.Fatal(err)
	}

	const admin = "test-admin-token"
	const base = "/api/v1/advanced/ssh/credentials"
	path := func(id int64) string { return fmt.Sprintf("%s/%d/reveal-password", base, id) }
	for _, tc := range []struct {
		name      string
		path      string
		router    *gin.Engine
		host      string
		remote    string
		bearer    string
		cookie    string
		origin    string
		forwarded string
		fetchSite string
		status    int
	}{
		{name: "valid bearer", bearer: admin, status: http.StatusOK},
		{name: "same origin cookie", cookie: admin, origin: "http://127.0.0.1:8080", fetchSite: "same-origin", status: http.StatusOK},
		{name: "HTTPS reverse proxy", host: "manager.example.test", forwarded: "https", cookie: admin, origin: "https://manager.example.test", status: http.StatusOK},
		{name: "no management authentication", status: http.StatusUnauthorized},
		{name: "SSH MCP token", bearer: mcpToken, status: http.StatusUnauthorized},
		{name: "query token", path: path(saved.ID) + "?access_token=" + admin, status: http.StatusUnauthorized},
		{name: "cross origin", cookie: admin, origin: "http://127.0.0.1:8081", status: http.StatusForbidden},
		{name: "same site different origin", cookie: admin, fetchSite: "same-site", status: http.StatusForbidden},
		{name: "unauthenticated loopback", router: local, remote: "127.0.0.1:10000", status: http.StatusOK},
		{name: "unauthenticated remote peer", router: local, remote: "192.0.2.1:10000", status: http.StatusForbidden},
		{name: "non-loopback host", router: local, host: "other.example.test", remote: "127.0.0.1:10000", status: http.StatusForbidden},
		{name: "private key", path: path(savedKey.ID), bearer: admin, status: http.StatusBadRequest},
		{name: "missing credential", path: path(9001), bearer: admin, status: http.StatusNotFound},
		{name: "invalid ID", path: path(-1), bearer: admin, status: http.StatusBadRequest},
	} {
		t.Run(tc.name, func(t *testing.T) {
			requestPath, host := tc.path, tc.host
			if requestPath == "" {
				requestPath = path(saved.ID)
			}
			if host == "" {
				host = "127.0.0.1:8080"
			}
			req := httptest.NewRequest(http.MethodPost, "http://"+host+requestPath, nil)
			if tc.remote != "" {
				req.RemoteAddr = tc.remote
			}
			if tc.bearer != "" {
				req.Header.Set("Authorization", "Bearer "+tc.bearer)
			}
			if tc.cookie != "" {
				req.AddCookie(&http.Cookie{Name: apiTokenCookie, Value: tc.cookie})
			}
			if tc.origin != "" {
				req.Header.Set("Origin", tc.origin)
			}
			if tc.forwarded != "" {
				req.Header.Set("X-Forwarded-Proto", tc.forwarded)
			}
			if tc.fetchSite != "" {
				req.Header.Set("Sec-Fetch-Site", tc.fetchSite)
			}
			res := httptest.NewRecorder()
			target := tc.router
			if target == nil {
				target = router
			}
			target.ServeHTTP(res, req)
			if res.Code != tc.status {
				t.Fatalf("response status = %d, want %d", res.Code, tc.status)
			}
			var payload map[string]json.RawMessage
			if err := json.Unmarshal(res.Body.Bytes(), &payload); err != nil {
				t.Fatal("expected a JSON response")
			}
			if tc.status != http.StatusOK {
				if _, exposed := payload["password"]; exposed {
					t.Fatal("failed request exposed a password")
				}
				return
			}
			if res.Header().Get("Cache-Control") != "no-store" || res.Header().Get("Cross-Origin-Resource-Policy") != "same-origin" {
				t.Fatal("missing password response protections")
			}
			var revealed string
			if len(payload) != 1 || json.Unmarshal(payload["password"], &revealed) != nil || revealed != password {
				t.Fatal("reveal did not return exactly the saved password")
			}
		})
	}

	req := httptest.NewRequest(http.MethodGet, base, nil)
	req.Header.Set("Authorization", "Bearer "+admin)
	res := httptest.NewRecorder()
	router.ServeHTTP(res, req)
	var rows []map[string]json.RawMessage
	if res.Code != http.StatusOK || json.Unmarshal(res.Body.Bytes(), &rows) != nil || len(rows) != 2 {
		t.Fatal("credential list did not return both metadata records")
	}
	for _, row := range rows {
		for _, name := range []string{"password", "secret", "secret_ciphertext", "passphrase"} {
			if _, exposed := row[name]; exposed {
				t.Fatalf("credential list exposed %s", name)
			}
		}
	}
}
