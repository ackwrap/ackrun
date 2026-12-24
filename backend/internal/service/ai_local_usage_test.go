//go:build with_ai

package service

import (
	"bytes"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/ackwrap/ackrun/internal/model"
)

func localAgentTestHome(t *testing.T) string {
	t.Helper()
	home := t.TempDir()
	for _, key := range []string{"HOME", "USERPROFILE", "XDG_CACHE_HOME", "LocalAppData", "APPDATA"} {
		t.Setenv(key, home)
	}
	for _, key := range []string{"XDG_CONFIG_HOME", "CURSOR_DATA_DIR", "CURSOR_CONFIG_DIR", "CLAUDE_CONFIG_DIR", "GROK_HOME"} {
		t.Setenv(key, "")
	}
	return home
}

func TestLocalAgentReport(t *testing.T) {
	home := localAgentTestHome(t)
	dir := filepath.Join(home, ".codex", "sessions")
	if err := os.MkdirAll(dir, 0700); err != nil {
		t.Fatal(err)
	}
	write := func(name, raw string) {
		if err := os.WriteFile(filepath.Join(dir, name+".jsonl"), []byte(raw), 0600); err != nil {
			t.Fatal(err)
		}
	}
	for i := 0; i < 201; i++ {
		write(fmt.Sprintf("small-%d", i), `{"type":"session_meta","payload":{}}`)
	}
	padding := `{"type":"filler","message":"` + strings.Repeat("x", 1200000) + `"}`
	record := `{"timestamp":"2026-10-01T08:00:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":100,"cached_input_tokens":20,"output_tokens":20}}}}`
	tool := `{"type":"response_item","payload":{"type":"function_call","name":"read","arguments":"not exported"}}`
	write("long", strings.Join([]string{
		`{"type":"session_meta","payload":{"id":"long","model":"a"}}`,
		`{"type":"event_msg","payload":{"type":"user_message","message":"First question"}}`,
		padding, record, record, tool, tool, tool, padding,
		`{"type":"turn_context","payload":{"model":"b"}}`,
		`{"timestamp":"2026-10-02T08:00:00Z","type":"event_msg","payload":{"type":"token_count","info":{"model_context_window":100,"total_token_usage":{"input_tokens":190,"cached_input_tokens":50,"output_tokens":24},"last_token_usage":{"input_tokens":90,"output_tokens":4}}}}`,
	}, "\n"))
	var buf bytes.Buffer
	if err := WriteLocalAgentReport(&buf, nil, false); err != nil {
		t.Fatal(err)
	}
	if strings.Contains(buf.String(), "not exported") || strings.Contains(buf.String(), "preview_messages") {
		t.Fatal("unexpected content in summary")
	}
	var report struct{ Sessions []model.AILocalAgentSession }
	if err := json.Unmarshal(buf.Bytes(), &report); err != nil {
		t.Fatal(err)
	}
	if len(report.Sessions) != 202 {
		t.Fatalf("got %d sessions", len(report.Sessions))
	}
	for _, s := range report.Sessions {
		if s.SessionID != "long" {
			continue
		}
		if s.InputTokens != 140 || s.CacheReadTokens != 50 || s.OutputTokens != 24 || s.LastInput != 90 || s.Window != 100 || s.RepeatedTools != 3 || s.FileBytes <= 2<<20 || s.Partial {
			t.Fatalf("bad summary: %+v", s)
		}
		var seen int
		for _, u := range s.Usage {
			if u.Model == "a" && u.Input == 80 && u.Output == 20 || u.Model == "b" && u.Input == 60 && u.Output == 4 {
				seen++
			}
		}
		if seen != 2 {
			t.Fatalf("wrong per-model usage: %+v", s.Usage)
		}
		path := s.FilePath
		req, _ := json.Marshal(map[string]string{"id": "long", "path": path})
		buf.Reset()
		if err := WriteLocalAgentReport(&buf, bytes.NewReader(req), false); err != nil || !strings.Contains(buf.String(), "First question") {
			t.Fatalf("preview: %v", err)
		}
		return
	}
	t.Fatal("missing large session")
}

func TestLocalAgentCachedReport(t *testing.T) {
	home := localAgentTestHome(t)
	dir := filepath.Join(home, ".codex", "sessions")
	if err := os.MkdirAll(dir, 0700); err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(dir, "test.jsonl")
	write := func(id string) {
		body := `{"type":"session_meta","payload":{"id":"` + id + `"}}
{"type":"response_item","payload":{"type":"message","role":"assistant","content":[{"text":"private-preview"}]}}`
		if err := os.WriteFile(path, []byte(body), 0600); err != nil {
			t.Fatal(err)
		}
	}
	read := func(cached bool, want string) {
		t.Helper()
		var buf bytes.Buffer
		if err := WriteLocalAgentReport(&buf, nil, cached); err != nil {
			t.Fatal(err)
		}
		var data struct {
			Sessions []model.AILocalAgentSession
			Saved    bool
			SavedAt  int64 `json:"saved_at"`
		}
		if json.Unmarshal(buf.Bytes(), &data) != nil || (!cached && !data.Saved) || (cached && data.SavedAt <= 0) ||
			strings.Contains(buf.String(), "private-preview") || data.Sessions == nil {
			t.Fatal("invalid metadata report")
		}
		if want == "" && len(data.Sessions) != 0 || want != "" && (len(data.Sessions) != 1 || data.Sessions[0].SessionID != want) {
			t.Fatalf("unexpected sessions, expected %q", want)
		}
	}
	write("one")
	if WriteLocalAgentReport(&bytes.Buffer{}, nil, true) == nil {
		t.Fatal("cache read must not initiate a scan")
	}
	read(false, "one")
	write("updated")
	read(true, "one")
	read(false, "updated")
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	read(true, "updated")
	read(false, "")
	read(true, "")

	cache := &localFileCache{byPath: map[string]model.AILocalAgentSession{path: {FileBytes: 10}}, modified: map[string]int64{path: 42}}
	cache.read(recentFile{path: path, size: 10, modNS: 42}, func() (model.AILocalAgentSession, bool) {
		t.Fatal("unchanged file was reparsed")
		return model.AILocalAgentSession{}, false
	})
}

func TestLocalAgentResetAndStreaming(t *testing.T) {
	var c localUsageTracker
	checkpoint := func(v int64) map[string]any { return map[string]any{"input_tokens": v} }
	for _, v := range []int64{100, 100, 20, 20, 40} {
		c.codex(123, "example", map[string]any{"model_context_window": 100, "total_token_usage": checkpoint(v), "last_token_usage": checkpoint(min(v, 20))})
	}
	c.compact()
	var s model.AILocalAgentSession
	c.apply(&s)
	if s.InputTokens != 140 || s.Window != 0 || s.LastInput != 0 || s.Compactions != 1 {
		t.Fatalf("reset: %+v", s)
	}
	path := filepath.Join(t.TempDir(), "a.jsonl")
	var lines []string
	for i := 1; i <= 12; i++ {
		lines = append(lines, `{"type":"assistant","message":{"model":"x","usage":{"input_tokens":10}}}`)
	}
	for _, out := range []int{5, 6} {
		lines = append(lines, fmt.Sprintf(`{"type":"assistant","message":{"id":"one","model":"y","usage":{"output_tokens":%d}}}`, out))
	}
	lines = append(lines, "{broken")
	if err := os.WriteFile(path, []byte(strings.Join(lines, "\n")), 0600); err != nil {
		t.Fatal(err)
	}
	a, ok := parseClaudeFile(path, 1, 1, nil, 2, 200)
	if !ok || !a.Partial || a.OutputTokens != 6 || a.InputTokens != 120 {
		t.Fatalf("streaming: %+v", a)
	}
}

func TestLocalAgentClaudeContextBoundary(t *testing.T) {
	path := filepath.Join(t.TempDir(), "history.jsonl")
	read := func(tail string) model.AILocalAgentSession {
		t.Helper()
		data := `{"type":"user","sessionId":"root","message":{"content":"test"}}
{"type":"assistant","message":{"id":"m1","model":"claude-opus-4","usage":{"input_tokens":88000,"output_tokens":3}}}
{"type":"assistant","message":{"id":"m1","model":"claude-opus-4","usage":{"input_tokens":88000,"output_tokens":5}}}
{"type":"system","subtype":"compact_boundary"}
{"type":"user","isCompactSummary":true,"message":{"content":"summary"}}
` + tail
		if err := os.WriteFile(path, []byte(data), 0600); err != nil {
			t.Fatal(err)
		}
		s, ok := parseClaudeFile(path, 1, int64(len(data)), nil, 0, 100)
		if !ok || s.PeakInput != 88000 || s.OutputTokens != 5 || !s.CostKnown || s.Turns != 1 || s.Compactions != 1 {
			t.Fatalf("lost historical usage: %+v", s)
		}
		return s
	}
	if s := read(""); s.LastInput != 0 || len(s.RecentInputs) != 0 || s.InputTokens != 88000 {
		t.Fatalf("stale context after compaction: %+v", s)
	}
	if s := read(`{"type":"assistant","message":{"id":"m2","usage":{"input_tokens":40,"cache_read_input_tokens":15}}}`); s.LastInput != 55 || len(s.RecentInputs) != 1 || s.InputTokens != 88040 {
		t.Fatalf("history leaked into new context: %+v", s)
	}
}

func TestLocalAgentMetadataAndMissingMeasurements(t *testing.T) {
	path := filepath.Join(t.TempDir(), "agent.jsonl")
	meta := `{"timestamp":"2026-05-05T11:00:00Z","type":"session_meta","payload":{"id":"example","model":"one"}}`
	read := func(body string) model.AILocalAgentSession {
		t.Helper()
		if err := os.WriteFile(path, []byte(body), 0600); err != nil {
			t.Fatal(err)
		}
		s, ok := parseCodexFile(path, 2000000000000, int64(len(body)), nil, map[string]string{}, 5, 120)
		if !ok {
			t.Fatal("missing session")
		}
		return s
	}
	if s := read(meta); !s.MetadataOnly || s.UpdatedAtMs != parseFlexibleTimeMs("2026-05-05T11:00:00Z") || s.CacheReported {
		t.Fatalf("metadata: %+v", s)
	}
	if s := read(meta + "\n{"); s.MetadataOnly || !s.Partial {
		t.Fatal("truncated log cannot be classified as empty")
	}
	if s := read(meta + "\n" + `{"type":"response_item","payload":{"type":"message","role":"assistant","content":"ok"}}`); s.MetadataOnly {
		t.Fatal("assistant-only records have content")
	}
	usage := `{"type":"event_msg","payload":{"type":"token_count","info":{"model_context_window":128000,"last_token_usage":{"input_tokens":120000,"cached_input_tokens":0}}}}`
	change := `{"type":"turn_context","payload":{"model":"two"}}`
	if s := read(strings.Join([]string{meta, usage, change}, "\n")); s.Window != 0 || s.LastInput != 0 || s.PeakInput != 120000 || !s.CacheReported {
		t.Fatalf("stale context or missing zero-cache measurement: %+v", s)
	}
}
