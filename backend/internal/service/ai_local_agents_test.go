//go:build with_ai

package service

import (
	"context"
	"database/sql"
	"encoding/json"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/klauspost/compress/zstd"
)

func TestScanLocalAgentsModernOpenCodeAndAntigravity(t *testing.T) {
	home := t.TempDir()

	// Create synthetic git repo so .git/HEAD branch detection runs read-only.
	repoDir := filepath.Join(home, "code", "Browser")
	if err := os.MkdirAll(filepath.Join(repoDir, ".git"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(repoDir, ".git", "HEAD"), []byte("ref: refs/heads/feat/linux-agents\n"), 0o644); err != nil {
		t.Fatal(err)
	}

	// 1. Modern OpenCode SQLite (~/.local/share/opencode/opencode.db)
	ocDir := filepath.Join(home, ".local", "share", "opencode")
	if err := os.MkdirAll(ocDir, 0o755); err != nil {
		t.Fatal(err)
	}
	ocDBPath := filepath.Join(ocDir, "opencode.db")
	ocDB, err := sql.Open("sqlite", ocDBPath)
	if err != nil {
		t.Fatal(err)
	}
	nowMs := time.Now().UnixMilli()
	_, err = ocDB.Exec(`
		CREATE TABLE project (
			id TEXT PRIMARY KEY,
			worktree TEXT NOT NULL,
			vcs TEXT,
			name TEXT
		);
		CREATE TABLE session_v2 (
			id TEXT PRIMARY KEY,
			project_id TEXT NOT NULL,
			directory TEXT NOT NULL,
			title TEXT,
			model TEXT,
			cost REAL DEFAULT 0 NOT NULL,
			tokens_input INTEGER DEFAULT 0 NOT NULL,
			tokens_output INTEGER DEFAULT 0 NOT NULL,
			tokens_reasoning INTEGER DEFAULT 0 NOT NULL,
			tokens_cache_read INTEGER DEFAULT 0 NOT NULL,
			tokens_cache_write INTEGER DEFAULT 0 NOT NULL,
			time_created INTEGER NOT NULL,
			time_updated INTEGER NOT NULL,
			time_archived INTEGER
		);
		CREATE TABLE session_message (
			id TEXT PRIMARY KEY,
			session_id TEXT NOT NULL,
			type TEXT NOT NULL,
			seq INTEGER NOT NULL,
			data TEXT NOT NULL
		);
		CREATE TABLE session_part (
			message_id TEXT NOT NULL,
			session_id TEXT NOT NULL,
			ordinal INTEGER NOT NULL,
			type TEXT NOT NULL,
			data TEXT NOT NULL
		);
	`)
	if err != nil {
		t.Fatal(err)
	}
	_, err = ocDB.Exec(`INSERT INTO project (id, worktree, vcs, name) VALUES ('proj-1', ?, 'git', NULL)`, repoDir)
	if err != nil {
		t.Fatal(err)
	}
	_, err = ocDB.Exec(`
		INSERT INTO session_v2 (
			id, project_id, directory, title, model, cost,
			tokens_input, tokens_output, tokens_reasoning, tokens_cache_read, tokens_cache_write,
			time_created, time_updated, time_archived
		) VALUES (?, 'proj-1', ?, 'Analyze Linux OpenCode DB', ?, 0.1465, 275245, 44907, 54472, 15191680, 0, ?, ?, NULL)
	`, "ses_modern1", repoDir, `{"id":"deepseek-flash","providerID":"deepseek","variant":"high"}`, nowMs-60000, nowMs)
	if err != nil {
		t.Fatal(err)
	}
	_, err = ocDB.Exec(`
		INSERT INTO session_message (id, session_id, type, seq, data) VALUES
		('m1', 'ses_modern1', 'user', 1, '{"text":"Scan Linux OpenCode sessions"}'),
		('m2', 'ses_modern1', 'assistant', 2, '{"agent":"build"}');
		INSERT INTO session_part (message_id, session_id, ordinal, type, data) VALUES
		('m2', 'ses_modern1', 1, 'tool', '{"name":"read_file"}'),
		('m2', 'ses_modern1', 2, 'text', '{"text":"Read modern opencode.db via pure Go SQLite."}');
	`)
	if err != nil {
		t.Fatal(err)
	}
	_ = ocDB.Close()

	// 2. Modern Antigravity CLI (~/.gemini/antigravity-cli/conversation_summaries.db)
	agyDir := filepath.Join(home, ".gemini", "antigravity-cli")
	if err := os.MkdirAll(agyDir, 0o755); err != nil {
		t.Fatal(err)
	}
	agyDBPath := filepath.Join(agyDir, "conversation_summaries.db")
	agyDB, err := sql.Open("sqlite", agyDBPath)
	if err != nil {
		t.Fatal(err)
	}
	_, err = agyDB.Exec(`
		CREATE TABLE conversation_summaries (
			conversation_id TEXT PRIMARY KEY,
			title TEXT NOT NULL DEFAULT '',
			preview TEXT NOT NULL DEFAULT '',
			step_count INTEGER NOT NULL DEFAULT 0,
			last_modified_time DATETIME NOT NULL,
			workspace_uris TEXT NOT NULL,
			project_id TEXT NOT NULL DEFAULT '',
			agent_name TEXT NOT NULL DEFAULT ''
		);
	`)
	if err != nil {
		t.Fatal(err)
	}
	urisJSON, _ := json.Marshal([]string{"file://" + filepath.ToSlash(repoDir)})
	_, err = agyDB.Exec(`
		INSERT INTO conversation_summaries (
			conversation_id, title, preview, step_count, last_modified_time, workspace_uris, project_id
		) VALUES ('agy-conv-1', 'Inspect browser automation', 'Checked workspace project layout', 73, ?, ?, 'default-cli-project')
	`, time.Now().UTC().Format("2006-01-02 15:04:05.999999999+00:00"), string(urisJSON))
	if err != nil {
		t.Fatal(err)
	}
	_ = agyDB.Close()

	sessions := scanLocalAgentsFromHomes(context.Background(), []string{home}, 50)
	if len(sessions) != 2 {
		t.Fatalf("expected 2 modern local sessions, got %d: %+v", len(sessions), sessions)
	}

	var ocFound, agyFound bool
	for _, s := range sessions {
		switch s.Client {
		case "opencode":
			ocFound = true
			if s.SessionID != "ses_modern1" || s.ProjectName != "Browser" || s.GitBranch != "feat/linux-agents" {
				t.Fatalf("unexpected opencode session metadata: %+v", s)
			}
			if s.Model != "deepseek-flash" || s.InputTokens != 275245 || s.CacheReadTokens != 15191680 || !s.CostKnown || s.Turns != 1 || s.ToolCalls != 1 {
				t.Fatalf("unexpected opencode usage: %+v", s)
			}
		case "agy":
			agyFound = true
			if s.SessionID != "agy-conv-1" || s.ProjectName != "Browser" || s.GitBranch != "feat/linux-agents" || s.Turns != 0 {
				t.Fatalf("unexpected antigravity session metadata: %+v", s)
			}
		}
	}
	if !ocFound || !agyFound {
		t.Fatalf("missing expected clients oc=%v agy=%v", ocFound, agyFound)
	}

	// Verify bounded preview reads user & assistant turns from opencode.db
	msgs, ok := loadLocalAgentPreviewFromHomes(context.Background(), []string{home}, "ses_modern1", ocDBPath)
	if !ok || len(msgs) != 2 || msgs[0].Role != "user" || msgs[1].Role != "assistant" {
		t.Fatalf("unexpected opencode preview ok=%v msgs=%+v", ok, msgs)
	}

	// Verify preview rejects paths outside allowed agent roots (path traversal guard)
	if _, allowed := loadLocalAgentPreviewFromHomes(context.Background(), []string{home}, "ses_modern1", filepath.Join(home, "secret.txt")); allowed {
		t.Fatalf("expected path outside allowed agent roots to be rejected")
	}

	// OpenCode 2.6 stores reasoning separately from visible output. A tool may
	// be inline in the message or streamed into session_part. Forks also copy
	// the parent's history, which must not be counted a second time.
	ocDB, err = sql.Open("sqlite", ocDBPath)
	if err != nil {
		t.Fatal(err)
	}
	defer ocDB.Close()
	start := time.Date(2026, 12, 20, 12, 0, 0, 0, time.Local)
	day1, day2 := start.UnixMilli(), start.AddDate(0, 0, 1).UnixMilli()
	_, err = ocDB.Exec(`
		ALTER TABLE session_v2 ADD COLUMN fork_session_id TEXT;
		ALTER TABLE session_message ADD COLUMN time_created INTEGER;
		INSERT INTO session_v2 (id, project_id, directory, title, model, cost,
			tokens_input, tokens_output, tokens_reasoning, tokens_cache_read, tokens_cache_write,
			time_created, time_updated, fork_session_id)
		VALUES ('ses_fork', 'proj-1', '', 'Review', '{"id":"model-b"}', 0.75,
			35, 8, 9, 14, 1, ?1, ?2, 'ses_modern1');
	`, day1, day2)
	if err != nil {
		t.Fatal(err)
	}
	_, err = ocDB.Exec(`
		INSERT INTO session_message (id,session_id,type,seq,time_created,data) VALUES
			('old','ses_fork','assistant',0,?1-1000,'{"model":{"id":"parent"},"tokens":{"input":999}}'),
			('u','ses_fork','user',1,?1,'{"text":"Example"}'),
			('a','ses_fork','assistant',2,?1,'{"model":{"id":"model-a"},"tokens":{"input":10,"output":4,"reasoning":8,"cache":{"read":12,"write":1}},"cost":0.50,"content":[{"type":"tool"}]}'),
			('c','ses_fork','compaction',3,?2,'{"model":{"id":"model-b"},"tokens":{"input":4,"output":1},"cost":0.05}'),
			('b','ses_fork','assistant',4,?2,'{"model":{"id":"model-b"},"tokens":{"input":20,"output":3,"reasoning":1,"cache":{"read":2}},"cost":0.15,"content":[]}');
		INSERT INTO session_part VALUES ('b','ses_fork',1,'tool','{}');
	`, day1, day2)
	if err != nil {
		t.Fatal(err)
	}
	items := scanOpenCodeSQLite(context.Background(), ocDBPath, map[string]string{}, 10)
	if len(items) != 2 {
		t.Fatalf("expected two sessions, got %d", len(items))
	}
	for _, s := range items {
		if s.SessionID != "ses_fork" {
			continue
		}
		if s.InputTokens != 35 || s.OutputTokens != 17 || s.ReasoningTokens != 9 || s.ToolCalls != 2 ||
			s.Turns != 1 || s.Compactions != 1 || !s.CacheReported || len(s.Models) != 2 || len(s.Usage) != 3 {
			t.Fatalf("incorrect OpenCode 2.6 totals: %+v", s)
		}
		rest, first, second := s.Usage[0], s.Usage[1], s.Usage[2]
		if first.AtMs != day1 || first.Model != "model-a" || first.Input != 10 || first.Output != 12 ||
			first.Read != 12 || first.Write != 1 || first.Tools != 1 || first.Turns != 1 || first.Cost != 0.50 ||
			second.AtMs != day2 || second.Model != "model-b" || second.Input != 24 || second.Output != 5 ||
			second.Tools != 1 || second.Cost != 0.20 || rest.AtMs != 0 || rest.Input != 1 ||
			rest.Model != "" || rest.Cost < 0.04999 || rest.Cost > 0.05001 {
			t.Fatalf("incorrect OpenCode daily usage: %+v", s.Usage)
		}
		return
	}
	t.Fatal("missing OpenCode fork")
}

func TestLocalAntigravityTranscript(t *testing.T) {
	home := t.TempDir()
	root := filepath.Join(home, ".gemini", "antigravity-cli")
	logs := filepath.Join(root, "brain", "example", ".system_generated", "logs")
	if err := os.MkdirAll(logs, 0700); err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(root, "conversation_summaries.db")
	db, err := sql.Open("sqlite", path)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	if _, err := db.Exec(`
		CREATE TABLE conversation_summaries(conversation_id TEXT PRIMARY KEY, title TEXT, preview TEXT, step_count INTEGER,
			last_modified_time TEXT, workspace_uris TEXT, project_id TEXT, parent_conversation_id TEXT, agent_name TEXT);
		INSERT INTO conversation_summaries VALUES
			('example','','',80,'2026-12-23T12:30:00Z','[]','','',''),
			('parent','Review','','3','2026-12-23T12:20:00Z','[]','','',''),
			('child','','',14,'2026-12-23T12:10:00Z','[]','','parent','Explorer');`); err != nil {
		t.Fatal(err)
	}
	full := `{"step_index":0,"type":"USER_INPUT","source":"USER_EXPLICIT","created_at":"2026-12-22T09:00:00Z","content":"<USER_REQUEST>Review code</USER_REQUEST><ADDITIONAL_METADATA>ignored"}
{"step_index":1,"type":"PLANNER_RESPONSE","source":"MODEL","created_at":"2026-12-22T09:01:00Z","model":"first","content":"Draft","input_tokens":50,"output_tokens":2}
{"step_index":1,"type":"PLANNER_RESPONSE","source":"MODEL","created_at":"2026-12-22T09:01:00Z","model":"first","content":"Finished","thinking":"ignored","input_tokens":10,"cache_read_tokens":90,"output_tokens":3,"tool_calls":[{"name":"read"},{"name":"list"}]}
{"step_index":2,"type":"GENERIC","source":"MODEL","content":"private output"}
{"step_index":3,"type":"CHECKPOINT","source":"SYSTEM","created_at":"2026-12-23T09:01:00Z","input_tokens":2,"output_tokens":1}
{"step_index":4,"type":"PLANNER_RESPONSE","source":"MODEL","created_at":"2026-12-23T09:02:00Z","model":"second","input_tokens":5,"output_tokens":2}`
	for name, value := range map[string]string{
		"transcript_full.jsonl": full,
		"transcript.jsonl":      `{"role":"user","text":"Legacy prompt"}`,
	} {
		if err := os.WriteFile(filepath.Join(logs, name), []byte(value), 0600); err != nil {
			t.Fatal(err)
		}
	}
	ctx := context.Background()
	results := scanLocalAgentsFromHomes(ctx, []string{home}, 10)
	if len(results) != 3 || results[2].Title != "Review · Explorer" {
		t.Fatalf("wrong summary metadata: %+v", results)
	}
	s := results[0]
	if s.Title != "Review code" || s.Turns != 1 || s.ToolCalls != 2 || s.Compactions != 1 ||
		s.InputTokens != 17 || s.CacheReadTokens != 90 || s.OutputTokens != 6 || s.Model != "second" ||
		len(s.Models) != 2 || !s.SharedStore || !s.CacheReported || s.StartedAtMs >= s.UpdatedAtMs {
		t.Fatalf("incorrect transcript usage: %+v", s)
	}
	m, ok := loadLocalAgentPreviewFromHomes(ctx, []string{home}, "example", path)
	if !ok || len(m) != 2 || m[0].Text != "Review code" || m[1].Text != "Finished" {
		t.Fatalf("wrong transcript preview: %+v", m)
	}
	if err := os.Remove(filepath.Join(logs, "transcript_full.jsonl")); err != nil {
		t.Fatal(err)
	}
	if m := loadAntigravityPreview(ctx, root, "example", 5); len(m) != 1 || m[0].Text != "Legacy prompt" {
		t.Fatalf("legacy fallback: %+v", m)
	}
}

func TestLocalCodexCompressedRollout(t *testing.T) {
	home := t.TempDir()
	dir := filepath.Join(home, ".codex")
	sessions := filepath.Join(dir, "sessions")
	if err := os.MkdirAll(sessions, 0700); err != nil {
		t.Fatal(err)
	}
	db, err := sql.Open("sqlite", filepath.Join(dir, "state_5.sqlite"))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	if _, err := db.Exec(`CREATE TABLE threads(id TEXT, name TEXT, title TEXT, model TEXT, archived INTEGER);
		INSERT INTO threads VALUES ('demo','Native title','Default title','demo-model',0),('missing','Missing','','',0);`); err != nil {
		t.Fatal(err)
	}
	writer, err := zstd.NewWriter(nil)
	if err != nil {
		t.Fatal(err)
	}
	defer writer.Close()
	path := filepath.Join(sessions, "demo.jsonl.zst")
	record := `{"timestamp":"2026-12-23T10:00:00Z","type":"token_usage_record","payload":{"thread_id":"demo","response_id":"reply","model":"demo-model","usage":{"input_tokens":20,"cached_input_tokens":5,"cache_write_input_tokens":3,"output_tokens":4}}}`
	prefix := `{"type":"session_meta","payload":{"id":"demo","forked_from_id":"parent"}}
{"type":"session_meta","payload":{"id":"parent"}}
{"type":"event_msg","payload":{"type":"user_message","message":"Example question"}}
` + record + "\n" + record + "\n"
	for _, suffix := range []string{"", `{"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":20,"cached_input_tokens":5,"cache_write_input_tokens":3,"output_tokens":4}}}}`} {
		if err := os.WriteFile(path, writer.EncodeAll([]byte(prefix+suffix), nil), 0600); err != nil {
			t.Fatal(err)
		}
		items := scanLocalAgentsFromHomes(context.Background(), []string{home}, 10)
		if len(items) != 1 {
			t.Fatalf("expected one rollout, got %d", len(items))
		}
		s := items[0]
		if s.SessionID != "demo" || s.Title != "Native title" || s.Model != "demo-model" || s.InputTokens != 12 ||
			s.CacheReadTokens != 5 || s.CacheWriteTokens != 3 || s.OutputTokens != 4 || s.Turns != 1 || s.Partial {
			t.Fatalf("incorrect compressed usage: %+v", s)
		}
		m, ok := loadLocalAgentPreviewFromHomes(context.Background(), []string{home}, "demo", path)
		if !ok || len(m) != 1 || m[0].Text != "Example question" {
			t.Fatalf("compressed preview: %+v", m)
		}
	}
	if err := os.WriteFile(path, []byte("not a zstd stream"), 0600); err != nil {
		t.Fatal(err)
	}
	if items := scanLocalAgentsFromHomes(context.Background(), []string{home}, 10); len(items) != 0 {
		t.Fatal("corrupt stream should not generate a session")
	}
	if _, err := db.Exec(`ALTER TABLE threads ADD COLUMN agent_nickname TEXT;
		UPDATE threads SET name='',title='',agent_nickname='Reviewer' WHERE id='demo'`); err != nil {
		t.Fatal(err)
	}
	plain := filepath.Join(sessions, "demo.jsonl")
	header := `{"type":"session_meta","payload":{"id":"demo"}}` + "\n"
	if err := os.WriteFile(plain, []byte(header+record), 0600); err != nil {
		t.Fatal(err)
	}
	s, ok := parseCodexFile(plain, 1, int64(len(header)), nil, map[string]string{}, 0, 100)
	if !ok || s.InputTokens != 0 || !s.MetadataOnly {
		t.Fatalf("scan crossed snapshot boundary: %+v", s)
	}
	items := scanLocalAgentsFromHomes(context.Background(), []string{home}, 10)
	if len(items) != 1 || items[0].Title != "Reviewer" || items[0].InputTokens != 12 {
		t.Fatalf("refresh missed the new record or subagent name: %+v", items)
	}
}
