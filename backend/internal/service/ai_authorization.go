//go:build with_ai

package service

import (
	"bytes"
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"io"
	"net/http"
	"strings"
	"time"

	"github.com/ackwrap/ackrun/internal/ai/gateway"
	"github.com/ackwrap/ackrun/internal/model"
)

func isOpenRouter(p model.AIProvider) bool {
	return p.Protocol == "openai" && p.BaseURL == "https://openrouter.ai/api/v1"
}

// OpenRouter's manual PKCE flow needs no listener. Only the challenge leaves
// this process until the code is exchanged at the fixed, official endpoint.
type openRouterFlow struct {
	id, verifier, providerID string
	account                  model.AIAccount
	expires                  time.Time
	timer                    *time.Timer
	cancel                   context.CancelFunc
}

// Caller holds a.mu. A cancelled exchange cannot update a replaced account.
func (a *AIGateway) cancelAuthorization() {
	if f := a.authorization; f != nil {
		a.authorization = nil
		f.timer.Stop()
		if f.cancel != nil {
			f.cancel()
		}
	}
}

func (a *AIGateway) Authorize(ctx context.Context, in model.AIAuthorization) (map[string]any, string) {
	a.mu.Lock()
	defer a.mu.Unlock()
	if a.closed {
		return nil, "AI_UNAVAILABLE"
	}
	switch in.Action {
	case "begin":
		w, err := a.workspace()
		if err != nil {
			return nil, "AI_STORE"
		}
		p := aiProvider(w, in.ProviderID)
		if p == nil || !isOpenRouter(*p) {
			return nil, "AI_INVALID"
		}
		account := model.AIAccount{Name: strings.TrimSpace(in.Name)}
		if in.AccountID != "" {
			for _, c := range p.Accounts {
				if c.ID == in.AccountID && c.Kind == "openrouter_oauth" && c.Revision == in.Revision {
					account = c
					break
				}
			}
			if account.ID == "" {
				return nil, "AI_ACCOUNT_CHANGED"
			}
		}
		if code := validateAccountName(*p, account.Name, account.ID); code != "" {
			return nil, code
		}
		const ttl = 10 * time.Minute
		var seed [32]byte
		rand.Read(seed[:])
		verifier := base64.RawURLEncoding.EncodeToString(seed[:])
		challenge := sha256.Sum256([]byte(verifier))
		id := rand.Text()
		a.cancelAuthorization()
		a.authorization = &openRouterFlow{id: id, verifier: verifier, providerID: p.ID, account: account, expires: time.Now().Add(ttl)}
		a.authorization.timer = time.AfterFunc(ttl, func() {
			a.mu.Lock()
			defer a.mu.Unlock()
			if a.authorization != nil && a.authorization.id == id {
				a.cancelAuthorization()
			}
		})
		return map[string]any{"flow_id": id, "url": "https://openrouter.ai/auth?code_challenge=" + base64.RawURLEncoding.EncodeToString(challenge[:]) + "&code_challenge_method=S256&key_label=Ackwrap"}, ""
	case "cancel":
		if a.authorization != nil && a.authorization.id == in.FlowID {
			a.cancelAuthorization()
		}
		return map[string]any{"cancelled": true}, ""
	case "complete":
		f := a.authorization
		if f == nil || f.id != in.FlowID || f.cancel != nil || !time.Now().Before(f.expires) {
			return nil, "AI_AUTH_EXPIRED"
		}
		if !aiName(in.Code, 4096) {
			return nil, "AI_INVALID"
		}
		exchangeCtx, cancel := context.WithCancel(ctx)
		f.cancel = cancel
		a.mu.Unlock()
		key, exchangeErr := exchangeOpenRouter(exchangeCtx, f.verifier, in.Code, a.network.provider(f.providerID))
		cancel()
		a.mu.Lock()
		if a.authorization != f || a.closed || !time.Now().Before(f.expires) {
			return nil, "AI_AUTH_EXPIRED"
		}
		f.cancel = nil
		if code := gateway.NetworkErrorCode(exchangeErr); code != "" {
			return nil, code
		}
		if key == "" || ctx.Err() != nil {
			return nil, "AI_AUTH_FAILED"
		}
		a.cancelAuthorization()
		w, err := a.workspace()
		if err != nil {
			return nil, "AI_STORE"
		}
		p := aiProvider(w, f.providerID)
		if p == nil || !isOpenRouter(*p) {
			return nil, "AI_CHANGED"
		}
		edit := model.AIEdit{Action: "account_save", ID: p.ID, Account: f.account, APIKey: key}
		if code := a.editAccount(w, edit, "openrouter_oauth"); code != "" {
			return nil, code
		}
		return map[string]any{"saved": true}, ""
	default:
		return nil, "AI_INVALID"
	}
}

func exchangeOpenRouter(ctx context.Context, verifier, code string, transport http.RoundTripper) (string, error) {
	data, err := json.Marshal(map[string]string{"code": code, "code_verifier": verifier, "code_challenge_method": "S256"})
	if err != nil {
		return "", err
	}
	defer clearBytes(data)
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, "https://openrouter.ai/api/v1/auth/keys", bytes.NewReader(data))
	if err != nil {
		return "", err
	}
	req.Header.Set("Content-Type", "application/json")
	client := http.Client{Transport: transport, Timeout: 10 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	resp, err := client.Do(req)
	if err != nil {
		return "", err
	}
	defer resp.Body.Close()
	if resp.StatusCode/100 != 2 {
		return "", nil
	}
	const limit = 64 << 10
	body, err := io.ReadAll(io.LimitReader(resp.Body, limit+1))
	defer clearBytes(body)
	if err != nil {
		return "", err
	}
	var result struct {
		Key string `json:"key"`
	}
	if len(body) > limit || json.Unmarshal(body, &result) != nil || !aiName(result.Key, 8192) {
		return "", nil
	}
	return result.Key, nil
}
