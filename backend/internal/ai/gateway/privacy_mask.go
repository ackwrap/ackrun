//go:build with_ai

package gateway

import (
	"bytes"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"net/http"
	"strings"
)

// maskRestorer holds an ephemeral, per-request placeholder-to-original map used
// exclusively in memory during a single HTTP exchange. It is never persisted,
// logged, or returned in telemetry.
type maskRestorer struct {
	prefix        string // e.g. "[[ACKM_a1b2_"
	maxTokenLen   int
	rawToToken    map[string]string
	tokenToRaw    map[string]string
	tokenToJSON   map[string]string
	nextSeq       int
	restoredCount int
}

func newMaskRestorer() *maskRestorer {
	var b [2]byte
	_, _ = rand.Read(b[:])
	prefix := fmt.Sprintf("[[ACKM_%s_", hex.EncodeToString(b[:]))
	return &maskRestorer{
		prefix:      prefix,
		rawToToken:  make(map[string]string),
		tokenToRaw:  make(map[string]string),
		tokenToJSON: make(map[string]string),
	}
}

func (m *maskRestorer) tokenFor(raw string) string {
	if tok, ok := m.rawToToken[raw]; ok {
		return tok
	}
	m.nextSeq++
	tok := fmt.Sprintf("%s%d]]", m.prefix, m.nextSeq)
	m.rawToToken[raw] = tok
	m.tokenToRaw[tok] = raw
	m.tokenToJSON[tok] = jsonEscapeStringContent(raw)
	if len(tok) > m.maxTokenLen {
		m.maxTokenLen = len(tok)
	}
	return tok
}

func (m *maskRestorer) count() int {
	if m == nil {
		return 0
	}
	return len(m.tokenToRaw)
}

// RestorePlain replaces placeholders with raw original strings (used in local
// text previews).
func (m *maskRestorer) RestorePlain(s string) string {
	if m == nil || len(m.tokenToRaw) == 0 || !strings.Contains(s, m.prefix) {
		return s
	}
	out := s
	for tok, orig := range m.tokenToRaw {
		if strings.Contains(out, tok) {
			out = strings.ReplaceAll(out, tok, orig)
		}
	}
	return out
}

// jsonEscapeStringContent returns the JSON-encoded content of s without the
// surrounding quotes so inserting it into an existing JSON string literal
// preserves valid JSON syntax even when original secrets contain newlines or
// quotes.
func jsonEscapeStringContent(s string) string {
	b, err := json.Marshal(s)
	if err != nil || len(b) < 2 {
		return s
	}
	return string(b[1 : len(b)-1])
}

// maskStreamReplacer incrementally replaces placeholders across arbitrary chunk
// boundaries within a single document by holding back only a
// tiny trailing window that could be a partial placeholder prefix.
type maskStreamReplacer struct {
	restorer *maskRestorer
	pending  []byte
	restored int
}

func newMaskStreamReplacer(r *maskRestorer) *maskStreamReplacer {
	return &maskStreamReplacer{restorer: r}
}

func (sr *maskStreamReplacer) Feed(chunk []byte) []byte {
	if sr == nil || sr.restorer == nil || len(sr.restorer.tokenToJSON) == 0 {
		return chunk
	}
	if len(chunk) == 0 {
		return nil
	}
	buf := append(sr.pending, chunk...)
	buf = sr.replaceComplete(buf)

	hold := sr.holdbackIndex(buf)
	if hold < len(buf) {
		sr.pending = append([]byte(nil), buf[hold:]...)
		return buf[:hold]
	}
	sr.pending = nil
	return buf
}

func (sr *maskStreamReplacer) Flush() []byte {
	if sr == nil || len(sr.pending) == 0 {
		return nil
	}
	out := sr.replaceComplete(sr.pending)
	sr.pending = nil
	return out
}

func (sr *maskStreamReplacer) replaceComplete(buf []byte) []byte {
	prefix := []byte(sr.restorer.prefix)
	if !bytes.Contains(buf, prefix) {
		return buf
	}
	s := string(buf)
	for tok, escaped := range sr.restorer.tokenToJSON {
		if c := strings.Count(s, tok); c > 0 {
			s = strings.ReplaceAll(s, tok, escaped)
			sr.restored += c
		}
	}
	return []byte(s)
}

func (sr *maskStreamReplacer) holdbackIndex(buf []byte) int {
	n := len(buf)
	if n == 0 {
		return 0
	}
	prefix := []byte(sr.restorer.prefix)
	maxLen := sr.restorer.maxTokenLen
	if maxLen < len(prefix)+4 {
		maxLen = len(prefix) + 4
	}
	windowStart := n - (maxLen - 1)
	if windowStart < 0 {
		windowStart = 0
	}
	// If the tail contains the full prefix without a closing "]]", hold from it.
	if idx := bytes.LastIndex(buf[windowStart:], prefix); idx >= 0 {
		absIdx := windowStart + idx
		if !bytes.Contains(buf[absIdx+len(prefix):], []byte("]]")) {
			return absIdx
		}
	}
	// Otherwise check if the very end matches a non-empty strict prefix of prefix.
	maxPref := len(prefix) - 1
	if maxPref > n {
		maxPref = n
	}
	for k := maxPref; k > 0; k-- {
		if bytes.Equal(buf[n-k:], prefix[:k]) {
			return n - k
		}
	}
	return n
}

// restoringResponseWriter wraps an http.ResponseWriter so that both passthrough
// and translated (JSON or SSE) responses automatically restore masked tokens
// before bytes reach the client.
type restoringResponseWriter struct {
	http.ResponseWriter
	replacer   *maskStreamReplacer
	events     *maskEventStream
	statusCode int
	headerSent bool
	enabled    bool
}

func newRestoringResponseWriter(w http.ResponseWriter, r *maskRestorer) *restoringResponseWriter {
	return &restoringResponseWriter{
		ResponseWriter: w,
		replacer:       newMaskStreamReplacer(r),
		statusCode:     http.StatusOK,
	}
}

func (rw *restoringResponseWriter) Unwrap() http.ResponseWriter {
	return rw.ResponseWriter
}

func (rw *restoringResponseWriter) WriteHeader(code int) {
	if rw.headerSent {
		return
	}
	rw.headerSent = true
	rw.statusCode = code
	// Only restore on successful model responses; avoid mangling error bodies.
	rw.enabled = code >= 200 && code < 300
	if rw.enabled {
		rw.Header().Del("Content-Length")
		if strings.HasPrefix(rw.Header().Get("Content-Type"), "text/event-stream") {
			rw.events = &maskEventStream{out: rw.ResponseWriter, replacer: rw.replacer}
		}
	}
	rw.ResponseWriter.WriteHeader(code)
}

func (rw *restoringResponseWriter) Write(p []byte) (int, error) {
	if !rw.headerSent {
		rw.WriteHeader(http.StatusOK)
	}
	if !rw.enabled {
		return rw.ResponseWriter.Write(p)
	}
	if rw.events != nil {
		return rw.events.Write(p)
	}
	out := rw.replacer.Feed(p)
	if len(out) > 0 {
		if _, err := rw.ResponseWriter.Write(out); err != nil {
			return 0, err
		}
	}
	return len(p), nil
}

func (rw *restoringResponseWriter) Flush() {
	if fl, ok := rw.ResponseWriter.(http.Flusher); ok {
		fl.Flush()
	}
}

func (rw *restoringResponseWriter) Finish() int {
	if rw == nil || !rw.enabled {
		return 0
	}
	if rw.events != nil {
		_ = rw.events.finish()
		return rw.replacer.restored
	}
	if tail := rw.replacer.Flush(); len(tail) > 0 {
		_, _ = rw.ResponseWriter.Write(tail)
		if fl, ok := rw.ResponseWriter.(http.Flusher); ok {
			fl.Flush()
		}
	}
	return rw.replacer.restored
}
