//go:build with_ai

package gateway

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math"
	"net/http"
	"slices"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/ackwrap/ackrun/internal/model"
)

type accountQuotaState struct {
	known        bool
	remainingPct float64
	exhausted    bool
	summary      string
}

func quotaCacheKey(providerID, accountID string) string {
	return providerID + "|" + accountID
}

// SetQuotaSnapshots caches verified account quota snapshots for quota-first
// scheduling and topology display. Unknown or errored rows are never treated
// as zero remaining quota.
func (s *Server) SetQuotaSnapshots(rows []model.AIProviderQuota) {
	next := make(map[string]model.AIProviderQuota, len(rows))
	for _, row := range rows {
		if row.ProviderID == "" || !row.Supported || row.Error != "" || len(row.Windows) == 0 {
			continue
		}
		row.Windows = slices.Clone(row.Windows)
		next[quotaCacheKey(row.ProviderID, row.AccountID)] = row
	}
	s.quotaMu.Lock()
	s.quotas = next
	s.quotaMu.Unlock()
}

// Validate against the account actually selected for this attempt. A reset
// invalidates only its own window, even when the desktop panel is closed.
func (s *Server) quotaOf(e Entry, now time.Time) accountQuotaState {
	s.quotaMu.RLock()
	row, ok := s.quotas[quotaCacheKey(e.Provider.ID, e.AccountID)]
	s.quotaMu.RUnlock()
	var result accountQuotaState
	if !ok || row.AccountRevision != e.AccountRevision || row.ExpiresAt > 0 && row.ExpiresAt <= now.UnixMilli() {
		return result
	}
	for _, w := range row.Windows {
		if w.Aside || w.ResetsAt > 0 && w.ResetsAt <= now.UnixMilli() {
			continue
		}
		rem := math.Max(0, math.Min(100, 100-w.UsedPercent))
		if result.known && rem >= result.remainingPct {
			continue
		}
		result = accountQuotaState{known: true, remainingPct: rem, exhausted: rem == 0}
		if w.Limit > 0 && w.Unit != "" {
			left := math.Max(0, w.Limit-w.Amount)
			result.summary = fmt.Sprintf("%.0f%% (%.2g/%g %s)", rem, left, w.Limit, w.Unit)
		} else {
			result.summary = fmt.Sprintf("%.0f%%", rem)
		}
	}
	return result
}

// SetIntentConfig updates the optional intent classifier configuration.
// Disabled by default so zero extra requests or costs occur unless opted in.
func (s *Server) SetIntentConfig(cfg model.AIIntentConfig, targets map[string]*Plan, classifier *Plan) {
	cleanTargets := make(map[string]*Plan, len(targets))
	for intent, pl := range targets {
		if pl != nil && pl.valid(s.port) {
			cleanTargets[normalizeIntent(intent)] = pl
		}
	}
	var cleanClassifier *Plan
	if classifier != nil && classifier.valid(s.port) {
		cleanClassifier = classifier
	}
	s.intentMu.Lock()
	s.intentCfg = cfg
	s.intentTargets = cleanTargets
	s.intentClassifier = cleanClassifier
	s.intentMu.Unlock()
}

func (s *Server) intentConfigSnapshot() (model.AIIntentConfig, map[string]*Plan, *Plan) {
	s.intentMu.RLock()
	defer s.intentMu.RUnlock()
	return s.intentCfg, s.intentTargets, s.intentClassifier
}

func normalizeIntent(raw string) string {
	v := strings.ToLower(strings.TrimSpace(raw))
	switch v {
	case "coding", "code", "programming":
		return "coding"
	case "translation", "translate":
		return "translation"
	case "reasoning", "math", "analysis":
		return "reasoning"
	case "writing", "copywriting", "summarize", "summary":
		return "writing"
	case "chat", "general", "daily":
		return "chat"
	default:
		return ""
	}
}

func ValidIntentName(raw string) bool {
	if strings.TrimSpace(raw) == "" {
		return true
	}
	return normalizeIntent(raw) != ""
}

func ValidWeekdays(days []int) bool {
	if len(days) > 7 {
		return false
	}
	for _, d := range days {
		if d < 0 || d > 6 {
			return false
		}
	}
	return true
}

func NormalizeWeekdays(days []int) []int {
	if len(days) == 0 {
		return nil
	}
	seen := [7]bool{}
	var out []int
	for _, d := range days {
		if d >= 0 && d <= 6 && !seen[d] {
			seen[d] = true
			out = append(out, d)
		}
	}
	slices.Sort(out)
	return out
}

type ConditionInput struct {
	Client       string
	HasImage     bool
	HasReasoning bool
	IsCompact    bool
	ContextChars int
	Project      string
	Intent       string
	Now          time.Time
}

func MatchesConditionContext(r model.AIConditionRule, in ConditionInput) bool {
	if !r.Enabled {
		return false
	}
	if r.Client != "" && normalizeClientID(r.Client) != normalizeClientID(in.Client) {
		return false
	}
	if r.HasImage && !in.HasImage {
		return false
	}
	if r.HasReasoning && !in.HasReasoning {
		return false
	}
	if r.IsCompact && !in.IsCompact {
		return false
	}
	if in.ContextChars < r.MinContextChars {
		return false
	}
	if !inTimeWindow(r.TimeWindow, in.Now) {
		return false
	}
	if len(r.Weekdays) > 0 && !slices.Contains(r.Weekdays, int(in.Now.Weekday())) {
		return false
	}
	if p := strings.TrimSpace(r.Project); p != "" {
		actual := strings.TrimSpace(in.Project)
		if actual == "" || !strings.Contains(strings.ToLower(actual), strings.ToLower(p)) {
			return false
		}
	}
	if want := normalizeIntent(r.Intent); want != "" {
		if normalizeIntent(in.Intent) != want {
			return false
		}
	}
	return true
}

func extractProjectHint(r *http.Request, payload []byte) string {
	if r != nil {
		for _, hdr := range []string{"X-Ackwrap-Project", "X-Project", "X-Workspace-Path", "X-Cwd"} {
			if v := strings.TrimSpace(r.Header.Get(hdr)); v != "" {
				return v
			}
		}
	}
	if len(payload) == 0 {
		return ""
	}
	var head struct {
		Project  string `json:"project"`
		Metadata struct {
			Project   string `json:"project"`
			Workspace string `json:"workspace"`
			Cwd       string `json:"cwd"`
		} `json:"metadata"`
	}
	if json.Unmarshal(payload, &head) == nil {
		for _, v := range []string{head.Project, head.Metadata.Project, head.Metadata.Workspace, head.Metadata.Cwd} {
			if strings.TrimSpace(v) != "" {
				return strings.TrimSpace(v)
			}
		}
	}
	return ""
}

func estimateTokensFromChars(chars int, hasImage bool) int {
	tokens := 0
	if chars > 0 {
		tokens = int(math.Ceil(float64(chars) / 3.5))
	}
	if hasImage {
		tokens += 1024
	}
	return tokens
}

func estimateRequestTokens(payload []byte, hasImage bool) int {
	if len(payload) == 0 {
		return estimateTokensFromChars(0, hasImage)
	}
	chars := utf8.RuneCount(payload)
	return estimateTokensFromChars(chars, hasImage)
}

func extractPromptSnippet(payload []byte) string {
	if len(payload) == 0 {
		return ""
	}
	var doc map[string]any
	if json.Unmarshal(payload, &doc) != nil {
		return ""
	}
	var parts []string
	var collect func(v any, depth int)
	collect = func(v any, depth int) {
		if depth > 6 || len(parts) > 32 {
			return
		}
		switch x := v.(type) {
		case string:
			if t := strings.TrimSpace(x); t != "" {
				parts = append(parts, t)
			}
		case []any:
			for _, item := range x {
				collect(item, depth+1)
			}
		case map[string]any:
			if txt, ok := x["text"].(string); ok {
				collect(txt, depth+1)
			}
			if content, ok := x["content"]; ok {
				collect(content, depth+1)
			}
			if p, ok := x["parts"]; ok {
				collect(p, depth+1)
			}
		}
	}
	for _, key := range []string{"messages", "input", "contents"} {
		if val, ok := doc[key]; ok {
			collect(val, 0)
		}
	}
	joined := strings.Join(parts, "\n")
	if len(joined) > 2048 {
		joined = joined[len(joined)-2048:]
	}
	return joined
}

// ClassifyIntentHeuristic provides a fast, zero-cost local classification of
// prompt intent (coding, translation, reasoning, writing, chat).
func ClassifyIntentHeuristic(text string, payload []byte) string {
	lower := strings.ToLower(text)
	if lower == "" && len(payload) > 0 {
		lower = strings.ToLower(extractPromptSnippet(payload))
	}
	// Check explicit translation requests first.
	for _, kw := range []string{
		"translate", "translation", "翻译", "译成", "翻译成", "英译中", "中译英", "日译中",
	} {
		if strings.Contains(lower, kw) {
			return "translation"
		}
	}
	// Check coding indicators (code blocks, tool definitions, file extensions, programming terms).
	if strings.Contains(lower, "```") || bytes.Contains(payload, []byte(`"tools"`)) {
		return "coding"
	}
	for _, kw := range []string{
		"func ", "function ", "class ", "import ", "package ", "const ", "def ", "return ",
		"refactor", "debug", "stack trace", "compile", "unit test", "sql", "regex", "dockerfile",
		".go", ".dart", ".ts", ".tsx", ".py", ".rs", ".java", ".cpp", "bug", "报错", "修复代码", "重构", "单测", "函数", "接口",
	} {
		if strings.Contains(lower, kw) {
			return "coding"
		}
	}
	// Check deep reasoning / math indicators.
	if payloadHasReasoning(payload) {
		return "reasoning"
	}
	for _, kw := range []string{
		"prove ", "proof", "theorem", "derive", "step by step", "complexity", "mathematical",
		"证明", "推导", "推理", "数学", "逻辑题", "复杂度", "概率", "方程",
	} {
		if strings.Contains(lower, kw) {
			return "reasoning"
		}
	}
	// Check writing / editing indicators.
	for _, kw := range []string{
		"summarize", "summary", "rewrite", "polish", "draft an email", "blog post", "essay",
		"总结", "润色", "改写", "起草", "邮件", "周报", "文章", "摘要",
	} {
		if strings.Contains(lower, kw) {
			return "writing"
		}
	}
	return "chat"
}

func (s *Server) classifyIntent(ctx context.Context, payload []byte, auth authResult) (intent, source, step string) {
	cfg, _, classifierPlan := s.intentConfigSnapshot()
	if !cfg.Enabled {
		return "", "disabled", ""
	}
	snippet := extractPromptSnippet(payload)
	mode := strings.ToLower(strings.TrimSpace(cfg.Mode))
	if mode != "llm" {
		detected := ClassifyIntentHeuristic(snippet, payload)
		return detected, "heuristic", fmt.Sprintf("intent(heuristic)=%s", detected)
	}
	if classifierPlan == nil {
		return "", "llm_failed", "intent(llm) unavailable -> fallback to group strategy"
	}
	leaf, ok := classifierPlan.FirstLeaf()
	if !ok {
		return "", "llm_failed", "intent(llm) empty classifier -> fallback to group strategy"
	}
	selected, ok := leaf.SelectAccount(s.currentTime())
	if !ok {
		return "", "llm_failed", "intent(llm) no active account -> fallback to group strategy"
	}
	if s.isTargetPaused(selected.Provider.ID, selected.AccountID, selected.Model) {
		return "", "llm_failed", "intent(llm) paused -> fallback to group strategy"
	}
	timeoutMs := cfg.TimeoutMs
	if timeoutMs <= 0 {
		timeoutMs = 2500
	}
	if timeoutMs > 10000 {
		timeoutMs = 10000
	}
	cctx, cancel := context.WithTimeout(ctx, time.Duration(timeoutMs)*time.Millisecond)
	defer cancel()

	detected, err := s.callIntentClassifierLLM(cctx, selected, snippet, auth)
	if err != nil || detected == "" {
		return "", "llm_failed", "intent(llm) failed -> fallback to group strategy"
	}
	return detected, "llm", fmt.Sprintf("intent(llm)=%s", detected)
}

func (s *Server) callIntentClassifierLLM(ctx context.Context, e Entry, snippet string, auth authResult) (string, error) {
	if len(snippet) > 1000 {
		snippet = snippet[:1000]
	}
	prompt := "Classify the user task into exactly one word from: coding, translation, reasoning, writing, chat. Reply with that single lowercase word only.\n\nUser text:\n" + snippet
	var (
		upstreamPath string
		body         []byte
		err          error
	)
	modelName := e.Model
	switch e.Provider.Protocol {
	case "anthropic":
		upstreamPath = "/messages"
		body, err = json.Marshal(map[string]any{
			"model":       modelName,
			"max_tokens":  16,
			"temperature": 0,
			"messages":    []map[string]string{{"role": "user", "content": prompt}},
		})
	case "gemini":
		upstreamPath = geminiUpstreamPath(modelName, false)
		body, err = json.Marshal(map[string]any{
			"contents": []map[string]any{{
				"role":  "user",
				"parts": []map[string]string{{"text": prompt}},
			}},
			"generationConfig": map[string]any{"maxOutputTokens": 16, "temperature": 0},
		})
	default:
		upstreamPath = "/chat/completions"
		body, err = json.Marshal(map[string]any{
			"model":       modelName,
			"max_tokens":  16,
			"temperature": 0,
			"messages":    []map[string]string{{"role": "user", "content": prompt}},
		})
	}
	if err != nil {
		return "", err
	}
	upstreamPath, body, err = adaptBedrockRuntimeRequest(e.Provider.BaseURL, upstreamPath, body, modelName)
	if err != nil {
		return "", err
	}
	trace := &model.AINetworkTrace{}
	ctx = WithNetworkTrace(ctx, trace)
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, e.Provider.BaseURL+upstreamPath, bytes.NewReader(body))
	if err != nil {
		return "", err
	}
	req.Header.Set("Content-Type", "application/json")
	// The classifier is a separate upstream call. Attribute its cost to
	// the caller without consuming a second downstream request allowance.
	started := time.Now()
	rec := model.AIRequest{
		Time: started.UnixMilli(), Client: "intent-classifier", Path: "/internal/intent",
		Provider: e.Provider.Name, Protocol: e.Provider.Protocol, Model: modelName, Attempts: 1,
		AccountID: e.AccountID, AccountName: e.AccountName, KeyID: auth.keyID, KeyName: auth.keyName, Status: 502,
	}
	s.requests.Add(1)
	defer func() {
		rec.Duration = time.Since(started).Milliseconds()
		if rec.Status >= 400 {
			s.failed.Add(1)
		} else if rec.Cost > 0 {
			s.addKeyUsage(rec.KeyID, 0, rec.Cost)
		}
		if s.record != nil {
			s.record(rec)
		}
	}()
	rec.Network = trace
	if err := e.authorizeRequest(ctx, req, body, "2023-06-01"); err != nil {
		trace.Error = NetworkErrorCode(err)
		if trace.Error == "" {
			rec.Status = http.StatusUnauthorized
		} else if errors.Is(err, context.Canceled) {
			rec.Status = 499
		}
		return "", err
	}
	resp, err := e.do(&s.client, req)
	if err != nil {
		if errors.Is(err, context.Canceled) {
			rec.Status = 499
		}
		return "", err
	}
	defer resp.Body.Close()
	rec.Status = resp.StatusCode
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return "", fmt.Errorf("status %d", resp.StatusCode)
	}
	raw, err := io.ReadAll(io.LimitReader(resp.Body, maxSample+1))
	if err != nil || len(raw) > maxSample {
		rec.Status = 502
		return "", fmt.Errorf("invalid classifier response")
	}
	var usage meter
	usage.feed(raw, false)
	usage.finish()
	spec, _ := findModelSpec(e.Provider, modelName)
	s.recordUsage(e, spec, usage.stats(), started, &rec)
	text := extractClassifierText(raw, e.Provider.Protocol)
	for _, field := range strings.Fields(strings.Trim(strings.ToLower(text), ".,:;!?\"'` \n\r\t")) {
		if normalized := normalizeIntent(field); normalized != "" {
			return normalized, nil
		}
	}
	return "", fmt.Errorf("unrecognized intent")
}

func extractClassifierText(raw []byte, proto string) string {
	switch proto {
	case "anthropic":
		var out struct {
			Content []struct {
				Text string `json:"text"`
			} `json:"content"`
		}
		if json.Unmarshal(raw, &out) == nil && len(out.Content) > 0 {
			return out.Content[0].Text
		}
	case "gemini":
		var out struct {
			Candidates []struct {
				Content struct {
					Parts []struct {
						Text string `json:"text"`
					} `json:"parts"`
				} `json:"content"`
			} `json:"candidates"`
		}
		if json.Unmarshal(raw, &out) == nil && len(out.Candidates) > 0 && len(out.Candidates[0].Content.Parts) > 0 {
			return out.Candidates[0].Content.Parts[0].Text
		}
	default:
		var out struct {
			Choices []struct {
				Message struct {
					Content string `json:"content"`
				} `json:"message"`
			} `json:"choices"`
		}
		if json.Unmarshal(raw, &out) == nil && len(out.Choices) > 0 {
			return out.Choices[0].Message.Content
		}
	}
	return ""
}

func entryTargetSeatKey(providerID, accountID, modelID string) string {
	if accountID == "" {
		return providerID + "|" + modelID
	}
	return providerID + "|" + accountID + "|" + modelID
}

func (s *Server) isTargetPaused(providerID, accountID, modelID string) bool {
	if s.isSeatPaused(providerID + "|" + modelID) {
		return true
	}
	if accountID != "" && s.isSeatPaused(entryTargetSeatKey(providerID, accountID, modelID)) {
		return true
	}
	return false
}

type planEvalOptions struct {
	state           *routeState
	models          bool
	requestedModel  string
	sessionKey      string
	estimatedTokens int
	mutate          bool
	now             time.Time
}

type planEvalResult struct {
	ordered     []Entry
	candidates  []model.AIRouteSimCandidate
	steps       []string
	allPaused   bool
	allDisabled bool
	hasAnyLeaf  bool
	bestSeat    routeSeat
	hasBestSeat bool
}

func formatTargetLabel(e Entry) string {
	name := e.Provider.Name
	if e.AccountName != "" {
		name += " (" + e.AccountName + ")"
	}
	if e.Model != "" {
		return name + "/" + e.Model
	}
	return name
}

func (s *Server) evaluatePlan(p *Plan, opts planEvalOptions) planEvalResult {
	if p == nil {
		return planEvalResult{}
	}
	if opts.now.IsZero() {
		opts.now = s.currentTime()
	}
	opts.state = &s.routes
	if !opts.mutate {
		opts.state = s.routes.preview()
	}
	res := s.evaluatePlanRecursive(p, nil, nil, opts, 0)
	// Assign ranks to non-eliminated candidates in execution order.
	rank := 1
	for i := range res.candidates {
		if res.candidates[i].Eliminated {
			res.candidates[i].Rank = 0
			res.candidates[i].Selected = false
			continue
		}
		res.candidates[i].Rank = rank
		res.candidates[i].Selected = rank == 1
		rank++
	}
	return res
}

type evalBranch struct {
	isSubPlan  bool
	entry      Entry
	subResult  planEvalResult
	seat       routeSeat
	sim        model.AIRouteSimCandidate
	eliminated bool
}

func (s *Server) evaluatePlanRecursive(p *Plan, path []string, routeIDs []string, opts planEvalOptions, depth int) planEvalResult {
	if p == nil || depth > 8 {
		return planEvalResult{}
	}
	nextPath := path
	if p.Name != "" {
		nextPath = append(append([]string(nil), path...), p.Name)
	}
	nextIDs := routeIDs
	if p.ID != "" {
		nextIDs = append(append([]string(nil), routeIDs...), p.ID)
	}
	strategy := p.effectiveStrategy()
	var res planEvalResult

	// For GET /v1/models directory lookup, return the first leaf directly.
	if opts.models {
		if leaf, ok := p.FirstLeaf(); ok {
			res.ordered = []Entry{leaf}
			res.hasAnyLeaf = true
		}
		return res
	}

	if len(p.Entries) == 1 && p.Entries[0].SubPlan == nil && p.Name == "" {
		// Direct provider target (not a named route group).
		branches := s.expandLeafBranches(p.Entries[0], nextPath, nextIDs, opts, strategy)
		return s.finalizeBranches(p, branches, opts, strategy, true)
	}

	if depth == 0 {
		res.steps = append(res.steps, fmt.Sprintf("strategy=%s", strategy))
	} else {
		res.steps = append(res.steps, fmt.Sprintf("enter nested route %s (strategy=%s)", p.Name, strategy))
	}

	branches := make([]evalBranch, 0, len(p.Entries))
	for _, member := range p.Entries {
		if member.SubPlan != nil {
			sub := s.evaluatePlanRecursive(member.SubPlan, nextPath, nextIDs, opts, depth+1)
			b := evalBranch{
				isSubPlan:  true,
				entry:      member,
				subResult:  sub,
				eliminated: len(sub.ordered) == 0,
			}
			if sub.hasBestSeat {
				b.seat = sub.bestSeat
				b.seat.key = "route:" + member.SubPlan.ID
				b.seat.weight = max(member.Weight, 1)
			} else {
				b.seat = routeSeat{
					key:    "route:" + member.SubPlan.ID,
					weight: max(member.Weight, 1),
				}
			}
			branches = append(branches, b)
			continue
		}
		leafBranches := s.expandLeafBranches(member, nextPath, nextIDs, opts, strategy)
		branches = append(branches, leafBranches...)
	}

	if depth > 0 && strategy == "sticky" && opts.sessionKey != "" {
		opts.sessionKey = "group:" + p.ID + ":" + opts.sessionKey
	}
	out := s.finalizeBranches(p, branches, opts, strategy, false)
	out.steps = append(res.steps, out.steps...)
	return out
}

func (s *Server) expandLeafBranches(member Entry, path, routeIDs []string, opts planEvalOptions, strategy string) []evalBranch {
	baseEntry := member
	if len(path) > 0 {
		baseEntry.RoutePath = append([]string(nil), path...)
	}
	if len(routeIDs) > 0 {
		baseEntry.RouteIDs = append([]string(nil), routeIDs...)
	}
	activeAccounts := baseEntry.ActiveAccounts(opts.now)
	if len(activeAccounts) == 0 {
		return []evalBranch{{
			entry:      baseEntry,
			eliminated: true,
			sim: model.AIRouteSimCandidate{
				Eliminated:   true,
				ProviderID:   baseEntry.Provider.ID,
				ProviderName: baseEntry.Provider.Name,
				Model:        baseEntry.Model,
				RoutePath:    baseEntry.RoutePath,
				State:        "unavailable",
				Reason:       "no active unexpired account",
			},
		}}
	}

	out := make([]evalBranch, 0, len(activeAccounts))
	for _, acctEntry := range activeAccounts {
		effectiveModel, spec, disabled := resolveEntryModel(acctEntry, opts.requestedModel)
		if effectiveModel != "" {
			acctEntry.Model = effectiveModel
		}
		seatKey := entryTargetSeatKey(acctEntry.Provider.ID, acctEntry.AccountID, effectiveModel)
		rates, _ := effectiveRates(acctEntry, spec)
		var estCost *float64
		if rates.Input != nil && rates.Output != nil {
			v := *rates.Input + *rates.Output
			estCost = &v
		}
		ctxWin := 0
		if spec != nil && spec.ContextWindow > 0 {
			ctxWin = spec.ContextWindow
		}
		q := s.quotaOf(acctEntry, opts.now)
		var qPct *float64
		if q.known {
			v := q.remainingPct
			qPct = &v
		}
		ttft, tps := s.routes.speedOf(entrySeatKey(acctEntry), opts.now)
		if ttft == 0 && acctEntry.AccountID != "" {
			ttft, tps = s.routes.speedOf(seatKey, opts.now)
		}
		exp := s.targetCooldownExpiry(acctEntry.Provider.ID, acctEntry.AccountID, effectiveModel)
		resting := exp.After(opts.now)
		coolSec := 0
		if resting {
			coolSec = int(math.Ceil(exp.Sub(opts.now).Seconds()))
		}

		apiFmt := ""
		if spec != nil && spec.APIFormat != "" {
			apiFmt = spec.APIFormat
		}
		cand := model.AIRouteSimCandidate{
			ProviderID:        acctEntry.Provider.ID,
			ProviderName:      acctEntry.Provider.Name,
			AccountID:         acctEntry.AccountID,
			AccountName:       acctEntry.AccountName,
			Model:             effectiveModel,
			APIFormat:         apiFmt,
			RoutePath:         acctEntry.RoutePath,
			QuotaRemainingPct: qPct,
			QuotaSummary:      q.summary,
			ContextWindow:     ctxWin,
			EstCostPer1M:      estCost,
			AvgLatencyMs:      int64(math.Round(ttft)),
			CooldownSec:       coolSec,
		}

		// Manual pause ALWAYS excludes this target — never auto-fallback to paused targets.
		if s.isTargetPaused(acctEntry.Provider.ID, acctEntry.AccountID, effectiveModel) {
			cand.Eliminated = true
			cand.State = "paused"
			cand.Reason = "manually paused"
			out = append(out, evalBranch{entry: acctEntry, eliminated: true, sim: cand})
			continue
		}
		if disabled {
			cand.Eliminated = true
			cand.State = "disabled"
			cand.Reason = "model disabled"
			out = append(out, evalBranch{entry: acctEntry, eliminated: true, sim: cand})
			continue
		}

		ctxFits := ctxWin > 0 && (opts.estimatedTokens <= 0 || ctxWin >= opts.estimatedTokens)
		ctxTooSmall := ctxWin > 0 && opts.estimatedTokens > 0 && ctxWin < opts.estimatedTokens

		switch {
		case resting:
			cand.State = "cooldown"
			cand.Reason = fmt.Sprintf("temporary cooldown (%ds remaining)", coolSec)
		case q.known && q.exhausted:
			cand.State = "exhausted"
			cand.Reason = "quota exhausted (0% remaining)"
		case ctxTooSmall:
			cand.State = "context_too_small"
			cand.Reason = fmt.Sprintf("context window %d < estimated %d tokens", ctxWin, opts.estimatedTokens)
		default:
			cand.State = "ready"
			cand.Reason = describeSelectionReason(strategy, q, ctxWin, estCost, ttft, acctEntry.Weight)
		}

		seat := routeSeat{
			key:             seatKey,
			weight:          max(acctEntry.Weight, 1),
			resting:         resting,
			expiry:          exp,
			ttftMs:          ttft,
			tps:             tps,
			priced:          rates.Input != nil && rates.Output != nil,
			cost:            rateValue(rates.Input) + rateValue(rates.Output),
			cacheCost:       rateValue(rates.CacheRead),
			quotaKnown:      q.known,
			quotaRemaining:  q.remainingPct,
			quotaExhausted:  q.exhausted,
			contextWindow:   ctxWin,
			contextFits:     ctxFits,
			contextTooSmall: ctxTooSmall,
		}
		out = append(out, evalBranch{entry: acctEntry, seat: seat, sim: cand})
	}
	return out
}

func describeSelectionReason(strategy string, q accountQuotaState, ctxWin int, estCost *float64, ttft float64, weight int) string {
	switch strategy {
	case "quota":
		if q.known {
			return fmt.Sprintf("quota remaining %.0f%%", q.remainingPct)
		}
		return "quota unknown (kept ahead of exhausted)"
	case "context":
		if ctxWin > 0 {
			return fmt.Sprintf("fits context window (%d tokens)", ctxWin)
		}
		return "context window unknown"
	case "cost":
		if estCost != nil {
			return fmt.Sprintf("cost $%.4g / 1M tokens", *estCost)
		}
		return "pricing unknown"
	case "latency":
		if ttft > 0 {
			return fmt.Sprintf("avg first-byte %.0f ms", ttft)
		}
		return "unmeasured latency probe candidate"
	case "weighted":
		return fmt.Sprintf("weighted target (weight=%d)", max(weight, 1))
	case "round_robin":
		return "round-robin rotation"
	case "sticky":
		return "session sticky candidate"
	default:
		return "priority order"
	}
}

func (s *Server) finalizeBranches(p *Plan, branches []evalBranch, opts planEvalOptions, strategy string, direct bool) planEvalResult {
	var res planEvalResult
	var active []evalBranch
	var eliminated []evalBranch
	pausedCount := 0
	disabledCount := 0
	totalLeaves := 0

	// For context strategy, if at least one non-eliminated branch either fits or
	// has unknown context, eliminate branches whose context is strictly too small.
	hasContextCapable := false
	if strategy == "context" && opts.estimatedTokens > 0 {
		for _, b := range branches {
			if !b.eliminated && !b.seat.contextTooSmall {
				hasContextCapable = true
				break
			}
		}
	}

	for _, b := range branches {
		if b.isSubPlan {
			res.steps = append(res.steps, b.subResult.steps...)
			if b.subResult.hasAnyLeaf {
				res.hasAnyLeaf = true
				totalLeaves++
			}
			if b.eliminated {
				if b.subResult.allPaused {
					pausedCount++
				}
				if b.subResult.allDisabled {
					disabledCount++
				}
				eliminated = append(eliminated, b)
				continue
			}
			active = append(active, b)
			continue
		}
		res.hasAnyLeaf = true
		totalLeaves++
		if b.eliminated {
			if b.sim.State == "paused" {
				pausedCount++
				res.steps = append(res.steps, fmt.Sprintf("skip %s (paused)", formatTargetLabel(b.entry)))
			} else {
				if b.sim.State == "disabled" {
					disabledCount++
				}
				res.steps = append(res.steps, fmt.Sprintf("skip %s (%s)", formatTargetLabel(b.entry), b.sim.Reason))
			}
			eliminated = append(eliminated, b)
			continue
		}
		if hasContextCapable && b.seat.contextTooSmall {
			b.eliminated = true
			b.sim.Eliminated = true
			b.sim.State = "context_too_small"
			b.sim.Reason = fmt.Sprintf("eliminated: context window %d < estimated %d tokens", b.seat.contextWindow, opts.estimatedTokens)
			res.steps = append(res.steps, fmt.Sprintf("skip %s (%s)", formatTargetLabel(b.entry), b.sim.Reason))
			eliminated = append(eliminated, b)
			continue
		}
		if b.seat.resting {
			res.steps = append(res.steps, fmt.Sprintf("deprioritize %s (cooldown %ds)", formatTargetLabel(b.entry), b.sim.CooldownSec))
		} else if b.seat.quotaKnown && b.seat.quotaExhausted && strategy == "quota" {
			res.steps = append(res.steps, fmt.Sprintf("deprioritize %s (quota exhausted)", formatTargetLabel(b.entry)))
		}
		active = append(active, b)
	}

	if len(active) == 0 {
		res.allPaused = totalLeaves > 0 && pausedCount == totalLeaves
		res.allDisabled = totalLeaves > 0 && disabledCount == totalLeaves
		if res.allPaused {
			res.steps = append(res.steps, "all members manually paused (0 available; no auto-fallback)")
		}
		for _, b := range eliminated {
			if b.isSubPlan {
				res.candidates = append(res.candidates, b.subResult.candidates...)
			} else {
				res.candidates = append(res.candidates, b.sim)
			}
		}
		return res
	}

	if direct && strategy != "sticky" && len(active) == 1 && !active[0].isSubPlan {
		res.ordered = []Entry{active[0].entry}
		res.candidates = append(res.candidates, active[0].sim)
		res.bestSeat = active[0].seat
		res.hasBestSeat = true
		res.steps = append(res.steps, fmt.Sprintf("direct %s", formatTargetLabel(active[0].entry)))
		for _, b := range eliminated {
			res.candidates = append(res.candidates, b.sim)
		}
		return res
	}

	seats := make([]routeSeat, len(active))
	for i, b := range active {
		seats[i] = b.seat
	}
	pool := "route/" + p.ID
	idxs := s.orderBranches(pool, strategy, seats, active, opts, &res.steps)

	for pos, idx := range idxs {
		b := active[idx]
		if pos == 0 {
			res.bestSeat = b.seat
			res.hasBestSeat = true
		}
		start := len(res.ordered)
		if b.isSubPlan {
			res.ordered = append(res.ordered, b.subResult.ordered...)
			res.candidates = append(res.candidates, b.subResult.candidates...)
		} else {
			res.ordered = append(res.ordered, b.entry)
			res.candidates = append(res.candidates, b.sim)
		}
		// Commit only the successful branch, including its sticky ancestors.
		if opts.mutate && strategy == "sticky" && opts.sessionKey != "" {
			for i := start; i < len(res.ordered); i++ {
				e := &res.ordered[i]
				e.stickyPicks = append(e.stickyPicks, stickyPick{opts.sessionKey, b.seat.key})
			}
		}
	}
	for _, b := range eliminated {
		if b.isSubPlan {
			res.candidates = append(res.candidates, b.subResult.candidates...)
		} else {
			res.candidates = append(res.candidates, b.sim)
		}
	}
	return res
}

func (s *Server) orderBranches(pool, strategy string, seats []routeSeat, branches []evalBranch, opts planEvalOptions, steps *[]string) []int {
	switch strategy {
	case "round_robin":
		return orderRotatedWithCooldown(seats, opts.state.nextTurn(pool, len(seats)))
	case "weighted":
		return orderWeightedWithCooldown(seats, opts.state.smoothWeightedPick(pool, seats))
	case "cost":
		return orderCheapest(seats)
	case "latency":
		return opts.state.orderFastest(pool, seats)
	case "quota":
		return orderQuota(seats)
	case "context":
		return orderContext(seats)
	case "sticky":
		first := opts.state.nextTurn(pool, len(seats))
		idxs := orderRotatedWithCooldown(seats, first)
		if keptKey := opts.state.stickyLookup(opts.sessionKey, opts.now); keptKey != "" {
			for i, seat := range seats {
				if (seat.key == keptKey || (!branches[i].isSubPlan && entrySeatKey(branches[i].entry) == keptKey)) && !seat.resting {
					idxs = putIndexFirst(idxs, i)
					*steps = append(*steps, fmt.Sprintf("sticky hit %s", formatTargetLabel(branches[i].entry)))
					break
				}
			}
		}
		return idxs
	default: // priority
		return orderRotatedWithCooldown(seats, 0)
	}
}

// SimulatePlan runs the full routing pipeline (conditions, optional local
// intent classification, nested route expansion, strategy ranking, quota &
// context checks, manual pause exclusion, and cooldown fallback) without
// mutating runtime counters or contacting any upstream provider.
func (s *Server) SimulatePlan(
	defaultPlan *Plan,
	condRules []struct {
		Rule model.AIConditionRule
		Plan *Plan
	},
	intentCfg model.AIIntentConfig,
	intentTargets map[string]*Plan,
	req model.AIRouteSimulationRequest,
	now time.Time,
) model.AIRouteSimulationResult {
	if now.IsZero() {
		now = s.currentTime()
	}
	chars := req.ContextChars
	if chars <= 0 && req.SampleText != "" {
		chars = utf8.RuneCountInString(req.SampleText)
	}
	estTokens := estimateTokensFromChars(chars, req.HasImage)
	res := model.AIRouteSimulationResult{
		EstimatedTokens: estTokens,
		Candidates:      []model.AIRouteSimCandidate{},
		FallbackPath:    []string{},
		Steps:           []string{},
	}

	// Step 1: Optional intent classification (local heuristic in simulator; never bills upstream).
	detectedIntent := ""
	intentSource := "disabled"
	if intentCfg.Enabled {
		detectedIntent = ClassifyIntentHeuristic(req.SampleText, nil)
		if strings.EqualFold(strings.TrimSpace(intentCfg.Mode), "llm") {
			intentSource = "heuristic_preview"
			res.Steps = append(res.Steps, fmt.Sprintf("intent preview(heuristic; runtime=llm)=%s", detectedIntent))
		} else {
			intentSource = "heuristic"
			res.Steps = append(res.Steps, fmt.Sprintf("intent(heuristic)=%s", detectedIntent))
		}
	}
	res.DetectedIntent = detectedIntent
	res.IntentSource = intentSource

	// Step 2: Condition rule matching (first enabled matching rule wins).
	activePlan := defaultPlan
	condIn := ConditionInput{
		Client:       req.Client,
		HasImage:     req.HasImage,
		HasReasoning: req.HasReasoning,
		IsCompact:    req.IsCompact,
		ContextChars: chars,
		Project:      req.Project,
		Intent:       detectedIntent,
		Now:          now,
	}
	for _, item := range condRules {
		if item.Plan == nil {
			continue
		}
		if MatchesConditionContext(item.Rule, condIn) {
			activePlan = item.Plan
			res.MatchedRule = item.Rule.Name
			targetLabel := item.Plan.Name
			if targetLabel == "" {
				if leaf, ok := item.Plan.FirstLeaf(); ok {
					targetLabel = leaf.Provider.Name
				}
			}
			res.Steps = append(res.Steps, fmt.Sprintf("condition match: %s -> %s", item.Rule.Name, targetLabel))
			break
		}
	}

	// Step 3: Direct intent target override (when no condition rule matched).
	if res.MatchedRule == "" && intentCfg.Enabled && detectedIntent != "" {
		if targetPlan := intentTargets[detectedIntent]; targetPlan != nil {
			activePlan = targetPlan
			targetLabel := targetPlan.Name
			if targetLabel == "" {
				if leaf, ok := targetPlan.FirstLeaf(); ok {
					targetLabel = leaf.Provider.Name
				}
			}
			res.Steps = append(res.Steps, fmt.Sprintf("intent route: %s -> %s", detectedIntent, targetLabel))
		}
	}

	if activePlan == nil {
		res.Error = "no_target"
		return res
	}
	res.EffectiveRoute = activePlan.Name
	if res.EffectiveRoute == "" {
		if leaf, ok := activePlan.FirstLeaf(); ok {
			res.EffectiveRoute = leaf.Provider.Name
		}
	}
	res.Strategy = activePlan.effectiveStrategy()

	// Step 4: Evaluate with the same scheduler and a private copy of its counters.
	sessionKey := ""
	if id := strings.TrimSpace(req.SessionID); id != "" {
		sessionKey = "hdr:" + id
	}
	eval := s.evaluatePlan(activePlan, planEvalOptions{
		models:          false,
		requestedModel:  req.RequestedModel,
		sessionKey:      sessionKey,
		estimatedTokens: estTokens,
		mutate:          false,
		now:             now,
	})
	res.Steps = append(res.Steps, eval.steps...)
	res.Candidates = eval.candidates
	for _, e := range eval.ordered {
		res.FallbackPath = append(res.FallbackPath, formatTargetLabel(e))
	}
	if len(eval.ordered) == 0 {
		if eval.allPaused {
			res.Error = "all_paused"
		} else if eval.allDisabled {
			res.Error = "all_disabled"
		} else {
			res.Error = "no_available_candidates"
		}
	}
	return res
}
