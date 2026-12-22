//go:build with_ai

package gateway

import (
	"crypto/rand"
	"crypto/rsa"
	"crypto/x509"
	"encoding/json"
	"encoding/pem"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/ackwrap/ackrun/internal/model"
)

func TestPhase15AWSSigV4AndBedrockRuntime(t *testing.T) {
	// 1. Validate credential normalization & signing headers.
	rawCred := `{"access_key_id":"AKIAEXAMPLE123","secret_access_key":"wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY","session_token":"sess-tok","region":"us-west-2"}`
	norm, ok := NormalizeAccountCredential(AccountKindAWSSigV4, rawCred)
	if !ok {
		t.Fatal("expected valid aws_sigv4 credential")
	}
	if _, ok := NormalizeAccountCredential(AccountKindAWSSigV4, `{"access_key_id":"only"}`); ok {
		t.Fatal("expected missing secret_access_key to fail")
	}

	var gotAuth, gotDate, gotSec, gotHash string
	up := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		gotAuth = r.Header.Get("Authorization")
		gotDate = r.Header.Get("X-Amz-Date")
		gotSec = r.Header.Get("X-Amz-Security-Token")
		gotHash = r.Header.Get("X-Amz-Content-Sha256")
		w.Header().Set("Content-Type", "application/json")
		_, _ = io.WriteString(w, `{"id":"chat-aws","object":"chat.completion","model":"claude","choices":[{"index":0,"message":{"role":"assistant","content":"ok-aws"},"finish_reason":"stop"}]}`)
	}))
	defer up.Close()

	pool := &AccountPool{}
	pool.Replace([]Account{{ID: "a-aws", Name: "Bedrock", Kind: AccountKindAWSSigV4, Key: norm, Revision: 1}})
	srv, key, code := ListenPlan(Plan{
		ID: "p-aws",
		Entries: []Entry{{
			Provider: model.AIProvider{ID: "p-aws", Name: "Bedrock", Protocol: "openai", BaseURL: up.URL, Enabled: true, RequiresAccount: true},
			Accounts: pool,
			Model:    "claude",
		}},
	}, freePort(t), nil)
	if code != "" {
		t.Fatalf("ListenPlan failed: %s", code)
	}
	defer srv.Close()

	req, _ := http.NewRequest(http.MethodPost, fmt.Sprintf("http://127.0.0.1:%d/v1/chat/completions", srv.port), strings.NewReader(`{"model":"claude","messages":[{"role":"user","content":"hi"}]}`))
	req.Header.Set("Authorization", "Bearer "+key)
	req.Header.Set("Content-Type", "application/json")
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	if resp.StatusCode != 200 {
		t.Fatalf("status=%d", resp.StatusCode)
	}
	if !strings.HasPrefix(gotAuth, "AWS4-HMAC-SHA256 Credential=AKIAEXAMPLE123/") || !strings.Contains(gotAuth, "/us-west-2/bedrock/aws4_request") {
		t.Fatalf("unexpected SigV4 Authorization header: %q", gotAuth)
	}
	if gotDate == "" || gotSec != "sess-tok" || len(gotHash) != 64 {
		t.Fatalf("missing sigv4 headers: date=%q sec=%q hash=%q", gotDate, gotSec, gotHash)
	}

	// 2. Verify Bedrock Runtime /messages rewrite to /model/{id}/invoke with anthropic_version.
	p, body, err := adaptBedrockRuntimeRequest(
		"https://bedrock-runtime.us-east-1.amazonaws.com",
		"/messages",
		[]byte(`{"model":"anthropic.claude-sonnet-4-5-v1:0","max_tokens":128,"messages":[{"role":"user","content":"hi"}]}`),
		"anthropic.claude-sonnet-4-5-v1:0",
	)
	if err != nil {
		t.Fatal(err)
	}
	if p != "/model/anthropic.claude-sonnet-4-5-v1:0/invoke" {
		t.Fatalf("unexpected bedrock path: %q", p)
	}
	var doc map[string]any
	_ = json.Unmarshal(body, &doc)
	if doc["anthropic_version"] != "bedrock-2023-05-31" || doc["model"] != nil {
		t.Fatalf("unexpected bedrock body: %s", body)
	}
}

func TestPhase15GCPServiceAccountTokenExchange(t *testing.T) {
	// Generate ephemeral test RSA keypair.
	priv, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		t.Fatal(err)
	}
	pemBytes := pem.EncodeToMemory(&pem.Block{
		Type:  "RSA PRIVATE KEY",
		Bytes: x509.MarshalPKCS1PrivateKey(priv),
	})

	tokenHits := 0
	tokenSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		tokenHits++
		_ = r.ParseForm()
		if r.FormValue("grant_type") != "urn:ietf:params:oauth:grant-type:jwt-bearer" || strings.Count(r.FormValue("assertion"), ".") != 2 {
			http.Error(w, "bad assertion", 400)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		_, _ = io.WriteString(w, `{"access_token":"ya29.test-vertex-token","expires_in":3600}`)
	}))
	defer tokenSrv.Close()

	var sawAuth string
	vertexUp := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		sawAuth = r.Header.Get("Authorization")
		w.Header().Set("Content-Type", "application/json")
		_, _ = io.WriteString(w, `{"candidates":[{"content":{"role":"model","parts":[{"text":"hi vertex"}]}}]}`)
	}))
	defer vertexUp.Close()

	saJSON, _ := json.Marshal(map[string]string{
		"client_email": "vertex-test@demo.iam.gserviceaccount.com",
		"private_key":  string(pemBytes),
		"token_uri":    tokenSrv.URL,
	})
	norm, ok := NormalizeAccountCredential(AccountKindGCPServiceAccount, string(saJSON))
	if !ok {
		t.Fatal("expected valid gcp_service_account credential")
	}

	pool := &AccountPool{}
	pool.Replace([]Account{{ID: "a-gcp", Name: "Vertex SA", Kind: AccountKindGCPServiceAccount, Key: norm, Revision: 1}})
	srv, key, code := ListenPlan(Plan{
		ID: "p-gcp",
		Entries: []Entry{{
			Provider: model.AIProvider{ID: "p-gcp", Name: "Vertex", Protocol: "gemini", BaseURL: vertexUp.URL, Enabled: true, RequiresAccount: true},
			Accounts: pool,
			Model:    "gemini-2.5-pro",
		}},
	}, freePort(t), nil)
	if code != "" {
		t.Fatalf("ListenPlan failed: %s", code)
	}
	defer srv.Close()

	for range 2 {
		req, _ := http.NewRequest(http.MethodPost, fmt.Sprintf("http://127.0.0.1:%d/v1beta/models/gemini-2.5-pro:generateContent", srv.port), strings.NewReader(`{"contents":[{"role":"user","parts":[{"text":"hi"}]}]}`))
		req.Header.Set("Authorization", "Bearer "+key)
		req.Header.Set("Content-Type", "application/json")
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		resp.Body.Close()
		if resp.StatusCode != 200 {
			t.Fatalf("status=%d", resp.StatusCode)
		}
	}
	if sawAuth != "Bearer ya29.test-vertex-token" {
		t.Fatalf("unexpected vertex auth header: %q", sawAuth)
	}
	if tokenHits != 1 {
		t.Fatalf("expected GCP token cache hit on 2nd request (hits=1), got %d", tokenHits)
	}
}

func TestPhase15CLISubscriptionAuthKinds(t *testing.T) {
	tests := []struct {
		kind       string
		key        string
		wantAuth   string
		wantHeader [2]string
	}{
		{
			kind:       AccountKindCLICodex,
			key:        `{"access_token":"codex-jwt-1","account_id":"acct_org_9"}`,
			wantAuth:   "Bearer codex-jwt-1",
			wantHeader: [2]string{"ChatGPT-Account-Id", "acct_org_9"},
		},
		{
			kind:       AccountKindCLIClaude,
			key:        "claude-oauth-token",
			wantAuth:   "Bearer claude-oauth-token",
			wantHeader: [2]string{"anthropic-beta", "oauth-2025-04-20"},
		},
		{
			kind:       AccountKindCLIGemini,
			key:        "gemini-oauth-token",
			wantAuth:   "Bearer gemini-oauth-token",
			wantHeader: [2]string{"", ""},
		},
		{
			kind:       AccountKindCLICopilot,
			key:        "ghu_copilot_token",
			wantAuth:   "Bearer ghu_copilot_token",
			wantHeader: [2]string{"Copilot-Integration-Id", "vscode-chat"},
		},
	}

	for _, tc := range tests {
		norm, ok := NormalizeAccountCredential(tc.kind, tc.key)
		if !ok {
			t.Fatalf("%s: expected credential valid", tc.kind)
		}
		req, _ := http.NewRequest(http.MethodPost, "https://example.com/v1/chat/completions", nil)
		entry := Entry{AccountKind: tc.kind, Key: norm}
		if err := entry.authorizeRequest(t.Context(), req, nil, ""); err != nil {
			t.Fatalf("%s: authorizeRequest error: %v", tc.kind, err)
		}
		if got := req.Header.Get("Authorization"); got != tc.wantAuth {
			t.Fatalf("%s: Authorization=%q want %q", tc.kind, got, tc.wantAuth)
		}
		if tc.wantHeader[0] != "" && req.Header.Get(tc.wantHeader[0]) != tc.wantHeader[1] {
			t.Fatalf("%s: header %s=%q want %q", tc.kind, tc.wantHeader[0], req.Header.Get(tc.wantHeader[0]), tc.wantHeader[1])
		}
	}
	_ = time.Second
}
