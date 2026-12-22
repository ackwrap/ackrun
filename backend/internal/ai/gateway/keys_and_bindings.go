//go:build with_ai

package gateway

import (
	"crypto/sha256"
	"crypto/subtle"
	"encoding/hex"
	"net/http"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/ackwrap/ackrun/internal/model"
)

type keyUsageBucket struct {
	day      string
	requests int
	costUSD  float64
}

type gatewayAuthState struct {
	mu       sync.Mutex
	keys     []model.AIGatewayKey
	usage    map[string]*keyUsageBucket
	lastUsed map[string]int64
}

type authResult struct {
	ok      bool
	keyID   string
	keyName string
	rule    *model.AIGatewayKey
}

func HashGatewayKey(plain string) string {
	sum := sha256.Sum256([]byte(plain))
	return hex.EncodeToString(sum[:])
}

func (s *Server) SetGatewayKeys(keys []model.AIGatewayKey) {
	cp := make([]model.AIGatewayKey, len(keys))
	copy(cp, keys)
	s.authState.mu.Lock()
	s.authState.keys = cp
	if s.authState.usage == nil {
		s.authState.usage = make(map[string]*keyUsageBucket)
	}
	if s.authState.lastUsed == nil {
		s.authState.lastUsed = make(map[string]int64)
	}
	s.authState.mu.Unlock()
}

const ProjectModelPrefix = "ackwrap-project-"

// Each terminal passes only the opaque model ID. Project paths and client
// configuration are never forwarded or used as authentication.
func (s *Server) SetProjectPlans(plans map[string]*Plan) {
	cp := make(map[string]*Plan, len(plans))
	for id, p := range plans {
		if p != nil && p.valid(s.port) {
			cp[id] = p
		}
	}
	s.projectPlans.Store(&cp)
}

func (s *Server) projectPlan(id string) *Plan {
	if plans := s.projectPlans.Load(); plans != nil {
		return (*plans)[id]
	}
	return nil
}

func (s *Server) SetClientPlans(plans map[string]*Plan) {
	cp := make(map[string]*Plan, len(plans))
	for k, v := range plans {
		if v != nil && v.valid(s.port) {
			cp[normalizeClientID(k)] = v
		}
	}
	s.clientPlans.Store(&cp)
}

func (s *Server) RestoreKeyUsage(keys []model.AIGatewayKey) {
	today := s.currentTime().Format("2006-01-02")
	s.authState.mu.Lock()
	defer s.authState.mu.Unlock()
	if s.authState.usage == nil {
		s.authState.usage = make(map[string]*keyUsageBucket)
	}
	if s.authState.lastUsed == nil {
		s.authState.lastUsed = make(map[string]int64)
	}
	for _, k := range keys {
		if k.LastUsedAt > 0 {
			s.authState.lastUsed[k.ID] = k.LastUsedAt
		}
		if k.TodayRequests > 0 {
			s.authState.usage[k.ID] = &keyUsageBucket{day: today, requests: k.TodayRequests, costUSD: k.TodayCost}
		}
	}
}
func (s *Server) FillUsage(keys []model.AIGatewayKey) {
	today := s.currentTime().Format("2006-01-02")
	s.authState.mu.Lock()
	defer s.authState.mu.Unlock()
	for i, k := range keys {
		if b := s.authState.usage[k.ID]; b != nil && b.day == today {
			keys[i].TodayRequests = b.requests
			keys[i].TodayCost = b.costUSD
		}
	}
}

func (s *Server) KeyLastUsedSnapshot() map[string]int64 {
	s.authState.mu.Lock()
	defer s.authState.mu.Unlock()
	out := make(map[string]int64, len(s.authState.lastUsed))
	for k, v := range s.authState.lastUsed {
		out[k] = v
	}
	return out
}

func normalizeClientID(raw string) string {
	v := strings.ToLower(strings.TrimSpace(raw))
	switch {
	case v == "claude-desktop" || strings.Contains(v, "claude-desktop") || strings.Contains(v, "claude desktop"):
		return "claude-desktop"
	case v == "claude" || strings.Contains(v, "claude"):
		return "claude"
	case v == "codex" || strings.Contains(v, "codex"):
		return "codex"
	case v == "gemini" || strings.Contains(v, "gemini"):
		return "gemini"
	case v == "opencode" || strings.Contains(v, "opencode"):
		return "opencode"
	case v == "cursor" || strings.Contains(v, "cursor"):
		return "cursor"
	case v == "copilot" || strings.Contains(v, "copilot"):
		return "copilot"
	default:
		return v
	}
}

func detectClientID(r *http.Request) string {
	if hdr := strings.TrimSpace(r.Header.Get("X-Ackwrap-Client")); hdr != "" {
		return normalizeClientID(hdr)
	}
	return normalizeClientID(inferClientLabel(r))
}

func (s *Server) resolveRequestPlan(r *http.Request, defaultPlan *Plan) (*Plan, string) {
	clientID := detectClientID(r)
	if m := s.clientPlans.Load(); m != nil {
		if bound, ok := (*m)[clientID]; ok && bound != nil {
			return bound, clientID
		}
	}
	return defaultPlan, clientID
}

func (s *Server) authenticateRequest(r *http.Request) authResult {
	if r.Header.Get("Origin") != "" {
		return authResult{}
	}
	token, ok := strings.CutPrefix(r.Header.Get("Authorization"), "Bearer ")
	if !ok {
		token = r.Header.Get("X-Api-Key")
	}
	if token == "" {
		token = r.Header.Get("x-goog-api-key")
	}
	if token == "" {
		return authResult{}
	}
	if subtle.ConstantTimeCompare([]byte(token), []byte(s.key)) == 1 {
		return authResult{ok: true, keyName: "primary"}
	}
	tokenHash := HashGatewayKey(token)
	s.authState.mu.Lock()
	defer s.authState.mu.Unlock()
	for i := range s.authState.keys {
		k := s.authState.keys[i]
		if !k.Enabled || k.KeyHash == "" {
			continue
		}
		if subtle.ConstantTimeCompare([]byte(tokenHash), []byte(k.KeyHash)) == 1 {
			if s.authState.lastUsed == nil {
				s.authState.lastUsed = make(map[string]int64)
			}
			s.authState.lastUsed[k.ID] = s.currentTime().UnixMilli()
			rule := k
			return authResult{
				ok:      true,
				keyID:   k.ID,
				keyName: k.Name,
				rule:    &rule,
			}
		}
	}
	return authResult{}
}

func (s *Server) checkKeyAllowance(auth authResult, clientID, requestedModel, routeName string) (int, string) {
	if auth.rule == nil {
		return 0, ""
	}
	rule := auth.rule
	if len(rule.AllowedClients) > 0 {
		allowed := false
		for _, c := range rule.AllowedClients {
			if normalizeClientID(c) == clientID {
				allowed = true
				break
			}
		}
		if !allowed {
			return http.StatusForbidden, "Gateway key not allowed for this client"
		}
	}
	if len(rule.AllowedModels) > 0 && (requestedModel != "" || routeName != "") {
		allowed := slices.Contains(rule.AllowedModels, requestedModel) ||
			(routeName != "" && slices.Contains(rule.AllowedModels, routeName))
		if !allowed {
			return http.StatusForbidden, "Gateway key not allowed for this model"
		}
	}
	if rule.DailyReqLimit > 0 || rule.DailyLimitUSD > 0 {
		today := s.currentTime().Format("2006-01-02")
		s.authState.mu.Lock()
		b := s.authState.usage[rule.ID]
		if b != nil && b.day == today {
			if rule.DailyReqLimit > 0 && b.requests >= rule.DailyReqLimit {
				s.authState.mu.Unlock()
				return http.StatusTooManyRequests, "Gateway key daily request limit exceeded"
			}
			if rule.DailyLimitUSD > 0 && b.costUSD >= rule.DailyLimitUSD {
				s.authState.mu.Unlock()
				return http.StatusTooManyRequests, "Gateway key daily spend limit exceeded"
			}
		}
		s.authState.mu.Unlock()
	}
	return 0, ""
}

func (s *Server) recordKeyUsage(keyID string, costUSD float64) {
	s.addKeyUsage(keyID, 1, costUSD)
}

func (s *Server) addKeyUsage(keyID string, requests int, costUSD float64) {
	if keyID == "" {
		return
	}
	today := s.currentTime().Format("2006-01-02")
	s.authState.mu.Lock()
	if s.authState.usage == nil {
		s.authState.usage = make(map[string]*keyUsageBucket)
	}
	b := s.authState.usage[keyID]
	if b == nil || b.day != today {
		b = &keyUsageBucket{day: today}
		s.authState.usage[keyID] = b
	}
	b.requests += requests
	if costUSD > 0 {
		b.costUSD += costUSD
	}
	s.authState.mu.Unlock()
}

// Keep time imported cleanly for future rate window helpers.
var _ = time.Second
