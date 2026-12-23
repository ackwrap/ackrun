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
}
