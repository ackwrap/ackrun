//go:build with_ai

package gateway

// Responses over WebSocket adapted from yetone/magpie
// internal/gateway/responses_ws.go at commit
// f1ba51c1bd1151756d1f9b7c79ba2ed0ed2c4335 (MIT, see AI-Gateway-LICENSE.txt),
// using Ackwrap's pinned gorilla/websocket dependency instead of adding a new
// WebSocket package.

import (
	"bytes"
	"encoding/json"
	"net/http"
	"strings"
	"sync"
	"time"

	"github.com/gorilla/websocket"
)

const (
	wsResponsesKeepTurns = 2
	wsResponsesMaxFrame  = 32 << 20
)

var responsesWSUpgrader = websocket.Upgrader{
	ReadBufferSize:  32 << 10,
	WriteBufferSize: 32 << 10,
	CheckOrigin: func(r *http.Request) bool {
		return r.Header.Get("Origin") == ""
	},
}

type wsHeldTurn struct {
	id    string
	items []json.RawMessage
}

func wantsResponsesWebSocket(r *http.Request) bool {
	return r.Method == http.MethodGet &&
		r.URL.Path == "/v1/responses" &&
		strings.EqualFold(r.Header.Get("Upgrade"), "websocket")
}

func (s *Server) serveResponsesWebSocket(w http.ResponseWriter, r *http.Request) {
	conn, err := responsesWSUpgrader.Upgrade(w, r, nil)
	if err != nil {
		return
	}
	defer conn.Close()
	conn.SetReadLimit(wsResponsesMaxFrame)

	stopClose := make(chan struct{})
	go func() {
		select {
		case <-s.lifetime.Done():
			_ = conn.WriteControl(
				websocket.CloseMessage,
				websocket.FormatCloseMessage(websocket.CloseGoingAway, "gateway stopped"),
				time.Now().Add(2*time.Second),
			)
			_ = conn.Close()
		case <-stopClose:
		}
	}()
	defer close(stopClose)

	var writeMu sync.Mutex
	writeText := func(payload []byte) error {
		writeMu.Lock()
		defer writeMu.Unlock()
		_ = conn.SetWriteDeadline(time.Now().Add(30 * time.Second))
		return conn.WriteMessage(websocket.TextMessage, payload)
	}
	writeError := func(code, message string) {
		raw, _ := json.Marshal(map[string]any{
			"type": "error",
			"error": map[string]any{
				"type":    "invalid_request_error",
				"code":    code,
				"message": message,
			},
		})
		_ = writeText(raw)
	}

	var turns []wsHeldTurn
	for {
		msgType, frame, err := conn.ReadMessage()
		if err != nil {
			return
		}
		if msgType != websocket.TextMessage {
			continue
		}
		var body map[string]json.RawMessage
		if json.Unmarshal(frame, &body) != nil || body == nil {
			writeError("invalid_json", "Invalid WebSocket JSON frame")
			continue
		}
		var frameType string
		if rawType, ok := body["type"]; ok {
			_ = json.Unmarshal(rawType, &frameType)
		}
		if frameType != "" && frameType != "response.create" {
			writeError("unsupported_event", "Unsupported WebSocket event type")
			continue
		}
		delete(body, "type")

		// Expand previous_response_id from this socket's held turns so the
		// downstream HTTP /v1/responses handler receives the full conversation.
		var prevID string
		if rawPrev, ok := body["previous_response_id"]; ok {
			_ = json.Unmarshal(rawPrev, &prevID)
			delete(body, "previous_response_id")
		}
		var combinedInput []json.RawMessage
		if prevID != "" {
			found := false
			for _, t := range turns {
				if t.id == prevID {
					combinedInput = append(combinedInput, t.items...)
					found = true
					break
				}
			}
			if !found {
				writeError("previous_response_not_found", "Previous response ID not found on this socket")
				continue
			}
		}
		curInputItems, err := normalizeWSInputItems(body["input"])
		if err != nil {
			writeError("invalid_input", "Invalid input payload")
			continue
		}
		combinedInput = append(combinedInput, curInputItems...)
		if len(combinedInput) > 0 {
			rawInput, _ := json.Marshal(combinedInput)
			body["input"] = rawInput
		}
		body["stream"] = json.RawMessage("true")

		httpPayload, err := json.Marshal(body)
		if err != nil {
			writeError("invalid_request", "Cannot encode request")
			continue
		}

		subReq := r.Clone(r.Context())
		subReq.Method = http.MethodPost
		subReq.URL.Path = "/v1/responses"
		subReq.Body = &bytesReadCloser{Reader: bytes.NewReader(httpPayload)}
		subReq.ContentLength = int64(len(httpPayload))
		subReq.Header = r.Header.Clone()
		subReq.Header.Set("Content-Type", "application/json")
		subReq.Header.Set("Accept", "text/event-stream")
		subReq.Header.Del("Upgrade")
		subReq.Header.Del("Connection")

		emitter := &wsSSEWriter{
			header: make(http.Header),
			send:   writeText,
		}
		// Each turn is a POST, so a live binding change, rotation or limit
		// takes effect without waiting for a new socket.
		s.ServeHTTP(emitter, subReq)
		emitter.finish()

		if emitter.status >= 400 {
			writeError("upstream_error", strings.TrimSpace(emitter.errBuf.String()))
			continue
		}
		if emitter.completedID != "" {
			nextItems := append([]json.RawMessage(nil), combinedInput...)
			nextItems = append(nextItems, emitter.completedOutput...)
			turns = append(turns, wsHeldTurn{id: emitter.completedID, items: nextItems})
			if len(turns) > wsResponsesKeepTurns {
				turns = turns[len(turns)-wsResponsesKeepTurns:]
			}
		}
	}
}

type bytesReadCloser struct {
	*bytes.Reader
}

func (*bytesReadCloser) Close() error { return nil }

func normalizeWSInputItems(raw json.RawMessage) ([]json.RawMessage, error) {
	if len(raw) == 0 || string(raw) == "null" {
		return nil, nil
	}
	var plain string
	if json.Unmarshal(raw, &plain) == nil {
		item, _ := json.Marshal(map[string]any{
			"type":    "message",
			"role":    "user",
			"content": plain,
		})
		return []json.RawMessage{item}, nil
	}
	var arr []json.RawMessage
	if err := json.Unmarshal(raw, &arr); err != nil {
		return nil, err
	}
	return arr, nil
}

// wsSSEWriter adapts HTTP SSE writes from Server.forward into WebSocket text
// frames and captures response.completed output for previous_response_id turns.
type wsSSEWriter struct {
	header          http.Header
	status          int
	send            func([]byte) error
	lineBuf         bytes.Buffer
	eventData       bytes.Buffer
	errBuf          bytes.Buffer
	completedID     string
	completedOutput []json.RawMessage
}

func (w *wsSSEWriter) Header() http.Header { return w.header }

func (w *wsSSEWriter) WriteHeader(code int) {
	if w.status == 0 {
		w.status = code
	}
}

func (w *wsSSEWriter) Flush() {}

func (w *wsSSEWriter) Write(p []byte) (int, error) {
	if w.status == 0 {
		w.status = http.StatusOK
	}
	if w.status >= 400 {
		w.errBuf.Write(p)
		return len(p), nil
	}
	if !strings.HasPrefix(w.header.Get("Content-Type"), "text/event-stream") {
		w.eventData.Write(p)
		return len(p), nil
	}
	for _, b := range p {
		if b == '\n' {
			line := bytes.TrimSuffix(w.lineBuf.Bytes(), []byte{'\r'})
			if err := w.handleSSELine(line); err != nil {
				return 0, err
			}
			w.lineBuf.Reset()
		} else {
			w.lineBuf.WriteByte(b)
		}
	}
	return len(p), nil
}

func (w *wsSSEWriter) handleSSELine(line []byte) error {
	if len(line) == 0 {
		return w.flushEvent()
	}
	if bytes.HasPrefix(line, []byte("data:")) {
		payload := bytes.TrimPrefix(line[5:], []byte(" "))
		if w.eventData.Len() > 0 {
			w.eventData.WriteByte('\n')
		}
		w.eventData.Write(payload)
	}
	return nil
}

func (w *wsSSEWriter) flushEvent() error {
	if w.eventData.Len() == 0 {
		return nil
	}
	data := bytes.TrimSpace(w.eventData.Bytes())
	w.eventData.Reset()
	if len(data) == 0 || bytes.Equal(data, []byte("[DONE]")) {
		return nil
	}
	w.captureCompleted(data)
	return w.send(append([]byte(nil), data...))
}

func (w *wsSSEWriter) captureCompleted(data []byte) {
	var ev struct {
		Type     string `json:"type"`
		Response *struct {
			ID     string            `json:"id"`
			Output []json.RawMessage `json:"output"`
		} `json:"response"`
	}
	if json.Unmarshal(data, &ev) != nil || ev.Response == nil {
		return
	}
	if ev.Type == "response.completed" || ev.Type == "response.incomplete" {
		w.completedID = ev.Response.ID
		w.completedOutput = ev.Response.Output
	}
}

func (w *wsSSEWriter) finish() {
	if w.status >= 400 {
		return
	}
	if w.lineBuf.Len() > 0 {
		_ = w.handleSSELine(bytes.TrimSuffix(w.lineBuf.Bytes(), []byte{'\r'}))
		w.lineBuf.Reset()
	}
	if w.eventData.Len() > 0 {
		if strings.HasPrefix(w.header.Get("Content-Type"), "text/event-stream") {
			_ = w.flushEvent()
		} else {
			// Non-streaming JSON fallback: wrap as a single response.completed event.
			raw := bytes.TrimSpace(w.eventData.Bytes())
			w.eventData.Reset()
			if len(raw) > 0 {
				wrapped, err := json.Marshal(map[string]any{
					"type":     "response.completed",
					"response": json.RawMessage(raw),
				})
				if err == nil {
					w.captureCompleted(wrapped)
					_ = w.send(wrapped)
				}
			}
		}
	}
}
