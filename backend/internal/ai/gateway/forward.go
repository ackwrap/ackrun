//go:build with_ai

package gateway

import (
	"bytes"
	"encoding/json"
	"io"
	"net/http"
	"sort"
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
)

func (s *Server) forward(w http.ResponseWriter, r *http.Request, p *Plan, models bool) {
	started := time.Now()
	log := model.AIRequest{Time: started.UnixMilli(), Path: r.URL.Path, Route: p.Name, Status: 502}
	s.requests.Add(1)
	defer func() {
		if log.Status >= 400 {
			s.failed.Add(1)
		}
		log.Duration = time.Since(started).Milliseconds()
		if s.record != nil && !models && r.URL.Path != "/v1/messages/count_tokens" {
			s.record(log)
		}
	}()

	var rawPayload []byte
	var fields map[string]json.RawMessage
	if !models {
		var err error
		rawPayload, err = io.ReadAll(http.MaxBytesReader(w, r.Body, 32<<20))
		if err != nil {
			log.Status = 413
			http.Error(w, "Cannot read request", 413)
			return
		}
		if p.Entries[0].Model != "" {
			if json.Unmarshal(rawPayload, &fields) != nil || fields == nil {
				log.Status = 400
				http.Error(w, "Invalid request", 400)
				return
			}
		} else {
			var head struct {
				Model string `json:"model"`
			}
			if json.Unmarshal(rawPayload, &head) == nil && len(head.Model) <= 256 && !strings.Contains(head.Model, "://") && strings.IndexFunc(head.Model, unicode.IsControl) < 0 {
				log.Model = head.Model
			}
		}
	}

	directTranslate := translateNone
	if !models {
		proto := p.Entries[0].Provider.Protocol
		switch {
		case r.URL.Path == "/v1/messages" && proto == "openai":
			directTranslate = translateMessagesToChat
		case r.URL.Path == "/v1/chat/completions" && proto == "anthropic":
			directTranslate = translateChatToMessages
		case r.URL.Path == "/v1/responses" && proto == "anthropic":
			directTranslate = translateResponsesToMessages
		}
	}

	count := len(p.Entries)
	first := 0
	if models {
		count = 1
	} else if p.RoundRobin {
		first = int((s.next.Add(1) - 1) % uint64(count))
	}
	order := s.orderEntries(p.Entries, first, count)

	for attempt, e := range order {
		if r.Context().Err() != nil || s.lifetime.Err() != nil {
			log.Status = 499
			return
		}
		log.Provider = e.Provider.Name
		log.Attempts = attempt + 1

		mode := directTranslate
		var attemptPayload []byte
		var upstreamPath string
		switch mode {
		case translateMessagesToChat:
			body, _, modelName, err := translateMessagesToChatRequest(rawPayload, e.Model)
			if err != nil {
				log.Status = 400
				http.Error(w, "Invalid request", 400)
				return
			}
			log.Model = modelName
			attemptPayload = body
			upstreamPath = "/chat/completions"
		case translateChatToMessages:
			body, _, modelName, err := translateChatToMessagesRequest(rawPayload, e.Model)
			if err != nil {
				log.Status = 400
				http.Error(w, "Invalid request", 400)
				return
			}
			log.Model = modelName
			attemptPayload = body
			upstreamPath = "/messages"
		case translateResponsesToMessages:
			body, _, modelName, err := translateResponsesToMessagesRequest(rawPayload, e.Model)
			if err != nil {
				log.Status = 400
				http.Error(w, "Invalid request", 400)
				return
			}
			log.Model = modelName
			attemptPayload = body
			upstreamPath = "/messages"
		default:
			attemptPayload = rawPayload
			upstreamPath = strings.TrimPrefix(r.URL.Path, "/v1")
			if fields != nil {
				log.Model = e.Model
				fields["model"], _ = json.Marshal(e.Model)
				var err error
				attemptPayload, err = json.Marshal(fields)
				if err != nil {
					log.Status = 400
					http.Error(w, "Invalid request", 400)
					return
				}
			}
		}

		resp, statusCode, done := s.sendAttempt(w, r, e, upstreamPath, attemptPayload, &log)
		if done {
			return
		}

		// Native same-protocol /v1/responses stays transparent when supported;
		// only fall back to Responses -> Chat when the upstream explicitly
		// rejects /v1/responses as unsupported before any response body is sent.
		if mode == translateNone && !models && r.URL.Path == "/v1/responses" &&
			e.Provider.Protocol == "openai" &&
			(statusCode == 404 || statusCode == 405 || statusCode == 501) {
			resp.Body.Close()
			body, _, modelName, err := translateResponsesToChatRequest(rawPayload, e.Model)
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
			s.markCooldown(e.Provider.ID, parseCooldownDuration(resp))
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

		if mode != translateNone {
			s.writeTranslatedResponse(w, resp, statusCode, mode, e, started, &log)
			return
		}

		s.writePassthroughResponse(w, resp, statusCode, models, e, started, &log)
		return
	}
}

func (s *Server) sendAttempt(
	w http.ResponseWriter,
	r *http.Request,
	e Entry,
	upstreamPath string,
	payload []byte,
	log *model.AIRequest,
) (*http.Response, int, bool) {
	req, err := http.NewRequestWithContext(r.Context(), r.Method, e.Provider.BaseURL+upstreamPath, bytes.NewReader(payload))
	if err != nil {
		log.Status = 400
		http.Error(w, "Invalid request", 400)
		return nil, 400, true
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Accept", r.Header.Get("Accept"))
	e.authorize(req, r.Header.Get("Anthropic-Version"))
	resp, err := s.client.Do(req)
	if err != nil {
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
	return resp, resp.StatusCode, false
}

func (s *Server) orderEntries(entries []Entry, first, count int) []Entry {
	if count <= 1 {
		return entries[:count]
	}
	now := s.currentTime()
	type candidate struct {
		entry  Entry
		expiry time.Time
		pos    int
	}
	var ready, cooling []candidate
	for i := 0; i < count; i++ {
		e := entries[(first+i)%len(entries)]
		exp := s.cooldownExpiry(e.Provider.ID)
		if exp.After(now) {
			cooling = append(cooling, candidate{entry: e, expiry: exp, pos: i})
		} else {
			ready = append(ready, candidate{entry: e, pos: i})
		}
	}
	if len(cooling) == 0 {
		out := make([]Entry, len(ready))
		for i, c := range ready {
			out[i] = c.entry
		}
		return out
	}
	// Try cooling members last, ordered by earliest expiry so all-cooling groups
	// still have a deterministic recovery attempt.
	sort.SliceStable(cooling, func(i, j int) bool {
		return cooling[i].expiry.Before(cooling[j].expiry)
	})
	out := make([]Entry, 0, count)
	for _, c := range ready {
		out = append(out, c.entry)
	}
	for _, c := range cooling {
		out = append(out, c.entry)
	}
	return out
}

func (s *Server) recordUsage(e Entry, stats usageStats, log *model.AIRequest) {
	if !stats.reported {
		return
	}
	s.input.Add(stats.input)
	s.output.Add(stats.output)
	s.cacheRead.Add(stats.cacheRead)
	s.cacheWrite.Add(stats.cacheWrite)
	s.metered.Add(1)
	log.Input, log.Output = stats.input, stats.output
	log.CacheRead, log.CacheWrite = stats.cacheRead, stats.cacheWrite
	log.Metered = true
	log.Priced = e.Provider.InputPrice > 0 && e.Provider.OutputPrice > 0
	if log.Priced {
		log.Cost = (float64(log.Input)*e.Provider.InputPrice + float64(log.Output)*e.Provider.OutputPrice) / 1e6
	}
}

func (s *Server) writePassthroughResponse(
	w http.ResponseWriter,
	resp *http.Response,
	code int,
	models bool,
	e Entry,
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
			s.recordUsage(e, usage.stats(), log)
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
			inTok, outTok int64
			metered       bool
			err           error
		)
		switch mode {
		case translateMessagesToChat:
			inTok, outTok, metered, err = streamChatToMessages(w, resp.Body, log.Model, firstByte)
		case translateResponsesToChat:
			inTok, outTok, metered, err = streamChatToResponses(w, resp.Body, log.Model, firstByte)
		case translateChatToMessages:
			inTok, outTok, metered, err = streamMessagesToChat(w, resp.Body, log.Model, firstByte)
		case translateResponsesToMessages:
			inTok, outTok, metered, err = streamMessagesToResponses(w, resp.Body, log.Model, firstByte)
		}
		if err != nil {
			panic(http.ErrAbortHandler)
		}
		s.recordUsage(e, usageStats{input: inTok, output: outTok, reported: metered}, log)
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
		out           []byte
		inTok, outTok int64
		metered       bool
	)
	switch mode {
	case translateMessagesToChat:
		out, inTok, outTok, metered, err = translateChatToMessagesResponse(raw, log.Model)
	case translateResponsesToChat:
		out, inTok, outTok, metered, err = translateChatToResponsesResponse(raw, log.Model)
	case translateChatToMessages:
		out, inTok, outTok, metered, err = translateMessagesToChatResponse(raw, log.Model)
	case translateResponsesToMessages:
		out, inTok, outTok, metered, err = translateMessagesToResponsesResponse(raw, log.Model)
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
	s.recordUsage(e, usageStats{input: inTok, output: outTok, reported: metered}, log)
	log.Status = code
}
