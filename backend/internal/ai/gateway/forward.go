//go:build with_ai

package gateway

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"math"
	"net/http"
	"strings"
	"time"
	"unicode"

	"github.com/ackwrap/ackrun/internal/model"
)

type translateMode int

const (
	translateNone translateMode = iota
	translateMessagesToChat
	translateResponsesToChat
	translateChatToMessages
	translateResponsesToMessages
	translateGeminiToChat
	translateGeminiToMessages
	translateChatToGemini
	translateResponsesToGemini
	translateMessagesToGemini
)

func detectClientProtocol(path string) string {
	switch {
	case strings.HasPrefix(path, "/v1/messages"):
		return "anthropic"
	case strings.HasPrefix(path, "/v1/responses"):
		return "responses"
	case strings.HasPrefix(path, "/v1beta/"):
		return "gemini"
	default:
		return "openai"
	}
}

func inferClientLabel(r *http.Request) string {
	ua := strings.ToLower(r.Header.Get("User-Agent"))
	switch {
	case strings.Contains(ua, "codex"):
		return "codex"
	case strings.Contains(ua, "claude"):
		return "claude-code"
	case strings.Contains(ua, "gemini"):
		return "gemini-cli"
	case strings.Contains(ua, "opencode"):
		return "opencode"
	}
	switch detectClientProtocol(r.URL.Path) {
	case "anthropic":
		return "anthropic-client"
	case "responses":
		return "responses-client"
	case "gemini":
		return "gemini-client"
	default:
		return "openai-client"
	}
}

func extractSessionKey(r *http.Request, payload []byte) string {
	for _, h := range []string{"X-Session-ID", "X-Conversation-ID", "Session-Id"} {
		if v := strings.TrimSpace(r.Header.Get(h)); v != "" {
			return "hdr:" + v
		}
	}
	if len(payload) == 0 {
		return ""
	}
	var head struct {
		Conversation string          `json:"conversation"`
		SessionID    string          `json:"session_id"`
		User         string          `json:"user"`
		Instructions string          `json:"instructions"`
		System       json.RawMessage `json:"system"`
	}
	if json.Unmarshal(payload, &head) != nil {
		return ""
	}
	if head.Conversation != "" {
		return "conv:" + head.Conversation
	}
	if head.SessionID != "" {
		return "sess:" + head.SessionID
	}
	if head.User != "" {
		return "user:" + head.User
	}
	if head.Instructions != "" || len(head.System) > 0 {
		h := sha256.New()
		h.Write([]byte(head.Instructions))
		h.Write(head.System)
		return "sys:" + hex.EncodeToString(h.Sum(nil)[:8])
	}
	return ""
}

func findModelSpec(p model.AIProvider, requested string) (*model.AIModelSpec, bool) {
	if requested == "" {
		return nil, false
	}
	for i := range p.ModelCatalog {
		spec := &p.ModelCatalog[i]
		if spec.ID == requested || (spec.Alias != "" && strings.EqualFold(spec.Alias, requested)) {
			return spec, true
		}
	}
	return nil, false
}

func resolveEntryModel(e Entry, requested string) (effective string, spec *model.AIModelSpec, disabled bool) {
	target := requested
	if e.Model != "" {
		target = e.Model
	}
	if sp, ok := findModelSpec(e.Provider, target); ok {
		if sp.Disabled {
			return sp.ID, sp, true
		}
		return sp.ID, sp, false
	}
	if requested != "" && requested != target {
		if sp, ok := findModelSpec(e.Provider, requested); ok && sp.Disabled {
			return sp.ID, sp, true
		}
	}
	return target, nil, false
}

func entrySeatKey(e Entry) string {
	return e.Provider.ID + "|" + e.Model
}

func entryPricing(e Entry, spec *model.AIModelSpec) (inPrice, outPrice, cacheReadPrice, cacheWritePrice float64) {
	inPrice = e.Provider.InputPrice
	outPrice = e.Provider.OutputPrice
	cacheReadPrice = e.Provider.CacheReadPrice
	cacheWritePrice = e.Provider.CacheWritePrice
	if spec != nil {
		if spec.InputPrice > 0 {
			inPrice = spec.InputPrice
		}
		if spec.OutputPrice > 0 {
			outPrice = spec.OutputPrice
		}
		if spec.CacheReadPrice > 0 {
			cacheReadPrice = spec.CacheReadPrice
		}
		if spec.CacheWritePrice > 0 {
			cacheWritePrice = spec.CacheWritePrice
		}
	}
	return
}

func (s *Server) forward(w http.ResponseWriter, r *http.Request, p *Plan, models bool) {
	s.forwardWithAuth(w, r, p, models, authResult{})
}

func (s *Server) forwardWithAuth(w http.ResponseWriter, r *http.Request, p *Plan, models bool, auth authResult) {
	started := time.Now()
	clientProto := detectClientProtocol(r.URL.Path)
	clientID := detectClientID(r)
	log := model.AIRequest{
		Time:     started.UnixMilli(),
		Client:   inferClientLabel(r),
		Protocol: clientProto,
		Path:     r.URL.Path,
		Route:    p.Name,
		Status:   502,
	}
	if auth.keyID != "" && auth.keyName != "" {
		log.KeyName = auth.keyName
	}
	s.requests.Add(1)
	var inFlightID string
	var activeSeatKey string
	var decisionSteps []string
	defer func() {
		if log.Status >= 400 {
			s.failed.Add(1)
		}
		log.Duration = time.Since(started).Milliseconds()
		if len(decisionSteps) > 0 {
			log.DecisionSteps = decisionSteps
		}
		if !models && r.URL.Path != "/v1/messages/count_tokens" {
			s.finishInFlight(inFlightID, activeSeatKey, log.Status, log.Duration, log.First, model.AIRouteDecision{
				Time:             started.UnixMilli(),
				Client:           log.Client,
				Route:            p.Name,
				Strategy:         p.effectiveStrategy(),
				RequestedModel:   log.RequestedModel,
				SelectedProvider: log.Provider,
				SelectedModel:    log.Model,
				Attempts:         log.Attempts,
				Status:           log.Status,
				DurationMs:       log.Duration,
				FailoverReason:   log.FailoverReason,
				Steps:            decisionSteps,
			})
		} else if inFlightID != "" {
			s.finishInFlight(inFlightID, activeSeatKey, log.Status, log.Duration, log.First, model.AIRouteDecision{})
		}
		if auth.keyID != "" && !models && log.Status < 400 {
			s.recordKeyUsage(auth.keyID, log.Cost)
		}
		if s.record != nil && !models && r.URL.Path != "/v1/messages/count_tokens" {
			s.record(log)
		}
	}()

	geminiPathModel, geminiAction, isGeminiReq := parseGeminiAction(r.URL.Path)
	geminiStream := geminiAction == "streamGenerateContent"

	var rawPayload []byte
	var fields map[string]json.RawMessage
	requestedModel := geminiPathModel
	if !models {
		var err error
		rawPayload, err = io.ReadAll(http.MaxBytesReader(w, r.Body, 32<<20))
		if err != nil {
			log.Status = 413
			http.Error(w, "Cannot read request", 413)
			return
		}
		if !isGeminiReq {
			if p.Entries[0].Model != "" {
				if json.Unmarshal(rawPayload, &fields) != nil || fields == nil {
					log.Status = 400
					http.Error(w, "Invalid request", 400)
					return
				}
			}
			var head struct {
				Model string `json:"model"`
			}
			if json.Unmarshal(rawPayload, &head) == nil && len(head.Model) <= 256 && !strings.Contains(head.Model, "://") && strings.IndexFunc(head.Model, unicode.IsControl) < 0 {
				requestedModel = head.Model
			}
		}
		log.RequestedModel = requestedModel
		log.Model = requestedModel
		if statusCode, msg := s.checkKeyAllowance(auth, clientID, requestedModel, p.Name); statusCode != 0 {
			log.Status = statusCode
			http.Error(w, msg, statusCode)
			return
		}
		if condPlan, ruleName := s.matchConditionPlan(clientID, rawPayload); condPlan != nil {
			p = condPlan
			log.Route = p.Name
			decisionSteps = append(decisionSteps, fmt.Sprintf("condition match: %s -> %s", ruleName, condPlan.Entries[0].Provider.Name))
			if !isGeminiReq && p.Entries[0].Model != "" && fields == nil {
				_ = json.Unmarshal(rawPayload, &fields)
			}
		}
		if nextPayload, blocked, matched := s.applyPrivacy(rawPayload); blocked {
			log.Status = 400
			log.FailoverReason = "privacy_blocked"
			decisionSteps = append(decisionSteps, fmt.Sprintf("privacy blocked (%s)", strings.Join(matched, ", ")))
			http.Error(w, "Request blocked by privacy protection rules", 400)
			return
		} else if len(matched) > 0 {
			rawPayload = nextPayload
			if fields != nil {
				_ = json.Unmarshal(rawPayload, &fields)
			}
			decisionSteps = append(decisionSteps, fmt.Sprintf("privacy redacted (%s)", strings.Join(matched, ", ")))
		}
	}

	sessionKey := ""
	if !models && p.effectiveStrategy() == "sticky" {
		sessionKey = extractSessionKey(r, rawPayload)
	}
	order, selectSteps := s.selectEntriesDetailed(p, models, requestedModel, sessionKey)
	if !models {
		decisionSteps = append(decisionSteps, selectSteps...)
	}

	for attempt, e := range order {
		if r.Context().Err() != nil || s.lifetime.Err() != nil {
			log.Status = 499
			return
		}
		log.Provider = e.Provider.Name
		log.Attempts = attempt + 1

		effectiveModel, spec, disabled := resolveEntryModel(e, requestedModel)
		if !models && disabled {
			log.Status = 403
			decisionSteps = append(decisionSteps, fmt.Sprintf("reject %s/%s (disabled)", e.Provider.Name, effectiveModel))
			http.Error(w, "Model disabled", 403)
			return
		}
		if effectiveModel != "" {
			log.Model = effectiveModel
		}
		if !models {
			if inFlightID == "" {
				inFlightID = s.startInFlight(log.Client, p.Name, e, log.Model, attempt+1)
			} else {
				s.updateInFlight(inFlightID, activeSeatKey, e, log.Model, attempt+1)
			}
			activeSeatKey = entrySeatKey(e)
		}

		mode := determineTranslateMode(r.URL.Path, isGeminiReq, models, e.Provider.Protocol)
		attemptPayload, upstreamPath, err := buildAttemptPayload(
			mode,
			r.URL.Path,
			rawPayload,
			fields,
			e,
			effectiveModel,
			geminiPathModel,
			geminiStream,
		)
		if err != nil {
			log.Status = 400
			http.Error(w, "Invalid request", 400)
			return
		}

		resp, statusCode, done := s.sendAttempt(w, r, e, upstreamPath, attemptPayload, &log)
		if done {
			return
		}

		// Native same-protocol /v1/responses stays transparent when supported;
		// fall back to Responses -> Chat only on explicit 404/405/501 before body.
		if mode == translateNone && !models && r.URL.Path == "/v1/responses" &&
			e.Provider.Protocol == "openai" &&
			(statusCode == 404 || statusCode == 405 || statusCode == 501) {
			resp.Body.Close()
			body, _, modelName, err := translateResponsesToChatRequest(rawPayload, effectiveModel)
			if err != nil {
				log.Status = 400
				http.Error(w, "Invalid request", 400)
				return
			}
			log.Model = modelName
			mode = translateResponsesToChat
			resp, statusCode, done = s.sendAttempt(w, r, e, "/chat/completions", body, &log)
			if done {
				return
			}
		}

		if statusCode == 429 {
			cool := parseCooldownDuration(resp)
			s.markCooldown(e.Provider.ID, cool)
			decisionSteps = append(decisionSteps, fmt.Sprintf("attempt %d: %s/%s -> 429 (cooldown %ds)", attempt+1, e.Provider.Name, log.Model, int(cool.Seconds())))
		} else if !models {
			decisionSteps = append(decisionSteps, fmt.Sprintf("attempt %d: %s/%s -> %d", attempt+1, e.Provider.Name, log.Model, statusCode))
		}
		if attempt+1 < len(order) && (statusCode == 429 || statusCode == 503) {
			if statusCode == 429 {
				log.FailoverReason = "rate_limited"
			} else {
				log.FailoverReason = "unavailable"
			}
			resp.Body.Close()
			continue
		}
		defer resp.Body.Close()
		if statusCode >= 300 {
			if statusCode < 400 {
				statusCode = 502
			}
			log.Status = statusCode
			http.Error(w, http.StatusText(statusCode), statusCode)
			return
		}
		s.clearCooldown(e.Provider.ID)
		if sessionKey != "" {
			s.routes.stickyBind(sessionKey, entrySeatKey(e), s.currentTime())
		}

		if mode != translateNone {
			s.writeTranslatedResponse(w, resp, statusCode, mode, e, spec, started, &log)
			return
		}

		s.writePassthroughResponse(w, resp, statusCode, models, e, spec, started, &log)
		return
	}
}

func determineTranslateMode(path string, isGeminiReq, models bool, upstreamProto string) translateMode {
	if models {
		return translateNone
	}
	if isGeminiReq {
		switch upstreamProto {
		case "openai":
			return translateGeminiToChat
		case "anthropic":
			return translateGeminiToMessages
		default:
			return translateNone
		}
	}
	switch {
	case path == "/v1/messages" && upstreamProto == "openai":
		return translateMessagesToChat
	case path == "/v1/messages" && upstreamProto == "gemini":
		return translateMessagesToGemini
	case path == "/v1/chat/completions" && upstreamProto == "anthropic":
		return translateChatToMessages
	case path == "/v1/chat/completions" && upstreamProto == "gemini":
		return translateChatToGemini
	case path == "/v1/responses" && upstreamProto == "anthropic":
		return translateResponsesToMessages
	case path == "/v1/responses" && upstreamProto == "gemini":
		return translateResponsesToGemini
	default:
		return translateNone
	}
}

func buildAttemptPayload(
	mode translateMode,
	reqPath string,
	rawPayload []byte,
	fields map[string]json.RawMessage,
	e Entry,
	effectiveModel string,
	geminiPathModel string,
	geminiStream bool,
) ([]byte, string, error) {
	switch mode {
	case translateMessagesToChat:
		body, _, _, err := translateMessagesToChatRequest(rawPayload, effectiveModel)
		return body, "/chat/completions", err
	case translateChatToMessages:
		body, _, _, err := translateChatToMessagesRequest(rawPayload, effectiveModel)
		return body, "/messages", err
	case translateResponsesToMessages:
		body, _, _, err := translateResponsesToMessagesRequest(rawPayload, effectiveModel)
		return body, "/messages", err
	case translateGeminiToChat:
		body, _, _, err := translateGeminiToChatRequest(rawPayload, geminiPathModel, geminiStream, effectiveModel)
		return body, "/chat/completions", err
	case translateGeminiToMessages:
		chatBody, _, _, err := translateGeminiToChatRequest(rawPayload, geminiPathModel, geminiStream, effectiveModel)
		if err != nil {
			return nil, "", err
		}
		body, _, _, err := translateChatToMessagesRequest(chatBody, effectiveModel)
		return body, "/messages", err
	case translateChatToGemini:
		body, stream, modelName, err := translateChatToGeminiRequest(rawPayload, effectiveModel)
		return body, geminiUpstreamPath(modelName, stream), err
	case translateResponsesToGemini:
		chatBody, _, _, err := translateResponsesToChatRequest(rawPayload, effectiveModel)
		if err != nil {
			return nil, "", err
		}
		body, stream, modelName, err := translateChatToGeminiRequest(chatBody, effectiveModel)
		return body, geminiUpstreamPath(modelName, stream), err
	case translateMessagesToGemini:
		chatBody, _, _, err := translateMessagesToChatRequest(rawPayload, effectiveModel)
		if err != nil {
			return nil, "", err
		}
		body, stream, modelName, err := translateChatToGeminiRequest(chatBody, effectiveModel)
		return body, geminiUpstreamPath(modelName, stream), err
	default:
		if strings.HasPrefix(reqPath, "/v1beta/") {
			if geminiPathModel != "" && effectiveModel != "" && effectiveModel != geminiPathModel {
				return rawPayload, geminiUpstreamPath(effectiveModel, geminiStream), nil
			}
			return rawPayload, strings.TrimPrefix(reqPath, "/v1beta"), nil
		}
		upstreamPath := strings.TrimPrefix(reqPath, "/v1")
		if effectiveModel != "" && (fields != nil || e.Model != "" || (len(rawPayload) > 0 && e.Provider.ModelCatalog != nil)) {
			var copyFields map[string]json.RawMessage
			if fields != nil {
				copyFields = make(map[string]json.RawMessage, len(fields))
				for k, v := range fields {
					copyFields[k] = v
				}
			} else if json.Unmarshal(rawPayload, &copyFields) != nil {
				return rawPayload, upstreamPath, nil
			}
			copyFields["model"], _ = json.Marshal(effectiveModel)
			out, err := json.Marshal(copyFields)
			return out, upstreamPath, err
		}
		return rawPayload, upstreamPath, nil
	}
}

func geminiUpstreamPath(modelName string, stream bool) string {
	if stream {
		return "/models/" + modelName + ":streamGenerateContent?alt=sse"
	}
	return "/models/" + modelName + ":generateContent"
}

func (s *Server) selectEntries(p *Plan, models bool, requestedModel, sessionKey string) []Entry {
	entries, _ := s.selectEntriesDetailed(p, models, requestedModel, sessionKey)
	return entries
}

func (s *Server) selectEntriesDetailed(p *Plan, models bool, requestedModel, sessionKey string) ([]Entry, []string) {
	if models || len(p.Entries) <= 1 {
		entries := p.Entries[:min(1, len(p.Entries))]
		if models || len(entries) == 0 {
			return entries, nil
		}
		return entries, []string{fmt.Sprintf("direct %s", entries[0].Provider.Name)}
	}
	now := s.currentTime()
	steps := []string{fmt.Sprintf("strategy=%s", p.effectiveStrategy())}

	// Filter out manually paused seats when at least one unpaused member exists.
	candidates := make([]Entry, 0, len(p.Entries))
	for _, e := range p.Entries {
		if s.isSeatPaused(entrySeatKey(e)) {
			steps = append(steps, fmt.Sprintf("skip %s/%s (paused)", e.Provider.Name, e.Model))
			continue
		}
		candidates = append(candidates, e)
	}
	if len(candidates) == 0 {
		candidates = p.Entries
		steps = append(steps, "all members paused -> fallback to full pool")
	}

	seats := make([]routeSeat, len(candidates))
	for i, e := range candidates {
		exp := s.cooldownExpiry(e.Provider.ID)
		_, spec, _ := resolveEntryModel(e, requestedModel)
		inP, outP, cacheReadP, _ := entryPricing(e, spec)
		ttft, tps := s.routes.speedOf(entrySeatKey(e), now)
		resting := exp.After(now)
		if resting {
			sec := int(math.Ceil(exp.Sub(now).Seconds()))
			steps = append(steps, fmt.Sprintf("deprioritize %s/%s (cooldown %ds)", e.Provider.Name, e.Model, sec))
		}
		seats[i] = routeSeat{
			key:       entrySeatKey(e),
			weight:    max(e.Weight, 1),
			resting:   resting,
			expiry:    exp,
			ttftMs:    ttft,
			tps:       tps,
			priced:    inP > 0 || outP > 0,
			cost:      inP + outP,
			cacheCost: cacheReadP,
		}
	}

	pool := "route/" + p.ID
	var idxs []int
	switch p.effectiveStrategy() {
	case "round_robin":
		first := int((s.next.Add(1) - 1) % uint64(len(candidates)))
		idxs = orderRotatedWithCooldown(seats, first)
	case "weighted":
		best := s.routes.smoothWeightedPick(pool, seats)
		idxs = orderWeightedWithCooldown(seats, best)
	case "cost":
		idxs = orderCheapest(seats)
	case "latency":
		idxs = s.routes.orderFastest(pool, seats)
	case "sticky":
		first := int((s.next.Add(1) - 1) % uint64(len(candidates)))
		idxs = orderRotatedWithCooldown(seats, first)
		if keptKey := s.routes.stickyLookup(sessionKey, now); keptKey != "" {
			for i, seat := range seats {
				if seat.key == keptKey && !seat.resting {
					idxs = putIndexFirst(idxs, i)
					steps = append(steps, fmt.Sprintf("sticky hit %s", candidates[i].Provider.Name))
					break
				}
			}
		}
	default: // priority
		idxs = orderRotatedWithCooldown(seats, 0)
	}

	out := make([]Entry, len(idxs))
	for i, idx := range idxs {
		out[i] = candidates[idx]
	}
	return out, steps
}

func orderRotatedWithCooldown(seats []routeSeat, first int) []int {
	var awake, resting []int
	for i := 0; i < len(seats); i++ {
		idx := (first + i) % len(seats)
		if seats[idx].resting {
			resting = append(resting, idx)
		} else {
			awake = append(awake, idx)
		}
	}
	sortCoolingByExpiry(resting, seats)
	return append(awake, resting...)
}

func orderWeightedWithCooldown(seats []routeSeat, best int) []int {
	var awake, resting []int
	if best >= 0 && best < len(seats) && !seats[best].resting {
		awake = append(awake, best)
	}
	for i, seat := range seats {
		if i == best && !seat.resting {
			continue
		}
		if seat.resting {
			resting = append(resting, i)
		} else {
			awake = append(awake, i)
		}
	}
	sortCoolingByExpiry(resting, seats)
	return append(awake, resting...)
}

func (s *Server) sendAttempt(
	w http.ResponseWriter,
	r *http.Request,
	e Entry,
	upstreamPath string,
	payload []byte,
	log *model.AIRequest,
) (*http.Response, int, bool) {
	ctx := r.Context()
	var cancel context.CancelFunc
	if e.Provider.TimeoutSec > 0 {
		ctx, cancel = context.WithTimeout(ctx, time.Duration(e.Provider.TimeoutSec)*time.Second)
	}
	req, err := http.NewRequestWithContext(ctx, r.Method, e.Provider.BaseURL+upstreamPath, bytes.NewReader(payload))
	if err != nil {
		if cancel != nil {
			cancel()
		}
		log.Status = 400
		http.Error(w, "Invalid request", 400)
		return nil, 400, true
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Accept", r.Header.Get("Accept"))
	e.authorize(req, r.Header.Get("Anthropic-Version"))
	resp, err := s.client.Do(req)
	if err != nil {
		if cancel != nil {
			cancel()
		}
		// A transport error can occur after the provider accepted the request.
		// Only retry a definitive rejection, never an ambiguous disconnect.
		log.Status = 502
		if r.Context().Err() != nil {
			log.Status = 499
			return nil, 499, true
		}
		http.Error(w, "Provider unavailable", 502)
		return nil, 502, true
	}
	if cancel != nil {
		resp.Body = &cancelReadCloser{ReadCloser: resp.Body, cancel: cancel}
	}
	return resp, resp.StatusCode, false
}

type cancelReadCloser struct {
	io.ReadCloser
	cancel context.CancelFunc
}

func (c *cancelReadCloser) Close() error {
	err := c.ReadCloser.Close()
	c.cancel()
	return err
}

func (s *Server) recordUsage(e Entry, spec *model.AIModelSpec, stats usageStats, started time.Time, log *model.AIRequest) {
	if stats.reported {
		s.input.Add(stats.input)
		s.output.Add(stats.output)
		s.cacheRead.Add(stats.cacheRead)
		s.cacheWrite.Add(stats.cacheWrite)
		s.metered.Add(1)
		log.Input, log.Output = stats.input, stats.output
		log.CacheRead, log.CacheWrite = stats.cacheRead, stats.cacheWrite
		log.Metered = true

		inP, outP, cacheReadP, cacheWriteP := entryPricing(e, spec)
		log.Priced = inP > 0 && outP > 0
		if log.Priced {
			cost := (float64(log.Input)*inP + float64(log.Output)*outP) / 1e6
			if cacheReadP > 0 && log.CacheRead > 0 {
				cost += float64(log.CacheRead) * cacheReadP / 1e6
			}
			if cacheWriteP > 0 && log.CacheWrite > 0 {
				cost += float64(log.CacheWrite) * cacheWriteP / 1e6
			}
			log.Cost = cost
		}
		if log.Output > 0 {
			genMs := time.Since(started).Milliseconds() - log.First
			if genMs <= 0 {
				genMs = time.Since(started).Milliseconds()
			}
			if genMs > 0 {
				log.TokensPerSec = float64(log.Output) * 1000.0 / float64(genMs)
			}
		}
	}
	if log.First > 0 {
		s.routes.recordSpeed(entrySeatKey(e), float64(log.First), log.TokensPerSec, s.currentTime())
	}
}

func (s *Server) writePassthroughResponse(
	w http.ResponseWriter,
	resp *http.Response,
	code int,
	models bool,
	e Entry,
	spec *model.AIModelSpec,
	started time.Time,
	log *model.AIRequest,
) {
	log.Status = 502
	w.Header().Set("Content-Type", resp.Header.Get("Content-Type"))
	w.Header().Set("X-Content-Type-Options", "nosniff")
	w.WriteHeader(code)
	stream := strings.HasPrefix(resp.Header.Get("Content-Type"), "text/event-stream")
	var usage meter
	buf := make([]byte, 32<<10)
	firstByte := true
	for {
		n, err := resp.Body.Read(buf)
		if n > 0 {
			if firstByte {
				log.First = time.Since(started).Milliseconds()
				firstByte = false
			}
			if _, e := w.Write(buf[:n]); e != nil {
				log.Status = 499
				return
			}
			if stream && http.NewResponseController(w).Flush() != nil {
				log.Status = 499
				return
			}
			if !models {
				usage.feed(buf[:n], stream)
			}
		}
		if err == io.EOF {
			usage.finish()
			s.recordUsage(e, spec, usage.stats(), started, log)
			log.Status = code
			return
		}
		if err != nil {
			panic(http.ErrAbortHandler)
		}
	}
}

func (s *Server) writeTranslatedResponse(
	w http.ResponseWriter,
	resp *http.Response,
	code int,
	mode translateMode,
	e Entry,
	spec *model.AIModelSpec,
	started time.Time,
	log *model.AIRequest,
) {
	log.Status = 502
	stream := strings.HasPrefix(resp.Header.Get("Content-Type"), "text/event-stream")
	if stream {
		w.Header().Set("Content-Type", "text/event-stream")
		w.Header().Set("X-Content-Type-Options", "nosniff")
		w.WriteHeader(code)
		firstByte := func() {
			log.First = time.Since(started).Milliseconds()
		}
		var (
			stats usageStats
			err   error
		)
		switch mode {
		case translateMessagesToChat:
			in, out, met, e2 := streamChatToMessages(w, resp.Body, log.Model, firstByte)
			stats, err = usageStats{input: in, output: out, reported: met}, e2
		case translateResponsesToChat:
			in, out, met, e2 := streamChatToResponses(w, resp.Body, log.Model, firstByte)
			stats, err = usageStats{input: in, output: out, reported: met}, e2
		case translateChatToMessages:
			in, out, met, e2 := streamMessagesToChat(w, resp.Body, log.Model, firstByte)
			stats, err = usageStats{input: in, output: out, reported: met}, e2
		case translateResponsesToMessages:
			in, out, met, e2 := streamMessagesToResponses(w, resp.Body, log.Model, firstByte)
			stats, err = usageStats{input: in, output: out, reported: met}, e2
		case translateGeminiToChat:
			stats, err = streamChatToGemini(w, resp.Body, log.Model, firstByte)
		case translateGeminiToMessages:
			stats, err = streamMessagesToGemini(w, resp.Body, log.Model, firstByte)
		case translateChatToGemini:
			stats, err = streamGeminiToChat(w, resp.Body, log.Model, firstByte)
		case translateResponsesToGemini:
			stats, err = streamGeminiToResponses(w, resp.Body, log.Model, firstByte)
		case translateMessagesToGemini:
			stats, err = streamGeminiToMessages(w, resp.Body, log.Model, firstByte)
		}
		if err != nil {
			panic(http.ErrAbortHandler)
		}
		s.recordUsage(e, spec, stats, started, log)
		log.Status = code
		return
	}

	const maxResponseBytes = 32 << 20
	raw, err := io.ReadAll(io.LimitReader(resp.Body, maxResponseBytes+1))
	if err != nil || len(raw) > maxResponseBytes {
		http.Error(w, "Provider unavailable", 502)
		return
	}
	var (
		out   []byte
		stats usageStats
	)
	switch mode {
	case translateMessagesToChat:
		b, in, o, met, e2 := translateChatToMessagesResponse(raw, log.Model)
		out, stats, err = b, usageStats{input: in, output: o, reported: met}, e2
	case translateResponsesToChat:
		b, in, o, met, e2 := translateChatToResponsesResponse(raw, log.Model)
		out, stats, err = b, usageStats{input: in, output: o, reported: met}, e2
	case translateChatToMessages:
		b, in, o, met, e2 := translateMessagesToChatResponse(raw, log.Model)
		out, stats, err = b, usageStats{input: in, output: o, reported: met}, e2
	case translateResponsesToMessages:
		b, in, o, met, e2 := translateMessagesToResponsesResponse(raw, log.Model)
		out, stats, err = b, usageStats{input: in, output: o, reported: met}, e2
	case translateGeminiToChat:
		out, stats, err = translateChatToGeminiResponse(raw, log.Model)
	case translateGeminiToMessages:
		chatJSON, _, _, _, e1 := translateMessagesToChatResponse(raw, log.Model)
		if e1 != nil {
			err = e1
		} else {
			out, stats, err = translateChatToGeminiResponse(chatJSON, log.Model)
		}
	case translateChatToGemini:
		out, stats, err = translateGeminiToChatResponse(raw, log.Model)
	case translateResponsesToGemini:
		chatJSON, st, e1 := translateGeminiToChatResponse(raw, log.Model)
		if e1 != nil {
			err = e1
		} else {
			b, _, _, _, e2 := translateChatToResponsesResponse(chatJSON, log.Model)
			out, stats, err = b, st, e2
		}
	case translateMessagesToGemini:
		chatJSON, st, e1 := translateGeminiToChatResponse(raw, log.Model)
		if e1 != nil {
			err = e1
		} else {
			b, _, _, _, e2 := translateChatToMessagesResponse(chatJSON, log.Model)
			out, stats, err = b, st, e2
		}
	}
	if err != nil {
		http.Error(w, "Provider unavailable", 502)
		return
	}
	log.First = time.Since(started).Milliseconds()
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("X-Content-Type-Options", "nosniff")
	w.WriteHeader(code)
	if _, err := w.Write(out); err != nil {
		log.Status = 499
		return
	}
	s.recordUsage(e, spec, stats, started, log)
	log.Status = code
}
