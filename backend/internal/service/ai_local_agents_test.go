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
			if s.SessionID != "agy-conv-1" || s.ProjectName != "Browser" || s.GitBranch != "feat/linux-agents" || s.Turns != 73 {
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
