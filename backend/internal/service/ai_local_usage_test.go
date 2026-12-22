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

func TestLocalAgentReport(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	t.Setenv("USERPROFILE", home)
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
	if err := WriteLocalAgentReport(&buf, nil); err != nil {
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
		if err := WriteLocalAgentReport(&buf, bytes.NewReader(req)); err != nil || !strings.Contains(buf.String(), "First question") {
			t.Fatalf("preview: %v", err)
		}
		return
	}
	t.Fatal("missing large session")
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
