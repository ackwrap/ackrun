//go:build with_ai

package gateway

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"strings"
	"sync"
	"time"
	"unicode"

	"github.com/ackwrap/ackrun/internal/model"
)

type translateMode int

const (
	translateNone translateMode = iota
	translateMessagesToChat
	translateMessagesToResponses
	translateResponsesToChat
	translateChatToResponses
	translateChatToMessages
	translateResponsesToMessages
	translateGeminiToChat
	translateGeminiToResponses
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
	case strings.Contains(ua, "claude-desktop") || strings.Contains(ua, "claude desktop"):
		return "claude-desktop"
	case strings.Contains(ua, "claude"):
		return "claude-code"
	case strings.Contains(ua, "antigravity") || strings.HasPrefix(ua, "agy/"):
		return "agy"
	case strings.Contains(ua, "opencode"):
		return "opencode"
	case strings.Contains(ua, "cursor"):
		return "cursor"
	case strings.Contains(ua, "copilot"):
		return "copilot"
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
	if r.Header.Get("X-Ackwrap-Client") != "" {
		switch clientID {
		case "claude":
			log.Client = "claude-code"
		case "agy":
			log.Client = "agy"
		case "codex", "opencode", "claude-desktop", "cursor", "copilot":
			log.Client = clientID
		}
	}
	if auth.keyID != "" && auth.keyName != "" {
		log.KeyID = auth.keyID
		log.KeyName = auth.keyName
	}
	s.requests.Add(1)
	var inFlightID string
	var activeSeatKey string
	var decisionSteps []string
	var detectedIntent string
	var matchedRule string
	var selectedRoutePath []string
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
				SelectedAccount:  log.AccountName,
				SelectedModel:    log.Model,
				RoutePath:        selectedRoutePath,
				DetectedIntent:   detectedIntent,
				MatchedRule:      matchedRule,
				Attempts:         log.Attempts,
				Status:           log.Status,
				DurationMs:       log.Duration,
				FailoverReason:   log.FailoverReason,
				Steps:            decisionSteps,
			})
		} else if inFlightID != "" {
			s.finishInFlight(inFlightID, activeSeatKey, log.Status, log.Duration, log.First, model.AIRouteDecision{})
		}
		if auth.keyID != "" && !models && r.URL.Path != "/v1/messages/count_tokens" && log.Status < 400 {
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
			if leaf, ok := p.FirstLeaf(); ok && leaf.Model != "" {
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
		project := strings.HasPrefix(requestedModel, ProjectModelPrefix)
		var projectAlias string
		if project {
			projectAlias = requestedModel
			target := s.projectPlan(requestedModel)
			if target == nil {
				log.Status = http.StatusConflict
				http.Error(w, "Project target unavailable", log.Status)
				return
			}
			p = target
			log.Route = p.Name
			// Apply access-key restrictions to the actual selected model or group.
			requestedModel = p.Name
			if p.Name == "" {
				leaf, _ := p.FirstLeaf()
				requestedModel = leaf.Model
			}
			decisionSteps = append(decisionSteps, "project binding")
		}
		log.RequestedModel = requestedModel
		log.Model = requestedModel
		if statusCode, msg := s.checkKeyAllowance(auth, clientID, requestedModel, p.Name); statusCode != 0 {
			log.Status = statusCode
			http.Error(w, msg, statusCode)
			return
		}
		var maskRestorer *maskRestorer
		if nextPayload, blocked, matched, restorer := s.applyPrivacyWithMask(rawPayload); blocked {
			log.Status = 400
			log.FailoverReason = "privacy_blocked"
			decisionSteps = append(decisionSteps, fmt.Sprintf("privacy blocked (%s)", strings.Join(matched, ", ")))
			http.Error(w, "Request blocked by privacy protection rules", 400)
			return
		} else if len(matched) > 0 {
			rawPayload = nextPayload
			maskRestorer = restorer
			if fields != nil {
				_ = json.Unmarshal(rawPayload, &fields)
			}
			if restorer != nil {
				decisionSteps = append(decisionSteps, fmt.Sprintf("privacy masked (%s; %d token(s) restorable)", strings.Join(matched, ", "), restorer.count()))
			} else {
				decisionSteps = append(decisionSteps, fmt.Sprintf("privacy redacted (%s)", strings.Join(matched, ", ")))
			}
		}
		if maskRestorer != nil {
			rw := newRestoringResponseWriter(w, maskRestorer)
			w = rw
			defer func() {
				if restored := rw.Finish(); restored > 0 {
					s.recordPrivacyRestored(restored)
				}
			}()
		}
		if r.URL.Path != "/v1/messages/count_tokens" {
			observeContext(&log, r.Header, rawPayload, p, projectAlias)
			if r.URL.Path == "/v1/responses/compact" && log.Context != nil {
				log.Context.CompactRequest = true
			}
		}
		isCompact := r.URL.Path == "/v1/responses/compact" || (log.Context != nil && log.Context.CompactRequest)
		if !project {
			projectHint := extractProjectHint(r, rawPayload)
			if r.URL.Path != "/v1/messages/count_tokens" {
				if intent, _, step := s.classifyIntent(r.Context(), rawPayload, auth); step != "" {
					detectedIntent = intent
					decisionSteps = append(decisionSteps, step)
				}
			}
			if condPlan, ruleName := s.matchConditionPlanContext(clientID, rawPayload, projectHint, detectedIntent, isCompact); condPlan != nil {
				p = condPlan
				matchedRule = ruleName
				log.Route = p.Name
				targetName := condPlan.Name
				if targetName == "" {
					if leaf, ok := condPlan.FirstLeaf(); ok {
						targetName = leaf.Provider.Name
					}
				}
				decisionSteps = append(decisionSteps, fmt.Sprintf("condition match: %s -> %s", ruleName, targetName))
				if !isGeminiReq && fields == nil {
					if leaf, ok := p.FirstLeaf(); ok && leaf.Model != "" {
						_ = json.Unmarshal(rawPayload, &fields)
					}
				}
			} else if detectedIntent != "" {
				cfg, intentTargets, _ := s.intentConfigSnapshot()
				if cfg.Enabled {
					if targetPlan := intentTargets[detectedIntent]; targetPlan != nil {
						p = targetPlan
						log.Route = p.Name
						targetName := targetPlan.Name
						if targetName == "" {
							if leaf, ok := targetPlan.FirstLeaf(); ok {
								targetName = leaf.Provider.Name
							}
						}
						decisionSteps = append(decisionSteps, fmt.Sprintf("intent route: %s -> %s", detectedIntent, targetName))
						if !isGeminiReq && fields == nil {
							if leaf, ok := p.FirstLeaf(); ok && leaf.Model != "" {
								_ = json.Unmarshal(rawPayload, &fields)
							}
						}
					}
				}
			}

		}
	}

	sessionKey := ""
	if !models && p.hasSticky() {
		sessionKey = extractSessionKey(r, rawPayload)
	}
	estTokens := 0
	if !models {
		estTokens = estimateRequestTokens(rawPayload, payloadHasImage(rawPayload))
	}
	eval := s.evaluatePlan(p, planEvalOptions{
		models:          models,
		requestedModel:  requestedModel,
		sessionKey:      sessionKey,
		estimatedTokens: estTokens,
		mutate:          true,
	})
	if !models {
		decisionSteps = append(decisionSteps, eval.steps...)
	}
	order := eval.ordered
	if len(order) == 0 {
		if eval.allDisabled {
			log.Status = http.StatusForbidden
			log.FailoverReason = "model_disabled"
			http.Error(w, "Model disabled", log.Status)
			return
		}
		log.Status = http.StatusServiceUnavailable
		if eval.allPaused {
			log.FailoverReason = "all_paused"
			http.Error(w, "All route members are manually paused", log.Status)
			return
		}
		log.FailoverReason = "account_unavailable"
		http.Error(w, "No active provider account", log.Status)
		return
	}

	for attempt, e := range order {
		if r.Context().Err() != nil || s.lifetime.Err() != nil {
			log.Status = 499
			return
		}
		log.Provider = e.Provider.Name
		log.Attempts = attempt + 1
		// Selection or translation may reject this target before sendAttempt.
		log.Network = nil
		log.AccountID, log.AccountName = "", ""
		log.Model = requestedModel
		selectedRoutePath = e.RoutePath
		if e.AccountID == "" && e.Accounts != nil {
			selected, ok := e.SelectAccount(s.currentTime())
			if !ok {
				log.FailoverReason = "account_unavailable"
				decisionSteps = append(decisionSteps, fmt.Sprintf("skip %s (no active account)", e.Provider.Name))
				if attempt+1 < len(order) {
					continue
				}
				log.Status = http.StatusServiceUnavailable
				http.Error(w, "No active provider account", log.Status)
				return
			}
			e = selected
		}
		log.AccountID, log.AccountName = e.AccountID, e.AccountName

		effectiveModel, spec, disabled := resolveEntryModel(e, requestedModel)
		if log.Context != nil {
			log.Context.Window = 0
			if spec != nil {
				log.Context.Window = spec.ContextWindow
			}
		}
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
			activeSeatKey = entryTargetSeatKey(e.Provider.ID, e.AccountID, log.Model)
		}

		mode := determineTranslateMode(r.URL.Path, isGeminiReq, models, e.Provider.Protocol, spec)
		attemptPayload, upstreamPath, err := buildAttemptPayload(
			mode,
			r.URL.Path,
			rawPayload,
			fields,
			e,
			spec,
			effectiveModel,
			geminiPathModel,
			geminiStream,
		)
		if err != nil {
			var compatErr *IncompatibleTranslationError
			if errors.As(err, &compatErr) {
				decisionSteps = append(decisionSteps, fmt.Sprintf("skip %s (incompatible: %s)", formatTargetLabel(e), compatErr.Feature))
				log.FailoverReason = "protocol_incompatible"
				if attempt+1 < len(order) {
					continue
				}
				log.Status = http.StatusUnprocessableEntity
				http.Error(w, compatErr.Error(), http.StatusUnprocessableEntity)
				return
			}
			log.Status = 400
			http.Error(w, "Invalid request", 400)
			return
		}

		upstreamPath, attemptPayload, err = adaptBedrockRuntimeRequest(e.Provider.BaseURL, upstreamPath, attemptPayload, effectiveModel)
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
		// fall back to Responses -> Chat only on explicit 404/405/501 before body
		// when the model has not pinned api_format="responses".
		pinnedResponses := spec != nil && strings.EqualFold(strings.TrimSpace(spec.APIFormat), "responses")
		if mode == translateNone && !models && !pinnedResponses && r.URL.Path == "/v1/responses" &&
			e.Provider.Protocol == "openai" &&
			(statusCode == 404 || statusCode == 405 || statusCode == 501) {
			resp.Body.Close()
			log.Network = nil
			body, _, modelName, err := translateResponsesToChatRequest(rawPayload, effectiveModel)
			if err != nil {
				var compatErr *IncompatibleTranslationError
				if errors.As(err, &compatErr) {
					log.FailoverReason = "protocol_incompatible"
					log.Status = http.StatusUnprocessableEntity
					http.Error(w, compatErr.Error(), http.StatusUnprocessableEntity)
					return
				}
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

		targetLabel := formatTargetLabel(e)
		sameProviderNextAccount := attempt+1 < len(order) &&
			e.AccountID != "" &&
			order[attempt+1].Provider.ID == e.Provider.ID &&
			order[attempt+1].AccountID != "" &&
			order[attempt+1].AccountID != e.AccountID
		if statusCode == 429 {
			cool := parseCooldownDuration(resp)
			s.markTargetCooldown(e.Provider.ID, e.AccountID, log.Model, cool, true)
			decisionSteps = append(decisionSteps, fmt.Sprintf("attempt %d: %s -> 429 (cooldown %ds)", attempt+1, targetLabel, int(cool.Seconds())))
		} else if statusCode == 503 {
			s.markTargetCooldown(e.Provider.ID, e.AccountID, log.Model, 15*time.Second, false)
			decisionSteps = append(decisionSteps, fmt.Sprintf("attempt %d: %s -> 503 (model cooldown 15s)", attempt+1, targetLabel))
		} else if (statusCode == 401 || statusCode == 403) && sameProviderNextAccount {
			s.markTargetCooldown(e.Provider.ID, e.AccountID, log.Model, 60*time.Second, true)
			decisionSteps = append(decisionSteps, fmt.Sprintf("attempt %d: %s -> %d (account cooldown 60s)", attempt+1, targetLabel, statusCode))
		} else if !models {
			decisionSteps = append(decisionSteps, fmt.Sprintf("attempt %d: %s -> %d", attempt+1, targetLabel, statusCode))
		}
		if attempt+1 < len(order) && (statusCode == 429 || statusCode == 503 || ((statusCode == 401 || statusCode == 403) && sameProviderNextAccount)) {
			switch statusCode {
			case 429:
				log.FailoverReason = "rate_limited"
			case 503:
				log.FailoverReason = "unavailable"
			default:
				log.FailoverReason = "auth_failed"
			}
			resp.Body.Close()
			continue
		}
		if statusCode >= 300 {
			defer resp.Body.Close()
			if statusCode < 400 {
				statusCode = 502
			}
			log.Status = statusCode
			http.Error(w, http.StatusText(statusCode), statusCode)
			return
		}
		s.clearTargetCooldown(e.Provider.ID, e.AccountID, log.Model)
		for _, pick := range e.stickyPicks {
			s.routes.stickyBind(pick.session, pick.target, s.currentTime())
		}

		if mode != translateNone {
			s.writeTranslatedResponse(r.Context(), w, resp, statusCode, mode, e, spec, started, &log)
			return
		}

		defer resp.Body.Close()
		s.writePassthroughResponse(w, resp, statusCode, models, e, spec, started, &log)
		return
	}
}

func effectiveUpstreamFormat(upstreamProto string, spec *model.AIModelSpec) string {
	if spec != nil {
		if f := strings.ToLower(strings.TrimSpace(spec.APIFormat)); f != "" {
			return f
		}
	}
	switch upstreamProto {
	case "anthropic":
		return "messages"
	case "gemini":
		return "gemini"
	default:
		return "openai"
	}
}

func determineTranslateMode(path string, isGeminiReq, models bool, upstreamProto string, spec *model.AIModelSpec) translateMode {
	if models || path == "/v1/responses/compact" {
		return translateNone
	}
	target := effectiveUpstreamFormat(upstreamProto, spec)
	if isGeminiReq {
		switch target {
		case "openai", "chat":
			return translateGeminiToChat
		case "responses":
			return translateGeminiToResponses
		case "messages":
			return translateGeminiToMessages
		default:
			return translateNone
		}
	}
	switch {
	case path == "/v1/messages" && (target == "openai" || target == "chat"):
		return translateMessagesToChat
	case path == "/v1/messages" && target == "responses":
		return translateMessagesToResponses
	case path == "/v1/messages" && target == "gemini":
		return translateMessagesToGemini
	case path == "/v1/chat/completions" && target == "responses":
		return translateChatToResponses
	case path == "/v1/chat/completions" && target == "messages":
		return translateChatToMessages
	case path == "/v1/chat/completions" && target == "gemini":
		return translateChatToGemini
	case path == "/v1/responses" && target == "chat":
		return translateResponsesToChat
	case path == "/v1/responses" && target == "messages":
		return translateResponsesToMessages
	case path == "/v1/responses" && target == "gemini":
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
	spec *model.AIModelSpec,
	effectiveModel string,
	geminiPathModel string,
	geminiStream bool,
) ([]byte, string, error) {
	if reqPath == "/v1/responses/compact" {
		target := effectiveUpstreamFormat(e.Provider.Protocol, spec)
		if target != "openai" && target != "responses" {
			return nil, "", &IncompatibleTranslationError{
				Feature: "responses_compact",
				Message: "Endpoint /v1/responses/compact requires an OpenAI Responses-compatible model or provider",
			}
		}
	}
	switch mode {
	case translateMessagesToChat:
		body, _, _, err := translateMessagesToChatRequest(rawPayload, effectiveModel)
		return body, "/chat/completions", err
	case translateMessagesToResponses:
		chatBody, _, _, err := translateMessagesToChatRequest(rawPayload, effectiveModel)
		if err != nil {
			return nil, "", err
		}
		body, _, _, err := translateChatToResponsesRequest(chatBody, effectiveModel)
		return body, "/responses", err
	case translateResponsesToChat:
		body, _, _, err := translateResponsesToChatRequest(rawPayload, effectiveModel)
		return body, "/chat/completions", err
	case translateChatToResponses:
		body, _, _, err := translateChatToResponsesRequest(rawPayload, effectiveModel)
		return body, "/responses", err
	case translateChatToMessages:
		body, _, _, err := translateChatToMessagesRequest(rawPayload, effectiveModel)
		return body, "/messages", err
	case translateResponsesToMessages:
		body, _, _, err := translateResponsesToMessagesRequest(rawPayload, effectiveModel)
		return body, "/messages", err
	case translateGeminiToChat:
		body, _, _, err := translateGeminiToChatRequest(rawPayload, geminiPathModel, geminiStream, effectiveModel)
		return body, "/chat/completions", err
	case translateGeminiToResponses:
		chatBody, _, _, err := translateGeminiToChatRequest(rawPayload, geminiPathModel, geminiStream, effectiveModel)
		if err != nil {
			return nil, "", err
		}
		body, _, _, err := translateChatToResponsesRequest(chatBody, effectiveModel)
		return body, "/responses", err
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
	eval := s.evaluatePlan(p, planEvalOptions{
		models:         models,
		requestedModel: requestedModel,
		sessionKey:     sessionKey,
		mutate:         true,
	})
	return eval.ordered, eval.steps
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
	log.Network = &model.AINetworkTrace{}
	ctx := WithNetworkTrace(r.Context(), log.Network)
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
	err = e.authorizeRequest(ctx, req, payload, r.Header.Get("Anthropic-Version"))
	var resp *http.Response
	if err == nil {
		resp, err = e.do(&s.client, req)
	} else if NetworkErrorCode(err) == "" {
		if cancel != nil {
			cancel()
		}
		log.Status = 401
		http.Error(w, "Provider authentication failed", 401)
		return nil, 401, true
	}
	if err != nil {
		if code := NetworkErrorCode(err); code != "" {
			log.Network.Error = code
		}
		if cancel != nil {
			cancel()
		}
		// A transport error can occur after the provider accepted the request.
		// Only retry a definitive rejection, never an ambiguous disconnect.
		log.Status = 502
		if r.Context().Err() != nil || errors.Is(err, context.Canceled) {
			log.Status = 499
			return nil, 499, true
		}
		if errors.Is(err, ErrExitUnavailable) {
			http.Error(w, "AI network exit unavailable", http.StatusBadGateway)
			return nil, 502, true
		}
		if code := NetworkErrorCode(err); code != "" {
			http.Error(w, code, http.StatusBadGateway)
			return nil, 502, true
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
	if ctx := log.Context; ctx != nil {
		ctx.InputKnown, ctx.OutputKnown = stats.inputKnown, stats.outputKnown
		ctx.ReadKnown, ctx.WriteKnown = stats.readKnown, stats.writeKnown
		ctx.Compacted = stats.compacted
	}
	if stats.reported {
		billUsage(e, spec, stats, log)
		if log.Context != nil && log.Context.InputKnown {
			calibrateParts(log.Context.Parts, log.Input+log.CacheRead+log.CacheWrite)
		}
		s.input.Add(log.Input)
		s.output.Add(log.Output)
		s.cacheRead.Add(log.CacheRead)
		s.cacheWrite.Add(log.CacheWrite)
		s.metered.Add(1)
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
		now := s.currentTime()
		s.routes.recordSpeed(entrySeatKey(e), float64(log.First), log.TokensPerSec, now)
		if e.AccountID != "" {
			s.routes.recordSpeed(entryTargetSeatKey(e.Provider.ID, e.AccountID, log.Model), float64(log.First), log.TokensPerSec, now)
		}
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
	ctx context.Context,
	w http.ResponseWriter,
	resp *http.Response,
	code int,
	mode translateMode,
	e Entry,
	spec *model.AIModelSpec,
	started time.Time,
	log *model.AIRequest,
) {
	closeBody := sync.OnceFunc(func() { _ = resp.Body.Close() })
	defer closeBody()
	log.Status = 502
	stream := strings.HasPrefix(resp.Header.Get("Content-Type"), "text/event-stream")
	if stream {
		w.Header().Set("Content-Type", "text/event-stream")
		w.Header().Set("X-Content-Type-Options", "nosniff")
		responsesStream := mode == translateMessagesToResponses || mode == translateGeminiToResponses || mode == translateChatToResponses
		if !responsesStream {
			w.WriteHeader(code)
		}
		sent := false
		firstByte := func() {
			if responsesStream && !sent {
				w.WriteHeader(code)
			}
			sent = true
			log.First = time.Since(started).Milliseconds()
		}
		var err error
		var upstream meter
		source := io.TeeReader(resp.Body, &upstream)
		switch mode {
		case translateMessagesToChat:
			_, _, _, err = streamChatToMessages(w, source, log.Model, firstByte)
		case translateMessagesToResponses:
			err = viaResponsesChat(source, closeBody, log.Model, func(chat io.Reader) error {
				_, _, _, err := streamChatToMessages(w, chat, log.Model, firstByte)
				return err
			})
		case translateResponsesToChat:
			_, _, _, err = streamChatToResponses(w, source, log.Model, firstByte)
		case translateChatToResponses:
			err = streamResponsesToChat(w, source, log.Model, firstByte)
		case translateChatToMessages:
			_, _, _, err = streamMessagesToChat(w, source, log.Model, firstByte)
		case translateResponsesToMessages:
			_, _, _, err = streamMessagesToResponses(w, source, log.Model, firstByte)
		case translateGeminiToChat:
			_, err = streamChatToGemini(w, source, log.Model, firstByte)
		case translateGeminiToResponses:
			err = viaResponsesChat(source, closeBody, log.Model, func(chat io.Reader) error {
				_, err := streamChatToGemini(w, chat, log.Model, firstByte)
				return err
			})
		case translateGeminiToMessages:
			_, err = streamMessagesToGemini(w, source, log.Model, firstByte)
		case translateChatToGemini:
			_, err = streamGeminiToChat(w, source, log.Model, firstByte)
		case translateResponsesToGemini:
			_, err = streamGeminiToResponses(w, source, log.Model, firstByte)
		case translateMessagesToGemini:
			_, err = streamGeminiToMessages(w, source, log.Model, firstByte)
		}
		if err != nil {
			if ctx.Err() != nil || errors.Is(err, context.Canceled) {
				log.Status = 499
			} else if responsesStream && !sent {
				w.Header().Del("Content-Type")
				http.Error(w, "Invalid upstream stream", http.StatusBadGateway)
				return
			}
			panic(http.ErrAbortHandler)
		}
		upstream.finish()
		s.recordUsage(e, spec, upstream.stats(), started, log)
		log.Status = code
		return
	}

	const maxResponseBytes = 32 << 20
	raw, err := io.ReadAll(io.LimitReader(resp.Body, maxResponseBytes+1))
	if err != nil || len(raw) > maxResponseBytes {
		http.Error(w, "Provider unavailable", 502)
		return
	}
	var out []byte
	var upstream meter
	upstream.feed(raw, false)
	upstream.finish()
	switch mode {
	case translateMessagesToChat:
		out, _, _, _, err = translateChatToMessagesResponse(raw, log.Model)
	case translateMessagesToResponses:
		chatJSON, e1 := translateResponsesToChatResponse(raw, log.Model)
		if e1 != nil {
			err = e1
		} else {
			out, _, _, _, err = translateChatToMessagesResponse(chatJSON, log.Model)
		}
	case translateResponsesToChat:
		out, _, _, _, err = translateChatToResponsesResponse(raw, log.Model)
	case translateChatToResponses:
		out, err = translateResponsesToChatResponse(raw, log.Model)
	case translateChatToMessages:
		out, _, _, _, err = translateMessagesToChatResponse(raw, log.Model)
	case translateResponsesToMessages:
		out, _, _, _, err = translateMessagesToResponsesResponse(raw, log.Model)
	case translateGeminiToChat:
		out, _, err = translateChatToGeminiResponse(raw, log.Model)
	case translateGeminiToResponses:
		chatJSON, e1 := translateResponsesToChatResponse(raw, log.Model)
		if e1 != nil {
			err = e1
		} else {
			out, _, err = translateChatToGeminiResponse(chatJSON, log.Model)
		}
	case translateGeminiToMessages:
		chatJSON, _, _, _, e1 := translateMessagesToChatResponse(raw, log.Model)
		if e1 != nil {
			err = e1
		} else {
			out, _, err = translateChatToGeminiResponse(chatJSON, log.Model)
		}
	case translateChatToGemini:
		out, _, err = translateGeminiToChatResponse(raw, log.Model)
	case translateResponsesToGemini:
		chatJSON, _, e1 := translateGeminiToChatResponse(raw, log.Model)
		if e1 != nil {
			err = e1
		} else {
			out, _, _, _, err = translateChatToResponsesResponse(chatJSON, log.Model)
		}
	case translateMessagesToGemini:
		chatJSON, _, e1 := translateGeminiToChatResponse(raw, log.Model)
		if e1 != nil {
			err = e1
		} else {
			out, _, _, _, err = translateChatToMessagesResponse(chatJSON, log.Model)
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
	s.recordUsage(e, spec, upstream.stats(), started, log)
	log.Status = code
}
