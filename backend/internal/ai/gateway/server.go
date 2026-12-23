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

// Every live route for a provider shares one snapshot. Revocation applies
// to the next attempt, without modifying requests already in flight.
type Account struct {
	ID, Name, Kind, Key string
	ExpiresAt, Revision int64
}
type AccountPool struct {
	snapshot atomic.Pointer[[]Account]
}

func (p *AccountPool) Replace(accounts []Account) {
	p.snapshot.Store(&accounts)
}
func (e Entry) SelectAccount(now time.Time) (Entry, bool) {
	items := e.ActiveAccounts(now)
	if len(items) == 0 {
		return e, false
	}
	return items[0], true
}

func (e Entry) ActiveAccounts(now time.Time) []Entry {
	if e.SubPlan != nil {
		return nil
	}
	if e.Accounts == nil {
		return []Entry{e}
	}
	items := e.Accounts.snapshot.Load()
	if items == nil {
		return nil
	}
	nowMs := now.UnixMilli()
	out := make([]Entry, 0, len(*items))
	for _, a := range *items {
		if a.ExpiresAt != 0 && a.ExpiresAt <= nowMs {
			continue
		}
		cp := e
		cp.Key = a.Key
		cp.AccountID = a.ID
		cp.AccountName = a.Name
		cp.AccountKind = a.Kind
		cp.AccountRevision = a.Revision
		out = append(out, cp)
	}
	return out
}

type Entry struct {
	Transport              http.RoundTripper
	Accounts               *AccountPool
	AccountID, AccountName string
	AccountKind            string
	AccountRevision        int64
	Provider               model.AIProvider
	Key                    string
	Model                  string
	Weight                 int
	SubPlan                *Plan
	RoutePath              []string
	RouteIDs               []string
	stickyPicks            []stickyPick
}

// Plans keep provider identity, even when several providers share an origin.
// Never mutate the shared client while another request is streaming.
func (e Entry) do(client *http.Client, req *http.Request) (*http.Response, error) {
	if e.Transport == nil {
		return client.Do(req)
	}
	c := *client
	c.Transport = e.Transport
	return c.Do(req)
}

type stickyPick struct {
	session, target string
}

type Plan struct {
	ProjectID, ProjectClient string
	ID, Name                 string
	Strategy                 string
	RoundRobin               bool
	Entries                  []Entry
}

func (p *Plan) FirstLeaf() (Entry, bool) {
	if p == nil {
		return Entry{}, false
	}
	var walk func(pl *Plan, depth int) (Entry, bool)
	walk = func(pl *Plan, depth int) (Entry, bool) {
		if pl == nil || depth > 8 {
			return Entry{}, false
		}
		for _, e := range pl.Entries {
			if e.SubPlan != nil {
				if leaf, ok := walk(e.SubPlan, depth+1); ok {
					return leaf, true
				}
				continue
			}
			return e, true
		}
		return Entry{}, false
	}
	return walk(p, 0)
}

func (p *Plan) AllLeafEntries() []Entry {
	if p == nil {
		return nil
	}
	var out []Entry
	var walk func(pl *Plan, path []string, ids []string, depth int)
	walk = func(pl *Plan, path []string, ids []string, depth int) {
		if pl == nil || depth > 8 {
			return
		}
		nextPath := path
		if pl.Name != "" {
			nextPath = append(append([]string(nil), path...), pl.Name)
		}
		nextIDs := ids
		if pl.ID != "" {
			nextIDs = append(append([]string(nil), ids...), pl.ID)
		}
		for _, e := range pl.Entries {
			if e.SubPlan != nil {
				walk(e.SubPlan, nextPath, nextIDs, depth+1)
				continue
			}
			cp := e
			if len(nextPath) > 0 {
				cp.RoutePath = append([]string(nil), nextPath...)
			}
			if len(nextIDs) > 0 {
				cp.RouteIDs = append([]string(nil), nextIDs...)
			}
			out = append(out, cp)
		}
	}
	walk(p, nil, nil, 0)
	return out
}

func (p *Plan) UsesID(id string) bool {
	if p == nil || id == "" {
		return false
	}
	var walk func(pl *Plan, depth int) bool
	walk = func(pl *Plan, depth int) bool {
		if pl == nil || depth > 8 {
			return false
		}
		if pl.ID == id {
			return true
		}
		for _, e := range pl.Entries {
			if e.SubPlan != nil {
				if walk(e.SubPlan, depth+1) {
					return true
				}
				continue
			}
			if e.Provider.ID == id {
				return true
			}
		}
		return false
	}
	return walk(p, 0)
}

func (p *Plan) hasSticky() bool {
	if p.effectiveStrategy() == "sticky" {
		return true
	}
	for _, e := range p.Entries {
		if e.SubPlan != nil && e.SubPlan.hasSticky() {
			return true
		}
	}
	return false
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
	projectPlans                                                    atomic.Pointer[map[string]*Plan]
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
	record                                                          func(model.AIRequest)
	requests, failed, input, output, cacheRead, cacheWrite, metered atomic.Int64
	cooldownMu                                                      sync.Mutex
	cooldownUntil                                                   map[string]time.Time
	quotaMu                                                         sync.RWMutex
	quotas                                                          map[string]model.AIProviderQuota
	intentMu                                                        sync.RWMutex
	intentCfg                                                       model.AIIntentConfig
	intentTargets                                                   map[string]*Plan
	intentClassifier                                                *Plan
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

func cooldownKeyProvider(providerID string) string {
	return "prov:" + providerID
}

func cooldownKeyAccount(providerID, accountID string) string {
	return "acct:" + providerID + "|" + accountID
}

func cooldownKeyModel(providerID, accountID, modelID string) string {
	return "model:" + providerID + "|" + accountID + "|" + modelID
}

func (s *Server) setCooldownKey(key string, d time.Duration) {
	if key == "" || d <= 0 {
		return
	}
	until := s.currentTime().Add(d)
	s.cooldownMu.Lock()
	if s.cooldownUntil == nil {
		s.cooldownUntil = make(map[string]time.Time)
	}
	if prev, ok := s.cooldownUntil[key]; !ok || until.After(prev) {
		s.cooldownUntil[key] = until
	}
	s.cooldownMu.Unlock()
}

func (s *Server) markCooldown(providerID string, d time.Duration) {
	if providerID == "" || d <= 0 {
		return
	}
	s.setCooldownKey(cooldownKeyProvider(providerID), d)
}

func (s *Server) markTargetCooldown(providerID, accountID, modelID string, d time.Duration, accountWide bool) {
	if providerID == "" || d <= 0 {
		return
	}
	if modelID != "" {
		s.setCooldownKey(cooldownKeyModel(providerID, accountID, modelID), d)
	}
	if accountWide {
		if accountID != "" {
			s.setCooldownKey(cooldownKeyAccount(providerID, accountID), d)
		} else if modelID == "" {
			s.setCooldownKey(cooldownKeyProvider(providerID), d)
		}
	}
}

func (s *Server) clearCooldown(providerID string) {
	if providerID == "" {
		return
	}
	s.cooldownMu.Lock()
	delete(s.cooldownUntil, cooldownKeyProvider(providerID))
	delete(s.cooldownUntil, providerID)
	s.cooldownMu.Unlock()
}

func (s *Server) clearTargetCooldown(providerID, accountID, modelID string) {
	if providerID == "" {
		return
	}
	s.cooldownMu.Lock()
	delete(s.cooldownUntil, cooldownKeyProvider(providerID))
	delete(s.cooldownUntil, providerID)
	if accountID != "" {
		delete(s.cooldownUntil, cooldownKeyAccount(providerID, accountID))
	}
	if modelID != "" {
		delete(s.cooldownUntil, cooldownKeyModel(providerID, accountID, modelID))
	}
	s.cooldownMu.Unlock()
}

func (s *Server) cooldownExpiry(providerID string) time.Time {
	return s.targetCooldownExpiry(providerID, "", "")
}

func (s *Server) targetCooldownExpiry(providerID, accountID, modelID string) time.Time {
	if providerID == "" {
		return time.Time{}
	}
	s.cooldownMu.Lock()
	defer s.cooldownMu.Unlock()
	best := s.cooldownUntil[cooldownKeyProvider(providerID)]
	if legacy := s.cooldownUntil[providerID]; legacy.After(best) {
		best = legacy
	}
	if accountID != "" {
		if t := s.cooldownUntil[cooldownKeyAccount(providerID, accountID)]; t.After(best) {
			best = t
		}
	}
	if modelID != "" {
		if t := s.cooldownUntil[cooldownKeyModel(providerID, accountID, modelID)]; t.After(best) {
			best = t
		}
		// Also check account-agnostic model cooldown if set.
		if accountID != "" {
			if t := s.cooldownUntil[cooldownKeyModel(providerID, "", modelID)]; t.After(best) {
				best = t
			}
		}
	}
	return best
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

func IsLocalProvider(host string) bool {
	ip, _ := netip.ParseAddr(host)
	return ip.Unmap().IsLoopback() || strings.EqualFold(host, "localhost")
}

func ValidProvider(base, protocol, key string, port int) bool {
	return !strings.ContainsAny(key, " \r\n\t") && validProviderAddress(base, protocol, key != "", port)
}
func ValidProviderAccount(base, protocol, kind, key string, port int) bool {
	if kind == "" || kind == AccountKindAPIKey {
		return ValidProvider(base, protocol, key, port)
	}
	if key != "" {
		if _, ok := NormalizeAccountCredential(kind, key); !ok {
			return false
		}
	}
	return validProviderAddress(base, protocol, key != "", port)
}
func ValidProviderConfig(p model.AIProvider, port int) bool {
	return validProviderAddress(p.BaseURL, p.Protocol, p.RequiresAccount, port)
}

func validProviderAddress(base, protocol string, authenticated bool, port int) bool {
	u, err := url.Parse(base)
	if err != nil || u.Hostname() == "" || u.User != nil || u.RawQuery != "" || u.ForceQuery || u.Fragment != "" || u.RawPath != "" ||
		(protocol != "openai" && protocol != "anthropic" && protocol != "gemini") {
		return false
	}
	local := IsLocalProvider(u.Hostname())
	if !local && (u.Scheme != "https" || !authenticated) {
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

// ValidForPort checks saved targets before starting a gateway.
func (p *Plan) ValidForPort(port int) bool { return p.valid(port) }

func (p *Plan) valid(port int) bool {
	if p == nil || len(p.Entries) == 0 || port < 1 || port > 65535 {
		return false
	}
	return p.validDepth(port, 0)
}

func (p *Plan) validDepth(port, depth int) bool {
	if p == nil || len(p.Entries) == 0 || depth > 8 {
		return false
	}
	hasLeaf := false
	for _, e := range p.Entries {
		if e.SubPlan != nil {
			if !e.SubPlan.validDepth(port, depth+1) {
				return false
			}
			hasLeaf = true
			continue
		}
		if e.Accounts != nil {
			if !validProviderAddress(e.Provider.BaseURL, e.Provider.Protocol, true, port) {
				return false
			}
		} else if !ValidProviderAccount(e.Provider.BaseURL, e.Provider.Protocol, e.AccountKind, e.Key, port) {
			return false
		}
		hasLeaf = true
	}
	return hasLeaf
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
	if s.plan.Load().UsesID(id) {
		return true
	}
	if rules := s.conditionPlans.Load(); rules != nil {
		for _, item := range *rules {
			if item.plan.UsesID(id) {
				return true
			}
		}
	}
	// Bound clients also hold immutable plan snapshots.
	if projects := s.projectPlans.Load(); projects != nil {
		for _, pl := range *projects {
			if pl.UsesID(id) {
				return true
			}
		}
	}
	if cp := s.clientPlans.Load(); cp != nil {
		for _, plan := range *cp {
			if plan.UsesID(id) {
				return true
			}
		}
	}
	s.intentMu.RLock()
	defer s.intentMu.RUnlock()
	if s.intentClassifier.UsesID(id) {
		return true
	}
	for _, plan := range s.intentTargets {
		if plan.UsesID(id) {
			return true
		}
	}
	return false
}

func (s *Server) AcceptsPlan(p Plan, asDefault bool) bool {
	if !p.valid(s.port) {
		return false
	}
	if !asDefault {
		return true
	}
	nextLeaf, ok1 := p.FirstLeaf()
	curLeaf, ok2 := s.plan.Load().FirstLeaf()
	return ok1 && ok2 && nextLeaf.Provider.Protocol == curLeaf.Provider.Protocol
}

// Switch updates the active plan in place while keeping in-flight requests on
// their original destination.
func (s *Server) Switch(p Plan) bool {
	if !s.AcceptsPlan(p, true) {
		return false
	}
	s.plan.Store(&p)
	s.routes.mu.Lock()
	s.routes.turns = nil
	s.routes.mu.Unlock()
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
	leaf, _ := p.FirstLeaf()
	selected := ""
	if p.Name == "" {
		selected = leaf.Model
	}
	return model.AIStatus{Model: selected,
		Available: true, Running: true, Port: s.port, Source: p.ID, Protocol: leaf.Provider.Protocol, Instance: s.instance,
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
	// The Gemini SDK sends a generic User-Agent. The managed CLI gets a
	// dedicated path, after authentication and before client-plan selection.
	if strings.HasPrefix(r.URL.Path, "/agy/v1beta/") {
		r = r.Clone(r.Context())
		r.URL.Path = strings.TrimPrefix(r.URL.Path, "/agy")
		r.URL.RawPath = ""
		r.Header.Set("X-Ackwrap-Client", "agy")
	}
	if wantsResponsesWebSocket(r) {
		s.serveResponsesWebSocket(w, r)
		return
	}

	p, _ := s.resolveRequestPlan(r, s.plan.Load())
	path := r.URL.Path
	models := (path == "/v1/models" || path == "/v1beta/models") && r.Method == http.MethodGet
	_, _, isGeminiAction := parseGeminiAction(path)
	allowed := path == "/v1/responses" || path == "/v1/responses/compact" || path == "/v1/chat/completions" || path == "/v1/messages" || isGeminiAction
	if leaf, ok := p.FirstLeaf(); ok && leaf.Provider.Protocol == "anthropic" {
		allowed = allowed || path == "/v1/messages/count_tokens"
	}
	if !models && (!allowed || r.Method != http.MethodPost) {
		http.NotFound(w, r)
		return
	}
	s.forwardWithAuth(w, r, p, models, auth)
}
