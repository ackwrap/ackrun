//go:build with_ai

package gateway

import (
	"context"
	"crypto/rand"
	"encoding/base64"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/ackwrap/ackrun/internal/model"
)

type Entry struct {
	Provider model.AIProvider
	Key      string
	Model    string
	Weight   int
}

type Plan struct {
	ID, Name   string
	Strategy   string
	RoundRobin bool
	Entries    []Entry
}

func (p *Plan) effectiveStrategy() string {
	if p.Strategy != "" {
		return p.Strategy
	}
	if p.RoundRobin {
		return "round_robin"
	}
	return "priority"
}

type Server struct {
	lifetime                                                        context.Context
	cancel                                                          context.CancelFunc
	http                                                            *http.Server
	client                                                          http.Client
	port                                                            int
	key, instance                                                   string
	plan                                                            atomic.Pointer[Plan]
	clientPlans                                                     atomic.Pointer[map[string]*Plan]
	conditionPlans                                                  atomic.Pointer[[]compiledCondition]
	authState                                                       gatewayAuthState
	privacy                                                         privacyEngine
	next                                                            atomic.Uint64
	record                                                          func(model.AIRequest)
	requests, failed, input, output, cacheRead, cacheWrite, metered atomic.Int64
	cooldownMu                                                      sync.Mutex
	cooldownUntil                                                   map[string]time.Time
	routes                                                          routeState
	telemetry                                                       routeTelemetry
	now                                                             func() time.Time
}

func (s *Server) currentTime() time.Time {
	if s.now != nil {
		return s.now()
	}
	return time.Now()
}

func (s *Server) markCooldown(providerID string, d time.Duration) {
	if providerID == "" || d <= 0 {
		return
	}
	until := s.currentTime().Add(d)
	s.cooldownMu.Lock()
	if s.cooldownUntil == nil {
		s.cooldownUntil = make(map[string]time.Time)
	}
	if prev, ok := s.cooldownUntil[providerID]; !ok || until.After(prev) {
		s.cooldownUntil[providerID] = until
	}
	s.cooldownMu.Unlock()
}

func (s *Server) clearCooldown(providerID string) {
	if providerID == "" {
		return
	}
	s.cooldownMu.Lock()
	delete(s.cooldownUntil, providerID)
	s.cooldownMu.Unlock()
}

func (s *Server) cooldownExpiry(providerID string) time.Time {
	if providerID == "" {
		return time.Time{}
	}
	s.cooldownMu.Lock()
	until := s.cooldownUntil[providerID]
	s.cooldownMu.Unlock()
	return until
}

func parseCooldownDuration(resp *http.Response) time.Duration {
	const (
		defaultCooldown = 30 * time.Second
		minCooldown     = time.Second
		maxCooldown     = 5 * time.Minute
	)
	if resp == nil {
		return defaultCooldown
	}
	raw := strings.TrimSpace(resp.Header.Get("Retry-After"))
	if raw == "" {
		return defaultCooldown
	}
	if secs, err := strconv.Atoi(raw); err == nil && secs > 0 {
		d := time.Duration(secs) * time.Second
		if d < minCooldown {
			return minCooldown
		}
		if d > maxCooldown {
			return maxCooldown
		}
		return d
	}
	return defaultCooldown
}

func ValidProvider(base, protocol, key string, port int) bool {
	u, err := url.Parse(base)
	if err != nil || u.Hostname() == "" || u.User != nil || u.RawQuery != "" || u.ForceQuery || u.Fragment != "" || u.RawPath != "" ||
		(protocol != "openai" && protocol != "anthropic" && protocol != "gemini") || strings.ContainsAny(key, " \r\n\t") {
		return false
	}
	ip, _ := netip.ParseAddr(u.Hostname())
	local := ip.Unmap().IsLoopback() || strings.EqualFold(u.Hostname(), "localhost")
	if !local && (u.Scheme != "https" || key == "") {
		return false
	}
	if u.Scheme != "http" && u.Scheme != "https" {
		return false
	}
	n := 80
	if u.Scheme == "https" {
		n = 443
	}
	if u.Port() != "" {
		n, err = strconv.Atoi(u.Port())
		if err != nil || n < 1 || n > 65535 {
			return false
		}
	}
	return !local || n != port
}

func (p *Plan) valid(port int) bool {
	if len(p.Entries) == 0 || port < 1 || port > 65535 {
		return false
	}
	for _, e := range p.Entries {
		if !ValidProvider(e.Provider.BaseURL, e.Provider.Protocol, e.Key, port) {
			return false
		}
	}
	return true
}

func ListenPlan(p Plan, port int, record func(model.AIRequest)) (*Server, string, string) {
	if !p.valid(port) {
		return nil, "", "AI_INVALID"
	}
	ln, err := net.Listen("tcp4", net.JoinHostPort("127.0.0.1", strconv.Itoa(port)))
	if err != nil {
		return nil, "", "AI_LISTEN"
	}
	var key [32]byte
	rand.Read(key[:])
	s := &Server{port: port, record: record, instance: rand.Text(), key: base64.RawURLEncoding.EncodeToString(key[:])}
	s.plan.Store(&p)
	s.lifetime, s.cancel = context.WithCancel(context.Background())
	s.client = http.Client{
		Transport:     &http.Transport{ForceAttemptHTTP2: true, IdleConnTimeout: 60 * time.Second, TLSHandshakeTimeout: 10 * time.Second, ResponseHeaderTimeout: 2 * time.Minute},
		Timeout:       15 * time.Minute,
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
	}
	s.http = &http.Server{Handler: s, ReadHeaderTimeout: 10 * time.Second, ReadTimeout: time.Minute, IdleTimeout: time.Minute}
	go s.http.Serve(ln)
	return s, s.key, ""
}

func (s *Server) Uses(id string) bool {
	p := s.plan.Load()
	if p.ID == id {
		return true
	}
	for _, e := range p.Entries {
		if e.Provider.ID == id {
			return true
		}
	}
	if cp := s.clientPlans.Load(); cp != nil {
		for _, plan := range *cp {
			if plan == nil {
				continue
			}
			if plan.ID == id {
				return true
			}
			for _, e := range plan.Entries {
				if e.Provider.ID == id {
					return true
				}
			}
		}
	}
	return false
}

// Switch updates the active plan in place while keeping in-flight requests on
// their original destination.
func (s *Server) Switch(p Plan) bool {
	if !p.valid(s.port) || p.Entries[0].Provider.Protocol != s.plan.Load().Entries[0].Provider.Protocol {
		return false
	}
	s.plan.Store(&p)
	s.next.Store(0)
	return true
}

// RefreshPlan refreshes metadata (such as disabled model specs or pricing) on
// the active plan without disrupting routing counters.
func (s *Server) RefreshPlan(p Plan) {
	if !p.valid(s.port) {
		return
	}
	s.plan.Store(&p)
}

func (s *Server) Status() model.AIStatus {
	p := s.plan.Load()
	selected := ""
	if p.Name == "" {
		selected = p.Entries[0].Model
	}
	return model.AIStatus{Model: selected,
		Available: true, Running: true, Port: s.port, Source: p.ID, Protocol: p.Entries[0].Provider.Protocol, Instance: s.instance,
		Telemetry: s.TelemetrySnapshot(),
		Requests:  s.requests.Load(), Failed: s.failed.Load(), Metered: s.metered.Load(),
		Input: s.input.Load(), Output: s.output.Load(), CacheRead: s.cacheRead.Load(), CacheWrite: s.cacheWrite.Load(),
	}
}

func (s *Server) Close() { s.cancel(); s.http.Close(); s.client.CloseIdleConnections() }

func (s *Server) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Cache-Control", "no-store")
	auth := s.authenticateRequest(r)
	if !auth.ok {
		http.Error(w, "Unauthorized", 401)
		return
	}
	if wantsResponsesWebSocket(r) {
		s.serveResponsesWebSocket(w, r)
		return
	}

	p, _ := s.resolveRequestPlan(r, s.plan.Load())
	path := r.URL.Path
	models := (path == "/v1/models" || path == "/v1beta/models") && r.Method == http.MethodGet
	_, _, isGeminiAction := parseGeminiAction(path)
	allowed := path == "/v1/responses" || path == "/v1/chat/completions" || path == "/v1/messages" || isGeminiAction
	if p.Entries[0].Provider.Protocol == "anthropic" {
		allowed = allowed || path == "/v1/messages/count_tokens"
	}
	if !models && (!allowed || r.Method != http.MethodPost) {
		http.NotFound(w, r)
		return
	}
	s.forwardWithAuth(w, r, p, models, auth)
}
