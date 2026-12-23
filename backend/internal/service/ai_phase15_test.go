//go:build with_ai

package service

import (
	"crypto/rand"
	"crypto/rsa"
	"crypto/x509"
	"encoding/json"
	"encoding/pem"
	"testing"
	"time"

	"github.com/ackwrap/ackrun/internal/ai/gateway"
	"github.com/ackwrap/ackrun/internal/model"
)

func TestPhase15CloudAndSubscriptionAccountStorage(t *testing.T) {
	gw := newPhase9AIGateway(t)
	defer gw.Close()

	// 1. AWS Bedrock provider can be saved without an initial plain API key, then receive an aws_sigv4 account.
	if _, code := gw.EditWithResult(model.AIEdit{
		Action: "provider",
		Provider: model.AIProvider{
			Name:     "AWS Bedrock",
			Protocol: "anthropic",
			BaseURL:  "https://bedrock-runtime.us-east-1.amazonaws.com",
			Enabled:  true,
			Models:   []string{"anthropic.claude-sonnet-4-5-v1:0"},
		},
	}); code != "" {
		t.Fatalf("save bedrock provider without key failed: %s", code)
	}
	bedrockID := gw.Status().Workspace.Providers[0].ID

	// Reject malformed SigV4 JSON.
	if _, code := gw.EditWithResult(model.AIEdit{
		Action:  "account_save",
		ID:      bedrockID,
		Account: model.AIAccount{Name: "Bad AWS", Kind: gateway.AccountKindAWSSigV4, Enabled: true},
		APIKey:  `{"access_key_id":"only"}`,
	}); code != "AI_INVALID" {
		t.Fatalf("expected AI_INVALID for incomplete aws_sigv4, got %q", code)
	}

	// Accept valid SigV4 JSON.
	if _, code := gw.EditWithResult(model.AIEdit{
		Action:  "account_save",
		ID:      bedrockID,
		Account: model.AIAccount{Name: "Prod Bedrock", Kind: gateway.AccountKindAWSSigV4, Enabled: true},
		APIKey:  `{"access_key_id":"AKIA123456","secret_access_key":"secret-xyz","region":"us-east-1"}`,
	}); code != "" {
		t.Fatalf("save aws_sigv4 account failed: %s", code)
	}

	// 2. Google Vertex AI provider with RS256 Service Account JSON.
	priv, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		t.Fatal(err)
	}
	pemBytes := pem.EncodeToMemory(&pem.Block{Type: "RSA PRIVATE KEY", Bytes: x509.MarshalPKCS1PrivateKey(priv)})
	saJSON, _ := json.Marshal(map[string]string{
		"client_email": "sa@proj.iam.gserviceaccount.com",
		"private_key":  string(pemBytes),
	})
	if _, code := gw.EditWithResult(model.AIEdit{
		Action: "provider",
		Provider: model.AIProvider{
			Name:     "Vertex AI",
			Protocol: "gemini",
			BaseURL:  "https://us-central1-aiplatform.googleapis.com/v1/projects/p/locations/us-central1/publishers/google",
			Enabled:  true,
			Models:   []string{"gemini-2.5-pro"},
		},
	}); code != "" {
		t.Fatalf("save vertex provider failed: %s", code)
	}
	var vertexID string
	for _, p := range gw.Status().Workspace.Providers {
		if p.Name == "Vertex AI" {
			vertexID = p.ID
		}
	}
	if _, code := gw.EditWithResult(model.AIEdit{
		Action:  "account_save",
		ID:      vertexID,
		Account: model.AIAccount{Name: "Vertex SA", Kind: gateway.AccountKindGCPServiceAccount, Enabled: true},
		APIKey:  string(saJSON),
	}); code != "" {
		t.Fatalf("save gcp_service_account failed: %s", code)
	}

	// 3. Imported CLI Codex subscription preserves Kind and ExpiresAt, and rejects openrouter_oauth forgery.
	exp := time.Now().Add(2 * time.Hour).UnixMilli()
	if _, code := gw.EditWithResult(model.AIEdit{
		Action: "provider",
		Provider: model.AIProvider{
			Name:     "OpenAI",
			Protocol: "openai",
			BaseURL:  "https://api.openai.com/v1",
			Enabled:  true,
			Models:   []string{"gpt-5"},
		},
	}); code != "" {
		t.Fatalf("save openai provider failed: %s", code)
	}
	var openaiID string
	for _, p := range gw.Status().Workspace.Providers {
		if p.Name == "OpenAI" {
			openaiID = p.ID
		}
	}
	if _, code := gw.EditWithResult(model.AIEdit{
		Action:  "account_save",
		ID:      openaiID,
		Account: model.AIAccount{Name: "Forged", Kind: gateway.AccountKindOpenRouterOAuth, Enabled: true},
		APIKey:  "sk-forged",
	}); code != "AI_INVALID" {
		t.Fatalf("expected AI_INVALID when forging openrouter_oauth, got %q", code)
	}
	if _, code := gw.EditWithResult(model.AIEdit{
		Action:  "account_save",
		ID:      openaiID,
		Account: model.AIAccount{Name: "Codex (pro)", Kind: gateway.AccountKindCLICodex, Enabled: true, ExpiresAt: exp},
		APIKey:  `{"access_token":"codex-sub-tok","account_id":"org_42"}`,
	}); code != "" {
		t.Fatalf("save cli_codex account failed: %s", code)
	}

	// Verify metadata in Status contains account kinds & expiry, never raw secrets.
	st := gw.Status()
	raw, _ := json.Marshal(st)
	if jsonStr := string(raw); len(jsonStr) == 0 ||
		containsAny(jsonStr, "secret-xyz", "codex-sub-tok", "BEGIN RSA PRIVATE KEY") {
		t.Fatalf("status leaked secret material!")
	}
	foundCodex := false
	for _, p := range st.Workspace.Providers {
		if p.ID == openaiID {
			for _, a := range p.Accounts {
				if a.Kind == gateway.AccountKindCLICodex && a.ExpiresAt == exp {
					foundCodex = true
				}
			}
		}
	}
	if !foundCodex {
		t.Fatal("expected cli_codex account with preserved expires_at in workspace status")
	}
}

func containsAny(s string, subs ...string) bool {
	for _, sub := range subs {
		if len(sub) > 0 && indexOf(s, sub) >= 0 {
			return true
		}
	}
	return false
}

func indexOf(s, sub string) int {
	for i := 0; i+len(sub) <= len(s); i++ {
		if s[i:i+len(sub)] == sub {
			return i
		}
	}
	return -1
}
