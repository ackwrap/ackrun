//go:build with_ai

package service

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/ackwrap/ackrun/internal/model"
	"google.golang.org/protobuf/encoding/protowire"
)

func TestDesktopGrokIndexAndPreview(t *testing.T) {
	home := localAgentTestHome(t)
	t.Setenv("GROK_HOME", filepath.Join(home, "grok-home"))
	paths := desktopPaths(home)
	dir := filepath.Join(paths.grok, "%2Fproject", "fork")
	if err := os.MkdirAll(dir, 0700); err != nil {
		t.Fatal(err)
	}
	write := func(name, body string) {
		t.Helper()
		if err := os.WriteFile(filepath.Join(dir, name), []byte(body), 0600); err != nil {
			t.Fatal(err)
		}
	}
	const summary = `{"info":{"id":"fork","cwd":"/project"},"parent_session_id":"original","created_at":"2026-01-01T00:00:00.800Z","current_model_id":"grok-4.7","generated_title":"Initial"}`
	write("summary.json", summary)
	write("updates.jsonl", `{"timestamp":1767225599,"params":{"update":{"sessionUpdate":"turn_completed","usage":{"inputTokens":99999}}}}
{"timestamp":1767225600,"params":{"update":{"sessionUpdate":"user_message_chunk","content":{"type":"text","text":"hello "}}}}
{"timestamp":1767225600,"params":{"update":{"sessionUpdate":"user_message_chunk","content":{"type":"text","text":"world"}}}}
{"timestamp":1767225601,"params":{"update":{"sessionUpdate":"tool_call"}}}
{"timestamp":1767225601,"params":{"update":{"sessionUpdate":"tool_call_update"}}}
{"timestamp":1767225602,"params":{"update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"done"}}}}
{"timestamp":1767225602,"params":{"update":{"sessionUpdate":"usage_update","used":8200,"size":10000}}}
{"timestamp":1767225603000,"params":{"update":{"sessionUpdate":"turn_completed","usage":{"inputTokens":123456,"modelUsage":{"grok-4.7":{"inputTokens":50000,"cachedReadTokens":40000,"cacheCreationTokens":100,"outputTokens":10},"mini":{"inputTokens":200}}}}}}
{"timestamp":1767225604,"params":{"update":{"sessionUpdate":"turn_completed","usage":{"inputTokens":200,"outputTokens":40}}}}
{"timestamp":1767230000,"params":{"update":{"sessionUpdate":"hook_execution"}}}`)
	cache := &localFileCache{desktop: paths, modified: map[string]int64{}}
	ctx := context.Background()
	items := scanIndexedAgents(ctx, []string{home}, 100, cache)
	if len(items) != 1 {
		t.Fatalf("expected one session, got %d", len(items))
	}
	s := items[0]
	if s.Title != "Initial" || s.ProjectName != "project" || s.Client != "grok" || s.Turns != 1 ||
		s.ToolCalls != 1 || s.InputTokens != 10300 || s.OutputTokens != 50 || s.CacheReadTokens != 40000 ||
		s.CacheWriteTokens != 100 || s.LastInput != 8200 || s.Window != 10000 || s.PeakInput != 8200 ||
		len(s.Models) != 2 || s.UpdatedAtMs != 1767225604000 || len(s.PreviewMessages) > 0 || s.Partial {
		t.Fatalf("unexpected indexed totals %+v", s)
	}
	cache.byPath = map[string]model.AILocalAgentSession{s.FilePath: s}
	write("summary.json", strings.Replace(summary, "Initial", "Changed", 1))
	if next := scanGrok(ctx, cache); len(next) != 1 || next[0].Title != "Changed" {
		t.Fatal("summary-only change not indexed")
	}
	msgs, ok := paths.preview(ctx, home, "fork", s.FilePath)
	if !ok || len(msgs) != 2 || msgs[0].Text != "hello world" || msgs[1].Text != "done" {
		t.Fatalf("unexpected transcript %+v", msgs)
	}
	if _, ok := paths.preview(ctx, home, "another", s.FilePath); ok {
		t.Fatal("wrong session opened")
	}
}

func TestLocalAgentDesktopSources(t *testing.T) {
	home := localAgentTestHome(t)
	t.Setenv("CURSOR_DATA_DIR", filepath.Join(home, "data"))
	t.Setenv("CLAUDE_CONFIG_DIR", filepath.Join(home, "profile"))
	p := desktopPaths(home)
	write := func(path, body string) {
		t.Helper()
		if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(body), 0600); err != nil {
			t.Fatal(err)
		}
	}
	parent := `{"type":"user","sessionId":"main","message":{"content":"question"}}
{"type":"ai-title","aiTitle":"Generated"}
{"type":"assistant","message":{"id":"a","usage":{"input_tokens":100}}}`
	write(filepath.Join(p.claude, "demo", "main.jsonl"), parent)
	write(filepath.Join(p.claude, "demo", "main", "subagents", "agent-child.jsonl"), `{"type":"fork-context-ref"}
{"type":"assistant","sessionId":"main","message":{"id":"a","usage":{"input_tokens":100}}}
{"type":"user","sessionId":"main","message":{"content":"delegated"}}
{"type":"custom-title","customTitle":"Chosen"}
{"type":"ai-title","aiTitle":"Ignored"}
{"type":"assistant","message":{"id":"b","usage":{"input_tokens":22}}}`)
	log := filepath.Join(p.projects, "demo", "agent-transcripts", "chat", "chat.jsonl")
	write(log, `{"role":"user","message":{"content":[{"type":"text","text":"<rules>private</rules><user_query>Question</user_query>"}]}}
{"role":"assistant","message":{"content":"private reply","model":"model-a","usage":{"input_tokens":8,"output_tokens":7}}}
{invalid`)
	old := filepath.Join(p.projects, "demo", "agent-transcripts", "chat.jsonl")
	write(old, `{"role":"user","content":"Question"}`)
	if err := os.Chtimes(old, time.Unix(1000, 0), time.Unix(1000, 0)); err != nil {
		t.Fatal(err)
	}
	write(filepath.Join(p.projects, "demo", "other.jsonl"), `{"role":"user","content":"unrelated"}`)
	write(filepath.Join(p.projects, "demo", "agent-transcripts", "plain.jsonl"), `{"role":"user","content":"plain question"}`)
	report := func(cached bool) map[string]model.AILocalAgentSession {
		t.Helper()
		var buf bytes.Buffer
		if err := WriteLocalAgentReport(&buf, nil, cached); err != nil {
			t.Fatal(err)
		}
		var r struct{ Sessions []model.AILocalAgentSession }
		if json.Unmarshal(buf.Bytes(), &r) != nil || strings.Contains(buf.String(), "private") || len(r.Sessions) != 4 {
			t.Fatalf("unexpected report: %s", buf.String())
		}
		m := map[string]model.AILocalAgentSession{}
		for _, s := range r.Sessions {
			m[s.SessionID] = s
		}
		if m["main"].Title != "Generated" || m["main"].InputTokens != 100 || m["main/agent-child"].Title != "Chosen" || m["main/agent-child"].InputTokens != 22 {
			t.Fatalf("parent/subagent collision: %+v", m)
		}
		if s := m["plain"]; s.Title != "plain question" || s.CostKnown || s.Turns != 1 || s.InputTokens != 0 {
			t.Fatalf("unexpected plain session: %+v", s)
		}
		return m
	}
	for _, cached := range []bool{false, true} {
		if s := report(cached)["chat"]; s.Title != "Question" || s.Model != "model-a" || !s.Partial || s.InputTokens != 8 || s.OutputTokens != 7 {
			t.Fatalf("bad transcript: %+v", s)
		}
	}
	if msgs, ok := p.preview(context.Background(), home, "chat", log); !ok || len(msgs) != 2 || msgs[1].Text != "private reply" {
		t.Fatalf("preview: %v", msgs)
	}
	if _, ok := p.preview(context.Background(), home, "wrong", log); ok {
		t.Fatal("accepted mismatched id")
	}
	if _, ok := loadLocalAgentPreviewFromHomes(context.Background(), []string{home}, "chat", log); ok {
		t.Fatal("desktop-only log exposed through service")
	}
	// Simulate a v1 index with a fallback title and the exact same mtime.
	// Restore must still work offline. Refresh must re-read the Claude log.
	cache, err := os.UserCacheDir()
	if err != nil {
		t.Fatal(err)
	}
	db, err := sql.Open("sqlite", filepath.Join(cache, "Ackwrap Desktop", "agent-index.sqlite"))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	if _, err = db.Exec(`UPDATE snapshot SET version=1;
		UPDATE sessions SET metadata=json_set(CAST(metadata AS TEXT),'$.title','old title')
		WHERE json_extract(CAST(metadata AS TEXT),'$.session_id')='main'`); err != nil {
		t.Fatal(err)
	}
	var restored bytes.Buffer
	if err = WriteLocalAgentReport(&restored, nil, true); err != nil || !strings.Contains(restored.String(), "old title") {
		t.Fatalf("cannot restore v1 snapshot: %v", err)
	}
	report(false)
	if _, err = db.Exec(`UPDATE snapshot SET version=2;
		UPDATE sessions SET metadata=json_set(CAST(metadata AS TEXT),'$.compactions',1,'$.last_input',88000,'$.recent_inputs',json('[88000]'))
		WHERE json_extract(CAST(metadata AS TEXT),'$.session_id')='main'`); err != nil {
		t.Fatal(err)
	}
	if s := report(true)["main"]; s.LastInput != 0 || len(s.RecentInputs) > 0 || s.Compactions != 1 {
		t.Fatal("stale v2 context on restore")
	}
	if s := report(false)["main"]; s.LastInput != 100 || s.Compactions != 0 {
		t.Fatal("v2 session not re-indexed")
	}
}

func TestLocalAgentCursorStores(t *testing.T) {
	home := localAgentTestHome(t)
	p := desktopPaths(home)
	create := func(path string) *sql.DB {
		t.Helper()
		if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
			t.Fatal(err)
		}
		db, err := sql.Open("sqlite", path)
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { db.Close() })
		return db
	}
	ide := create(p.ide)
	if _, err := ide.Exec(`CREATE TABLE cursorDiskKV(key TEXT PRIMARY KEY, value TEXT);
		INSERT INTO cursorDiskKV VALUES
		('unrelated','{}'),
		('composerData:old','{"name":"Old","conversation":[{"type":1,"text":"older"}]}'),
		('composerData:new','{"createdAt":1760000000000,"fullConversationHeadersOnly":[{"type":1,"bubbleId":"a"},{"type":2,"bubbleId":"b"}]}'),
		('bubbleId:new:a','{"type":1,"text":"IDE question"}'),
		('bubbleId:new:b','{"type":2,"text":"IDE answer","tokenCount":9000}');`); err != nil {
		t.Fatal(err)
	}
	ctx := context.Background()
	if rows := cursorIDE(ctx, p.ide, ""); len(rows) != 2 || !rows[0].SharedStore || len(rows[0].PreviewMessages) > 0 {
		t.Fatalf("IDE rows: %+v", rows)
	}
	if msgs, ok := p.preview(ctx, home, "new", p.ide); !ok || len(msgs) != 2 || msgs[0].Text != "IDE question" || msgs[1].Text != "IDE answer" {
		t.Fatalf("IDE preview: %+v", msgs)
	}
	cli := filepath.Join(p.chats, "workspace", "c1", "store.db")
	db := create(cli)
	if _, err := db.Exec(`CREATE TABLE meta(key TEXT PRIMARY KEY,value TEXT); CREATE TABLE blobs(id TEXT PRIMARY KEY,data BLOB);`); err != nil {
		t.Fatal(err)
	}
	put := func(b byte, data []byte) []byte {
		id := bytes.Repeat([]byte{b}, 32)
		if _, err := db.Exec("INSERT INTO blobs VALUES(?,?)", hex.EncodeToString(id), data); err != nil {
			t.Fatal(err)
		}
		return id
	}
	ref := func(n protowire.Number, id []byte) []byte {
		return protowire.AppendBytes(protowire.AppendTag(nil, n, protowire.BytesType), id)
	}
	q := put(1, []byte(`{"role":"user","content":"<user_query>CLI question</user_query>"}`))
	a := put(2, []byte(`{"role":"assistant","content":[{"type":"text","text":"CLI answer"},{"type":"tool-call"}]}`))
	root := put(4, append(ref(13, put(3, ref(1, q))), ref(1, a)...))
	meta := `{"agentId":"c1","name":"New Agent","lastUsedModel":"m","latestRootBlobId":"` + hex.EncodeToString(root) + `"}`
	if _, err := db.Exec("INSERT INTO meta VALUES('0',?)", hex.EncodeToString([]byte(meta))); err != nil {
		t.Fatal(err)
	}
	s, ok := cursorChat(ctx, cli, 0, false)
	if !ok || s.Title != "CLI question" || s.Model != "m" || s.Compactions != 1 || s.ToolCalls != 1 || s.Turns != 1 || s.CostKnown {
		t.Fatalf("CLI metadata: %+v", s)
	}
	if msgs, ok := p.preview(ctx, home, "c1", cli); !ok || len(msgs) != 2 || msgs[1].Text != "CLI answer" {
		t.Fatalf("CLI preview: %+v", msgs)
	}
	logs := filepath.Join(p.projects, "workspace", "agent-transcripts")
	if err := os.MkdirAll(logs, 0700); err != nil {
		t.Fatal(err)
	}
	for _, id := range []string{"old", "c1"} {
		if err := os.WriteFile(filepath.Join(logs, id+".jsonl"), []byte(`{"role":"user","content":"log title"}`), 0600); err != nil {
			t.Fatal(err)
		}
	}
	var buf bytes.Buffer
	if err := WriteLocalAgentReport(&buf, nil, false); err != nil {
		t.Fatal(err)
	}
	var result struct{ Sessions []model.AILocalAgentSession }
	if json.Unmarshal(buf.Bytes(), &result) != nil || len(result.Sessions) != 3 {
		t.Fatalf("duplicate conversations: %s", buf.String())
	}
	for _, s := range result.Sessions {
		if s.SessionID == "c1" && (s.Client != "cursor" || s.Model != "m" || s.Title != "log title" || s.Turns != 1) ||
			s.SessionID == "old" && (s.Title != "Old" || s.Client != "cursor-ide") {
			t.Fatalf("merged conversation: %+v", s)
		}
	}
}
