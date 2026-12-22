//go:build with_ai

package gateway

import (
	"bytes"
	"context"
	"crypto"
	"crypto/hmac"
	"crypto/rand"
	"crypto/rsa"
	"crypto/sha256"
	"crypto/x509"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"encoding/pem"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"sort"
	"strings"
	"sync"
	"time"
	"unicode"
)

const (
	AccountKindAPIKey            = "api_key"
	AccountKindOpenRouterOAuth   = "openrouter_oauth"
	AccountKindBearerOAuth       = "bearer_oauth"
	AccountKindAWSSigV4          = "aws_sigv4"
	AccountKindGCPServiceAccount = "gcp_service_account"
	AccountKindCLICodex          = "cli_codex"
	AccountKindCLIClaude         = "cli_claude"
	AccountKindCLIGemini         = "cli_gemini"
	AccountKindCLICopilot        = "cli_copilot"
)

func ValidUserAccountKind(kind string) bool {
	switch strings.ToLower(strings.TrimSpace(kind)) {
	case "", AccountKindAPIKey, AccountKindBearerOAuth, AccountKindAWSSigV4, AccountKindGCPServiceAccount,
		AccountKindCLICodex, AccountKindCLIClaude, AccountKindCLIGemini, AccountKindCLICopilot:
		return true
	default:
		return false
	}
}

type awsSigV4Cred struct {
	AccessKeyID     string `json:"access_key_id"`
	SecretAccessKey string `json:"secret_access_key"`
	SessionToken    string `json:"session_token,omitempty"`
	Region          string `json:"region,omitempty"`
	Service         string `json:"service,omitempty"`
}

type gcpServiceAccountCred struct {
	ClientEmail string `json:"client_email"`
	PrivateKey  string `json:"private_key"`
	TokenURI    string `json:"token_uri,omitempty"`
	Scope       string `json:"scope,omitempty"`
}

type cliCodexCred struct {
	AccessToken string `json:"access_token"`
	AccountID   string `json:"account_id,omitempty"`
}

// NormalizeAccountCredential validates and canonicalizes a credential payload
// according to its account kind. Plain keys remain single-line tokens without
// whitespace; cloud JSON credentials are structurally validated and compacted.
func NormalizeAccountCredential(kind, raw string) (string, bool) {
	k := strings.ToLower(strings.TrimSpace(kind))
	if k == "" {
		k = AccountKindAPIKey
	}
	trimmed := strings.TrimSpace(raw)
	if trimmed == "" || len(trimmed) > 16384 {
		return "", false
	}
	switch k {
	case AccountKindAWSSigV4:
		var c awsSigV4Cred
		if json.Unmarshal([]byte(trimmed), &c) != nil {
			return "", false
		}
		c.AccessKeyID = strings.TrimSpace(c.AccessKeyID)
		c.SecretAccessKey = strings.TrimSpace(c.SecretAccessKey)
		c.SessionToken = strings.TrimSpace(c.SessionToken)
		c.Region = strings.TrimSpace(c.Region)
		c.Service = strings.TrimSpace(c.Service)
		if c.AccessKeyID == "" || c.SecretAccessKey == "" ||
			strings.ContainsAny(c.AccessKeyID+c.SecretAccessKey+c.SessionToken+c.Region+c.Service, " \r\n\t") {
			return "", false
		}
		b, err := json.Marshal(c)
		return string(b), err == nil
	case AccountKindGCPServiceAccount:
		var c gcpServiceAccountCred
		if json.Unmarshal([]byte(trimmed), &c) != nil {
			return "", false
		}
		c.ClientEmail = strings.TrimSpace(c.ClientEmail)
		c.PrivateKey = strings.TrimSpace(c.PrivateKey)
		c.TokenURI = strings.TrimSpace(c.TokenURI)
		c.Scope = strings.TrimSpace(c.Scope)
		if c.ClientEmail == "" || !strings.Contains(c.ClientEmail, "@") || c.PrivateKey == "" {
			return "", false
		}
		if _, err := parseRSAPrivateKey(c.PrivateKey); err != nil {
			return "", false
		}
		if c.TokenURI != "" {
			u, err := url.Parse(c.TokenURI)
			if err != nil || u.Hostname() == "" || (u.Scheme != "https" && !(u.Scheme == "http" && IsLocalProvider(u.Hostname()))) {
				return "", false
			}
		}
		b, err := json.Marshal(c)
		return string(b), err == nil
	case AccountKindCLICodex:
		if strings.HasPrefix(trimmed, "{") {
			var c cliCodexCred
			if json.Unmarshal([]byte(trimmed), &c) != nil {
				return "", false
			}
			c.AccessToken = strings.TrimSpace(c.AccessToken)
			c.AccountID = strings.TrimSpace(c.AccountID)
			if c.AccessToken == "" || strings.ContainsAny(c.AccessToken+c.AccountID, " \r\n\t") {
				return "", false
			}
			b, err := json.Marshal(c)
			return string(b), err == nil
		}
		if len(trimmed) > 8192 || strings.ContainsAny(trimmed, " \r\n\t") || strings.IndexFunc(trimmed, unicode.IsControl) >= 0 {
			return "", false
		}
		return trimmed, true
	default:
		if len(trimmed) > 8192 || strings.ContainsAny(trimmed, " \r\n\t") || strings.IndexFunc(trimmed, unicode.IsControl) >= 0 {
			return "", false
		}
		return trimmed, true
	}
}

func parseRSAPrivateKey(pemStr string) (*rsa.PrivateKey, error) {
	block, _ := pem.Decode([]byte(pemStr))
	if block == nil {
		return nil, errors.New("invalid PEM private key")
	}
	if key, err := x509.ParsePKCS8PrivateKey(block.Bytes); err == nil {
		if rsaKey, ok := key.(*rsa.PrivateKey); ok {
			return rsaKey, nil
		}
		return nil, errors.New("unsupported non-RSA private key")
	}
	return x509.ParsePKCS1PrivateKey(block.Bytes)
}

func (e Entry) authorizeRequest(ctx context.Context, req *http.Request, body []byte, version string) error {
	kind := strings.ToLower(strings.TrimSpace(e.AccountKind))
	switch kind {
	case AccountKindAWSSigV4:
		var cred awsSigV4Cred
		if err := json.Unmarshal([]byte(e.Key), &cred); err != nil {
			return errors.New("invalid aws_sigv4 credential")
		}
		return signAWSSigV4(req, body, cred, time.Now().UTC())
	case AccountKindGCPServiceAccount:
		var cred gcpServiceAccountCred
		if err := json.Unmarshal([]byte(e.Key), &cred); err != nil {
			return errors.New("invalid gcp_service_account credential")
		}
		cacheKey := fmt.Sprintf("%s|%s|%d", e.Provider.ID, e.AccountID, e.AccountRevision)
		tok, err := globalGCPTokens.token(ctx, cacheKey, cred, e.Transport, time.Now())
		if err != nil {
			return err
		}
		req.Header.Set("Authorization", "Bearer "+tok)
		return nil
	case AccountKindBearerOAuth, AccountKindCLIGemini:
		if e.Key != "" {
			req.Header.Set("Authorization", "Bearer "+e.Key)
		}
		return nil
	case AccountKindCLIClaude:
		if version == "" {
			version = "2023-06-01"
		}
		req.Header.Set("Anthropic-Version", version)
		if existing := req.Header.Get("anthropic-beta"); existing == "" {
			req.Header.Set("anthropic-beta", "oauth-2025-04-20")
		}
		if e.Key != "" {
			req.Header.Set("Authorization", "Bearer "+e.Key)
		}
		return nil
	case AccountKindCLICodex:
		tok := e.Key
		acctID := ""
		if strings.HasPrefix(strings.TrimSpace(e.Key), "{") {
			var c cliCodexCred
			if json.Unmarshal([]byte(e.Key), &c) == nil && c.AccessToken != "" {
				tok = c.AccessToken
				acctID = c.AccountID
			}
		}
		if tok != "" {
			req.Header.Set("Authorization", "Bearer "+tok)
		}
		if acctID != "" {
			req.Header.Set("ChatGPT-Account-Id", acctID)
		}
		return nil
	case AccountKindCLICopilot:
		if e.Key != "" {
			req.Header.Set("Authorization", "Bearer "+e.Key)
		}
		req.Header.Set("Copilot-Integration-Id", "vscode-chat")
		req.Header.Set("Editor-Version", "Ackwrap/1.0")
		return nil
	default:
		e.authorize(req, version)
		return nil
	}
}

// inferAWSRegion extracts the AWS region from standard Bedrock/AWS hostnames
// such as bedrock-runtime.us-east-1.amazonaws.com or bedrock-mantle.us-west-2.api.aws.
func inferAWSRegion(host string) string {
	host = strings.ToLower(strings.TrimSpace(host))
	if h, _, ok := strings.Cut(host, ":"); ok {
		host = h
	}
	parts := strings.Split(host, ".")
	if len(parts) >= 4 && (parts[0] == "bedrock-runtime" || parts[0] == "bedrock" || parts[0] == "bedrock-mantle") {
		return parts[1]
	}
	return "us-east-1"
}

func signAWSSigV4(req *http.Request, body []byte, cred awsSigV4Cred, now time.Time) error {
	if cred.AccessKeyID == "" || cred.SecretAccessKey == "" {
		return errors.New("missing aws credentials")
	}
	region := cred.Region
	if region == "" {
		region = inferAWSRegion(req.URL.Host)
	}
	service := cred.Service
	if service == "" {
		service = "bedrock"
	}
	amzDate := now.UTC().Format("20060102T150405Z")
	dateStamp := now.UTC().Format("20060102")

	payloadHashBytes := sha256.Sum256(body)
	payloadHash := hex.EncodeToString(payloadHashBytes[:])

	req.Header.Set("X-Amz-Date", amzDate)
	req.Header.Set("X-Amz-Content-Sha256", payloadHash)
	if cred.SessionToken != "" {
		req.Header.Set("X-Amz-Security-Token", cred.SessionToken)
	}
	host := req.Host
	if host == "" {
		host = req.URL.Host
	}

	canonicalURI := req.URL.EscapedPath()
	if canonicalURI == "" {
		canonicalURI = "/"
	}
	canonicalQuery := canonicalAWSQuery(req.URL.Query())

	headerMap := map[string]string{
		"host":                 strings.TrimSpace(host),
		"x-amz-content-sha256": payloadHash,
		"x-amz-date":           amzDate,
	}
	if ct := strings.TrimSpace(req.Header.Get("Content-Type")); ct != "" {
		headerMap["content-type"] = ct
	}
	if cred.SessionToken != "" {
		headerMap["x-amz-security-token"] = cred.SessionToken
	}
	keys := make([]string, 0, len(headerMap))
	for k := range headerMap {
		keys = append(keys, k)
	}
	sort.Strings(keys)

	var canonHeaders strings.Builder
	for _, k := range keys {
		canonHeaders.WriteString(k)
		canonHeaders.WriteByte(':')
		canonHeaders.WriteString(headerMap[k])
		canonHeaders.WriteByte('\n')
	}
	signedHeaders := strings.Join(keys, ";")

	canonicalReq := strings.Join([]string{
		req.Method,
		canonicalURI,
		canonicalQuery,
		canonHeaders.String(),
		signedHeaders,
		payloadHash,
	}, "\n")
	crHash := sha256.Sum256([]byte(canonicalReq))

	credentialScope := fmt.Sprintf("%s/%s/%s/aws4_request", dateStamp, region, service)
	stringToSign := strings.Join([]string{
		"AWS4-HMAC-SHA256",
		amzDate,
		credentialScope,
		hex.EncodeToString(crHash[:]),
	}, "\n")

	kDate := hmacSHA256([]byte("AWS4"+cred.SecretAccessKey), dateStamp)
	kRegion := hmacSHA256(kDate, region)
	kService := hmacSHA256(kRegion, service)
	kSigning := hmacSHA256(kService, "aws4_request")
	signature := hex.EncodeToString(hmacSHA256(kSigning, stringToSign))

	authHeader := fmt.Sprintf("AWS4-HMAC-SHA256 Credential=%s/%s, SignedHeaders=%s, Signature=%s",
		cred.AccessKeyID, credentialScope, signedHeaders, signature)
	req.Header.Set("Authorization", authHeader)
	return nil
}

func hmacSHA256(key []byte, data string) []byte {
	mac := hmac.New(sha256.New, key)
	_, _ = mac.Write([]byte(data))
	return mac.Sum(nil)
}

func canonicalAWSQuery(q url.Values) string {
	if len(q) == 0 {
		return ""
	}
	keys := make([]string, 0, len(q))
	for k := range q {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	var parts []string
	for _, k := range keys {
		vals := append([]string(nil), q[k]...)
		sort.Strings(vals)
		for _, v := range vals {
			parts = append(parts, awsPercentEncode(k)+"="+awsPercentEncode(v))
		}
	}
	return strings.Join(parts, "&")
}

func awsPercentEncode(s string) string {
	esc := url.QueryEscape(s)
	esc = strings.ReplaceAll(esc, "+", "%20")
	esc = strings.ReplaceAll(esc, "*", "%2A")
	return strings.ReplaceAll(esc, "%7E", "~")
}

type cachedGCPToken struct {
	token   string
	expires time.Time
}

type gcpTokenCache struct {
	mu    sync.Mutex
	items map[string]cachedGCPToken
}

var globalGCPTokens = &gcpTokenCache{items: map[string]cachedGCPToken{}}

func (c *gcpTokenCache) token(ctx context.Context, cacheKey string, cred gcpServiceAccountCred, transport http.RoundTripper, now time.Time) (string, error) {
	c.mu.Lock()
	if cached, ok := c.items[cacheKey]; ok && now.Add(60*time.Second).Before(cached.expires) {
		c.mu.Unlock()
		return cached.token, nil
	}
	c.mu.Unlock()

	rsaKey, err := parseRSAPrivateKey(cred.PrivateKey)
	if err != nil {
		return "", err
	}
	tokenURI := cred.TokenURI
	if tokenURI == "" {
		tokenURI = "https://oauth2.googleapis.com/token"
	}
	scope := cred.Scope
	if scope == "" {
		scope = "https://www.googleapis.com/auth/cloud-platform"
	}
	assertion, err := buildRS256JWT(cred.ClientEmail, tokenURI, scope, rsaKey, now)
	if err != nil {
		return "", err
	}

	form := url.Values{}
	form.Set("grant_type", "urn:ietf:params:oauth:grant-type:jwt-bearer")
	form.Set("assertion", assertion)
	reqCtx, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(reqCtx, http.MethodPost, tokenURI, strings.NewReader(form.Encode()))
	if err != nil {
		return "", err
	}
	req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	client := &http.Client{
		Transport:     transport,
		Timeout:       10 * time.Second,
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
	}
	resp, err := client.Do(req)
	if err != nil {
		return "", tokenTransportError(err)
	}
	defer resp.Body.Close()
	if resp.StatusCode/100 != 2 {
		return "", fmt.Errorf("gcp token exchange failed (%d)", resp.StatusCode)
	}
	body, err := io.ReadAll(io.LimitReader(resp.Body, 64<<10))
	if err != nil {
		return "", tokenTransportError(err)
	}
	var out struct {
		AccessToken string `json:"access_token"`
		ExpiresIn   int64  `json:"expires_in"`
	}
	if err := json.Unmarshal(body, &out); err != nil || strings.TrimSpace(out.AccessToken) == "" {
		return "", errors.New("invalid gcp token response")
	}
	ttl := time.Duration(out.ExpiresIn) * time.Second
	if ttl <= 0 {
		ttl = 50 * time.Minute
	}
	c.mu.Lock()
	c.items[cacheKey] = cachedGCPToken{token: out.AccessToken, expires: now.Add(ttl)}
	c.mu.Unlock()
	return out.AccessToken, nil
}

func buildRS256JWT(issuer, audience, scope string, key *rsa.PrivateKey, now time.Time) (string, error) {
	header, _ := json.Marshal(map[string]string{"alg": "RS256", "typ": "JWT"})
	claims, _ := json.Marshal(map[string]any{
		"iss":   issuer,
		"scope": scope,
		"aud":   audience,
		"iat":   now.Unix(),
		"exp":   now.Add(time.Hour).Unix(),
	})
	signingInput := base64.RawURLEncoding.EncodeToString(header) + "." + base64.RawURLEncoding.EncodeToString(claims)
	sum := sha256.Sum256([]byte(signingInput))
	sig, err := rsa.SignPKCS1v15(rand.Reader, key, crypto.SHA256, sum[:])
	if err != nil {
		return "", err
	}
	return signingInput + "." + base64.RawURLEncoding.EncodeToString(sig), nil
}

func isBedrockRuntimeHost(baseURL string) bool {
	u, err := url.Parse(strings.TrimSpace(baseURL))
	if err != nil {
		return false
	}
	h := strings.ToLower(u.Hostname())
	return strings.HasPrefix(h, "bedrock-runtime.") && strings.HasSuffix(h, ".amazonaws.com")
}

// Keep transport failures separate from rejected or malformed credentials.
func tokenTransportError(err error) error {
	if NetworkErrorCode(err) != "" {
		return err
	}
	return NetworkError("AI_NETWORK_FAILED")
}

// adaptBedrockRuntimeRequest rewrites an Anthropic /messages call for AWS
// Bedrock Runtime's /model/{modelId}/invoke endpoint when targeting
// bedrock-runtime.<region>.amazonaws.com.
func adaptBedrockRuntimeRequest(baseURL, upstreamPath string, payload []byte, effectiveModel string) (string, []byte, error) {
	if !isBedrockRuntimeHost(baseURL) || upstreamPath != "/messages" || effectiveModel == "" {
		return upstreamPath, payload, nil
	}
	var doc map[string]any
	if err := json.Unmarshal(payload, &doc); err != nil {
		return upstreamPath, payload, err
	}
	stream, _ := doc["stream"].(bool)
	delete(doc, "model")
	delete(doc, "stream")
	if _, ok := doc["anthropic_version"]; !ok {
		doc["anthropic_version"] = "bedrock-2023-05-31"
	}
	next, err := json.Marshal(doc)
	if err != nil {
		return upstreamPath, payload, err
	}
	if stream {
		return "/model/" + url.PathEscape(effectiveModel) + "/invoke-with-response-stream", next, nil
	}
	return "/model/" + url.PathEscape(effectiveModel) + "/invoke", next, nil
}

// WarmupEntry sends a minimal 1-token warmup request to an upstream account
// through its configured transport and auth kind to activate rolling quota
// windows on demand or on an opt-in schedule.
func WarmupEntry(ctx context.Context, entry Entry, modelID string) (int, string) {
	if strings.TrimSpace(modelID) == "" {
		return 0, "AI_INVALID"
	}
	var path string
	var payload []byte
	switch entry.Provider.Protocol {
	case "anthropic":
		path = "/messages"
		payload, _ = json.Marshal(map[string]any{
			"model":      modelID,
			"max_tokens": 1,
			"messages":   []map[string]any{{"role": "user", "content": "ping"}},
		})
		var err error
		path, payload, err = adaptBedrockRuntimeRequest(entry.Provider.BaseURL, path, payload, modelID)
		if err != nil {
			return 0, "AI_INVALID"
		}
	case "gemini":
		path = "/models/" + url.PathEscape(modelID) + ":generateContent"
		payload, _ = json.Marshal(map[string]any{
			"contents":         []map[string]any{{"role": "user", "parts": []map[string]string{{"text": "ping"}}}},
			"generationConfig": map[string]any{"maxOutputTokens": 1},
		})
	default:
		path = "/chat/completions"
		payload, _ = json.Marshal(map[string]any{
			"model":      modelID,
			"max_tokens": 1,
			"messages":   []map[string]any{{"role": "user", "content": "ping"}},
		})
	}

	reqCtx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(reqCtx, http.MethodPost, entry.Provider.BaseURL+path, bytes.NewReader(payload))
	if err != nil {
		return 0, "AI_INVALID"
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Accept", "application/json")
	if err := entry.authorizeRequest(reqCtx, req, payload, ""); err != nil {
		if code := NetworkErrorCode(err); code != "" {
			return 0, code
		}
		return 401, "AI_AUTH_FAILED"
	}
	client := &http.Client{
		Transport:     entry.Transport,
		Timeout:       15 * time.Second,
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
	}
	resp, err := client.Do(req)
	if err != nil {
		if code := NetworkErrorCode(err); code != "" {
			return 0, code
		}
		if reqCtx.Err() == context.DeadlineExceeded {
			return 0, "AI_NETWORK_TIMEOUT"
		}
		return 0, "AI_NETWORK_FAILED"
	}
	defer resp.Body.Close()
	_, _ = io.Copy(io.Discard, io.LimitReader(resp.Body, 16<<10))
	if resp.StatusCode >= 200 && resp.StatusCode < 300 {
		return resp.StatusCode, ""
	}
	if resp.StatusCode == 401 || resp.StatusCode == 403 {
		return resp.StatusCode, "AI_AUTH_FAILED"
	}
	if resp.StatusCode == 429 {
		return resp.StatusCode, "AI_MODELS_LIMIT"
	}
	return resp.StatusCode, "AI_NETWORK_FAILED"
}

// ensure bytes package is referenced cleanly.
var _ = bytes.NewReader
