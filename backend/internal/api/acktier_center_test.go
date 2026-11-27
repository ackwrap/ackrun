package api

import (
	"bytes"
	"crypto/ed25519"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"encoding/pem"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"

	"github.com/ackwrap/ackrun/internal/service"
	"github.com/ackwrap/acktier/pkg/types"
	"github.com/gin-gonic/gin"
)

const centerTestPath = "/api/v1/acktier/center"

func TestAckTierCenterRequiresLocalConfigurationAndAccess(t *testing.T) {
	router := gin.New()
	RegisterAckTierCenterRoutes(router, nil, nil, true)
	for _, tc := range []struct {
		path, host, response string
		status               int
	}{
		{centerTestPath, "127.0.0.1:8080", "unconfigured", http.StatusOK},
		{centerTestPath, "[::1]:8080", "unconfigured", http.StatusOK},
		{centerTestPath + "/keys", "localhost:8080", "ACKTIER_CENTER_UNCONFIGURED", http.StatusForbidden},
		{centerTestPath + "/policy/drafts", "localhost:8080", "ACKTIER_CENTER_UNCONFIGURED", http.StatusForbidden},
		{centerTestPath, "example.invalid", "ACKTIER_CENTER_LOCAL_ONLY", http.StatusForbidden},
	} {
		req := httptest.NewRequest(http.MethodGet, tc.path, nil)
		req.Host = tc.host
		rec := httptest.NewRecorder()
		router.ServeHTTP(rec, req)
		if rec.Code != tc.status || !strings.Contains(rec.Body.String(), tc.response) {
			t.Errorf("%s with host %s returned status %d, want %d and %q", tc.path, tc.host, rec.Code, tc.status, tc.response)
		}
	}
}

func TestAckTierCenterUsesDelegatedIdentity(t *testing.T) {
	pub, private, err := ed25519.GenerateKey(nil)
	if err != nil {
		t.Fatal(err)
	}
	const networkID = "fixture-network"
	const enrollment = "fixture-enrollment-value"
	const draftRevision = "2026-11-27T02:34:56.123456789Z"
	const policyBody = `{"members":[{"id":9007199254740993}],"acl":{"acls":[]}}`
	var denied atomic.Bool
	var mu sync.Mutex
	var challenges int
	var published types.OwnerAuthorization
	var revoked bool
	upstream := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if denied.Load() {
			http.Error(w, "upstream private diagnostic", http.StatusForbidden)
			return
		}
		mu.Lock()
		defer mu.Unlock()
		w.Header().Set("Content-Type", "application/json")
		if r.URL.Path == "/api/v1/admin/challenge" {
			challenges++
			fmt.Fprintf(w, `{"networkId":%q,"challenge":"fixture-%d"}`, networkID, challenges)
			return
		}
		body, readErr := io.ReadAll(r.Body)
		if readErr != nil || !validCenterTestSignature(r, body, pub, networkID, fmt.Sprintf("fixture-%d", challenges)) {
			http.Error(w, "bad fixture request signature", http.StatusUnauthorized)
			return
		}
		switch r.Method + " " + r.URL.Path {
		case "GET /api/v1/admin/nodes":
			fmt.Fprint(w, `[{"id":9007199254740993,"name":"Fixture PC","online":true,"ipv4":"100.64.0.1"}]`)
		case "GET /api/v1/admin/owner/requests":
			fmt.Fprint(w, "[]")
		case "GET /api/v1/admin/keys":
			fmt.Fprintf(w, `[{"id":"fixture-id","key":%q,"revoked":%t}]`, enrollment, revoked)
		case "POST /api/v1/admin/keys":
			var got struct {
				Label    string `json:"label"`
				TTLHours int    `json:"ttlHours"`
				Reusable bool   `json:"reusable"`
			}
			if json.Unmarshal(body, &got) != nil || got.Label != "fixture" || got.TTLHours != 24 || got.Reusable {
				http.Error(w, "unexpected enrollment request", http.StatusBadRequest)
				return
			}
			fmt.Fprintf(w, `{"id":"fixture-id","key":%q}`, enrollment)
		case "DELETE /api/v1/admin/keys/fixture-id":
			revoked = true
			fmt.Fprint(w, `{"revoked":"fixture-id"}`)
		case "GET /api/v1/admin/owner/authorization":
			if published.Payload == nil {
				http.NotFound(w, r)
				return
			}
			_ = json.NewEncoder(w).Encode(published)
		case "PUT /api/v1/admin/owner/authorization":
			if json.Unmarshal(body, &published) != nil {
				http.Error(w, "unexpected authorization request", http.StatusBadRequest)
				return
			}
			fmt.Fprint(w, `{"version":42}`)
		case "GET /api/v1/admin/policy/drafts/fixture":
			fmt.Fprintf(w, `{"draft":{"id":"fixture","updatedAt":%q,"policy":%s},"analysis":{"valid":true}}`, draftRevision, policyBody)
		case "GET /api/v1/admin/policy/drafts/fixture/export":
			if r.URL.Query().Get("revision") != draftRevision {
				t.Error("export did not bind the viewed draft revision into the signed request")
			}
			fmt.Fprint(w, policyBody)
		case "POST /api/v1/admin/policy/drafts/fixture/acl":
			if r.URL.Query().Get("revision") != draftRevision || string(body) != `{"acls":[]}` {
				t.Error("ACL edit was not signed with the original ACL section and revision")
			}
			w.WriteHeader(http.StatusConflict)
			fmt.Fprint(w, `{"error":{"code":"draft_changed","message":"refresh fixture draft"}}`)
		case "POST /api/v1/admin/policy/authorization/preview":
			var env types.OwnerAuthorization
			if json.Unmarshal(body, &env) != nil || !bytes.Equal(env.Payload, published.Payload) || !bytes.Equal(env.Signature, published.Signature) {
				t.Error("policy preview did not retain the signed authorization bytes")
			}
			fmt.Fprint(w, `{"valid":true,"authorization":{"version":9007199254740993}}`)
		case "GET /api/v1/admin/policy/authorization/history":
			fmt.Fprint(w, `[{"version":9007199254740993,"active":true}]`)
		default:
			http.NotFound(w, r)
		}
	}))
	defer upstream.Close()

	dir := t.TempDir()
	writeFixture := func(name string, data []byte) string {
		t.Helper()
		path := filepath.Join(dir, name)
		if err := os.WriteFile(path, data, 0o600); err != nil {
			t.Fatal(err)
		}
		return path
	}
	writeFixture("controller-signer.json", []byte(fmt.Sprintf(`{"seed":%q}`, base64.StdEncoding.EncodeToString(private.Seed()))))
	writeFixture("controller-trust.json", []byte(fmt.Sprintf(`{"networkId":%q,"publicKey":%q}`, networkID, hex.EncodeToString(pub))))
	ca := writeFixture("center-ca.pem", pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: upstream.Certificate().Raw}))
	center, err := service.NewAckTierCenterService(service.AckTierCenterConfig{
		URL: upstream.URL, ControllerDir: dir, TLSCAFile: ca,
	})
	if err != nil {
		t.Fatal(err)
	}
	const token = "fixture-api-token"
	router := newSecurityTestRouter(token)
	RegisterAckTierCenterRoutes(router, center, nil, false)
	do := func(method, path, contentType, bearer string, body []byte, expected int) string {
		t.Helper()
		req := httptest.NewRequest(method, centerTestPath+path, bytes.NewReader(body))
		req.Header.Set("Content-Type", contentType)
		if bearer != "" {
			req.Header.Set("Authorization", "Bearer "+bearer)
		}
		rec := httptest.NewRecorder()
		router.ServeHTTP(rec, req)
		if rec.Code != expected {
			t.Fatalf("%s %s status = %d, want %d", method, path, rec.Code, expected)
		}
		if bearer != "" && rec.Header().Get("Cache-Control") != "no-store" {
			t.Fatalf("%s %s is missing no-store", method, path)
		}
		return rec.Body.String()
	}
	const jsonType = "application/json"
	do(http.MethodGet, "", "", "", nil, http.StatusUnauthorized)
	if body := do(http.MethodGet, "", "", token, nil, http.StatusOK); !strings.Contains(body, "Fixture PC") || !strings.Contains(body, `"id":"9007199254740993"`) || !strings.Contains(body, "available") {
		t.Fatal("authenticated center did not return device list with the exact device ID")
	}
	if got := do(http.MethodGet, "/requests", "", token, nil, http.StatusOK); got != "[]" {
		t.Fatal("empty join requests must be an array")
	}
	keyRequest := []byte(`{"label":" fixture ","ttl_hours":24,"reusable":false}`)
	do(http.MethodPost, "/keys", "text/plain", token, keyRequest, http.StatusBadRequest)
	if got := do(http.MethodPost, "/keys", jsonType, token, keyRequest, http.StatusCreated); !strings.Contains(got, enrollment) {
		t.Fatal("new enrollment key is unavailable to the creator")
	}
	if got := do(http.MethodGet, "/keys", "", token, nil, http.StatusOK); strings.Contains(got, enrollment) {
		t.Fatal("key inventory exposed enrollment plaintext")
	}
	do(http.MethodDelete, "/keys/fixture-id", "", token, nil, http.StatusOK)
	if got := do(http.MethodGet, "/keys", "", token, nil, http.StatusOK); !strings.Contains(got, `"revoked":true`) {
		t.Fatal("revoked key still appears active")
	}
	if got := do(http.MethodGet, "/authorization", "", token, nil, http.StatusOK); got != "{}" {
		t.Fatal("expected an empty publication before publishing")
	}
	env := types.OwnerAuthorization{
		Payload:   []byte("{\n  \"version\": 42, \"expiresAt\": \"2030-01-01T00:00:00Z\"\n}"),
		Signature: bytes.Repeat([]byte{1}, ed25519.SignatureSize),
	}
	raw, err := json.Marshal(env)
	if err != nil {
		t.Fatal(err)
	}
	do(http.MethodPut, "/authorization", jsonType, token, append(bytes.Clone(raw), []byte("{}")...), http.StatusBadRequest)
	do(http.MethodPut, "/authorization", jsonType, token, raw, http.StatusOK)
	mu.Lock()
	if !bytes.Equal(env.Payload, published.Payload) || !bytes.Equal(env.Signature, published.Signature) {
		t.Error("publishing changed signed bytes")
	}
	mu.Unlock()
	if got := do(http.MethodGet, "/authorization", "", token, nil, http.StatusOK); !strings.Contains(got, `"version":"42"`) {
		t.Fatal("published authorization metadata is missing")
	}
	do(http.MethodGet, "/policy/drafts/fixture", "", "", nil, http.StatusUnauthorized)
	if got := do(http.MethodGet, "/policy/drafts", "", token, nil, http.StatusNotFound); !strings.Contains(got, "ACKTIER_CENTER_POLICY_UNSUPPORTED") {
		t.Fatal("an older center did not report the missing policy API")
	}
	if got := do(http.MethodGet, "/policy/drafts/fixture", "", token, nil, http.StatusOK); !strings.Contains(got, `"policyJSON":`) || strings.Count(got, "9007199254740993") != 2 {
		t.Fatal("draft read did not preserve the exact member ID in the editable policy")
	}
	revision := "?revision=" + draftRevision
	if got := do(http.MethodGet, "/policy/drafts/fixture/export"+revision, "", token, nil, http.StatusOK); got != policyBody {
		t.Fatal("export did not preserve the policy JSON")
	}
	if got := do(http.MethodPost, "/policy/drafts/fixture/acl"+revision, jsonType, token, []byte(`{"acls":[]}`), http.StatusConflict); !strings.Contains(got, "draft_changed") {
		t.Fatal("draft conflict did not preserve the policy error")
	}
	do(http.MethodPost, "/policy/authorization/preview", jsonType, token, []byte(`{"seed":"test-seed"}`), http.StatusBadRequest)
	if got := do(http.MethodPost, "/policy/authorization/preview", jsonType, token, raw, http.StatusOK); !strings.Contains(got, `"version":"9007199254740993"`) {
		t.Fatal("signed preview lost precision on the version")
	}
	if got := do(http.MethodGet, "/policy/authorization/history", "", token, nil, http.StatusOK); !strings.Contains(got, `"version":"9007199254740993"`) {
		t.Fatal("policy history lost precision on the version")
	}
	denied.Store(true)
	if got := do(http.MethodGet, "/keys", "", token, nil, http.StatusForbidden); !strings.Contains(got, "ACKTIER_CENTER_FORBIDDEN") || strings.Contains(got, "upstream private diagnostic") {
		t.Fatal("center permission failure did not return a sanitized error")
	}
	do(http.MethodGet, "/policy/drafts/fixture", "", token, nil, http.StatusForbidden)
}

func validCenterTestSignature(r *http.Request, body []byte, pub ed25519.PublicKey, networkID, challenge string) bool {
	sum := sha256.Sum256(body)
	prefix := fmt.Sprintf("AckTier-Controller challenge=%s,sha256=%x,sig=", challenge, sum)
	signature, found := strings.CutPrefix(r.Header.Get("Authorization"), prefix)
	decoded, err := base64.RawURLEncoding.DecodeString(signature)
	input := fmt.Sprintf("AckTier controller admin request v1\x00%s\n%s\n%s\n%s\n", networkID, challenge, r.Method, r.URL.RequestURI())
	return found && err == nil && ed25519.Verify(pub, append([]byte(input), sum[:]...), decoded)
}
