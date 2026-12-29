//go:build with_ai

package service

import (
	"context"
	"database/sql"
	"encoding/json"
	"io"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"runtime"
	"slices"
	"sort"
	"strconv"
	"strings"
	"time"

	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/store"
)

const (
	maxLocalAgentSessions = 200
	maxLocalPreviewCount  = 18
	maxLocalSnippetRunes  = 180
	maxLocalPreviewRunes  = 360
)

var (
	localAgentContextRe = regexp.MustCompile(`(?is)<(environment_context|permissions instructions|app-context|system-reminder|local-command-caveat|local-command-stdout|turn_aborted|user_shell_command|ide_opened_file|ide_selection)\b[^>]*>.*?</[a-z0-9_-]+>`)
	localAgentUUIDRe    = regexp.MustCompile(`(?i)^(?:rollout-.*-)?[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$|^ses_[a-z0-9]+$`)
	localAgentReqRe     = regexp.MustCompile(`(?im)^#{1,4}\s*My request(?: for Codex)?\s*:\s*`)
	localAgentWSRe      = regexp.MustCompile(`\s+`)
)

// ScanLocalAgents inspects modern native AI agent stores on the host running
// Ackwrap in strict read-only mode (OpenCode SQLite opencode.db, Antigravity
// CLI conversation_summaries.db, Codex CLI JSONL, Claude Code JSONL and
// Gemini CLI JSON). Never persists or uploads raw session content.
func (a *AIGateway) ScanLocalAgents(ctx context.Context) (map[string]any, string) {
	a.mu.Lock()
	closed := a.closed
	a.mu.Unlock()
	if closed {
		return nil, "AI_UNAVAILABLE"
	}
	homes := discoverLocalAgentHomes()
	sessions := scanLocalAgentsFromHomes(ctx, homes, maxLocalAgentSessions)
	return map[string]any{
		"local_agents": map[string]any{
			"sessions": sessions,
			"homes":    len(homes),
		},
	}, ""
}

// PreviewLocalAgentSession returns bounded, cleaned preview turns for a
// specific local agent session file/DB discovered under allowed user homes.
func (a *AIGateway) PreviewLocalAgentSession(ctx context.Context, sessionID, filePath string) (map[string]any, string) {
	a.mu.Lock()
	closed := a.closed
	a.mu.Unlock()
	if closed {
		return nil, "AI_UNAVAILABLE"
	}
	sessionID = strings.TrimSpace(sessionID)
	filePath = strings.TrimSpace(filePath)
	if sessionID == "" || filePath == "" || len(sessionID) > 256 || len(filePath) > 2048 {
		return nil, "AI_INVALID"
	}
	homes := discoverLocalAgentHomes()
	msgs, ok := loadLocalAgentPreviewFromHomes(ctx, homes, sessionID, filePath)
	if !ok {
		return nil, "AI_INVALID"
	}
	return map[string]any{"local_agents_preview": msgs}, ""
}

func discoverLocalAgentHomes() []string {
	seen := map[string]bool{}
	var homes []string
	add := func(dir string) {
		dir = strings.TrimSpace(dir)
		if dir == "" {
			return
		}
		clean := filepath.Clean(dir)
		if seen[clean] {
			return
		}
		info, err := os.Stat(clean)
		if err != nil || !info.IsDir() {
			return
		}
		seen[clean] = true
		homes = append(homes, clean)
	}

	if h, err := os.UserHomeDir(); err == nil {
		add(h)
	}
	if h := os.Getenv("HOME"); h != "" {
		add(h)
	}
	if h := os.Getenv("USERPROFILE"); h != "" {
		add(h)
	}

	// When Ackwrap runs as a Linux/macOS system service (root), also scan
	// interactive user home directories under /home or /Users.
	if runtime.GOOS == "linux" && os.Geteuid() == 0 {
		if entries, err := os.ReadDir("/home"); err == nil {
			for _, e := range entries {
				if e.IsDir() && !strings.HasPrefix(e.Name(), ".") {
					add(filepath.Join("/home", e.Name()))
				}
			}
		}
	} else if runtime.GOOS == "darwin" && os.Geteuid() == 0 {
		if entries, err := os.ReadDir("/Users"); err == nil {
			for _, e := range entries {
				if e.IsDir() && !strings.HasPrefix(e.Name(), ".") && e.Name() != "Shared" {
					add(filepath.Join("/Users", e.Name()))
				}
			}
		}
	}
	return homes
}

func allowedLocalAgentRoots(homes []string) []string {
	var roots []string
	for _, h := range homes {
		roots = append(roots,
			filepath.Join(h, ".local", "share", "opencode"),
			filepath.Join(h, ".gemini", "antigravity-cli"),
			filepath.Join(h, ".gemini", "tmp"),
			filepath.Join(h, ".codex", "sessions"),
			filepath.Join(h, ".claude", "projects"),
		)
	}
	return roots
}

func isPathWithinRoots(target string, roots []string) bool {
	cleanTarget, err := filepath.Abs(filepath.Clean(target))
	if err != nil {
		return false
	}
	for _, root := range roots {
		cleanRoot, err := filepath.Abs(filepath.Clean(root))
		if err != nil {
			continue
		}
		rel, err := filepath.Rel(cleanRoot, cleanTarget)
		if err == nil && rel != ".." && !strings.HasPrefix(rel, ".."+string(os.PathSeparator)) {
			return true
		}
	}
	return false
}

func scanLocalAgentsFromHomes(ctx context.Context, homes []string, maxTotal int) []model.AILocalAgentSession {
	return scanIndexedAgents(ctx, homes, maxTotal, nil)
}

type localFileCache struct {
	byPath   map[string]model.AILocalAgentSession
	modified map[string]int64
	desktop  desktopAgentPaths
}

func (c *localFileCache) read(f recentFile, parse func() (model.AILocalAgentSession, bool)) (model.AILocalAgentSession, bool) {
	return c.readVersion(f, f.modNS, parse)
}

func (c *localFileCache) readVersion(f recentFile, version int64, parse func() (model.AILocalAgentSession, bool)) (model.AILocalAgentSession, bool) {
	if c == nil {
		return parse()
	}
	if old, ok := c.byPath[f.path]; ok && !old.Partial && old.FileBytes == f.size &&
		c.modified[f.path] == version && version != 0 {
		return old, true
	}
	s, ok := parse()
	if ok {
		s.PreviewMessages = nil
		info, err := os.Stat(f.path)
		if err != nil || info.ModTime().UnixNano() != f.modNS || info.Size() != f.size {
			s.Partial = true
		}
		c.modified[f.path] = version
	}
	return s, ok
}

func scanIndexedAgents(ctx context.Context, homes []string, maxTotal int, cache *localFileCache) []model.AILocalAgentSession {
	if maxTotal <= 0 {
		return nil
	}
	branchCache := map[string]string{}
	seen := map[string]bool{}
	var all []model.AILocalAgentSession
	appendUnique := func(items []model.AILocalAgentSession) {
		for _, item := range items {
			key := item.Client + "\x00" + item.SessionID
			if item.SessionID == "" || seen[key] {
				continue
			}
			seen[key] = true
			if item.Title == item.SessionID || localAgentUUIDRe.MatchString(item.Title) {
				item.Title = ""
			}
			if fi, err := os.Stat(item.FilePath); err == nil {
				if item.FileBytes > 0 && item.FileBytes != fi.Size() {
					item.Partial = true
				}
				item.FileBytes = fi.Size()
				item.SharedStore = item.SharedStore || strings.HasSuffix(item.FilePath, ".db")
			} else {
				item.Partial = true
			}
			all = append(all, item)
		}
	}

	for _, home := range homes {
		if ctx.Err() != nil {
			break
		}
		// 1. Modern OpenCode SQLite (~/.local/share/opencode/opencode.db)
		appendUnique(scanOpenCodeSQLite(ctx, filepath.Join(home, ".local", "share", "opencode", "opencode.db"), branchCache, maxTotal))
		// 2. Antigravity CLI (~/.gemini/antigravity-cli/conversation_summaries.db)
		appendUnique(scanAntigravitySQLite(ctx, filepath.Join(home, ".gemini", "antigravity-cli"), branchCache, maxTotal))
		// 3. Codex CLI (~/.codex/sessions/**/*.jsonl)
		appendUnique(scanCodexJSONL(ctx, filepath.Join(home, ".codex"), branchCache, maxTotal, cache))
		// 4. Claude Code (~/.claude/projects/**/*.jsonl)
		projects := filepath.Join(home, ".claude", "projects")
		if cache != nil && cache.desktop.claude != "" {
			projects = cache.desktop.claude
		}
		appendUnique(scanClaudeJSONL(ctx, projects, branchCache, maxTotal, cache))
		// 5. Gemini CLI (~/.gemini/tmp/*/chats/session-*.json)
		appendUnique(scanGeminiCLIJSON(ctx, filepath.Join(home, ".gemini", "tmp"), branchCache, maxTotal, cache))
	}
	// Only the signed-in desktop reader has a private index. Never expose
	// Cursor's application databases through the service's preview API.
	if cache != nil {
		appendUnique(scanCursor(ctx, cache))
		appendUnique(scanGrok(ctx, cache))
	}

	sort.Slice(all, func(i, j int) bool {
		if all[i].UpdatedAtMs != all[j].UpdatedAtMs {
			return all[i].UpdatedAtMs > all[j].UpdatedAtMs
		}
		return all[i].SessionID < all[j].SessionID
	})
	if len(all) > maxTotal {
		all = all[:maxTotal]
	}
	if all == nil {
		return []model.AILocalAgentSession{}
	}
	return all
}

func loadLocalAgentPreviewFromHomes(ctx context.Context, homes []string, sessionID, filePath string) ([]model.AILocalAgentMessage, bool) {
	if !isPathWithinRoots(filePath, allowedLocalAgentRoots(homes)) {
		return nil, false
	}
	cleanPath := filepath.Clean(filePath)
	base := filepath.Base(cleanPath)
	switch {
	case strings.EqualFold(base, "opencode.db"):
		return loadOpenCodeSQLitePreview(ctx, cleanPath, sessionID, maxLocalPreviewCount), true
	case strings.EqualFold(base, "conversation_summaries.db"):
		return loadAntigravityPreview(ctx, filepath.Dir(cleanPath), sessionID, maxLocalPreviewCount), true
	case strings.HasSuffix(strings.ToLower(base), ".jsonl.zst"):
		for _, home := range homes {
			if isPathWithinRoots(cleanPath, []string{filepath.Join(home, ".codex", "sessions")}) {
				return loadCodexJSONLPreview(cleanPath, maxLocalPreviewCount), true
			}
		}
		return nil, false
	case strings.HasSuffix(strings.ToLower(cleanPath), ".jsonl"):
		if strings.Contains(filepath.ToSlash(cleanPath), "/.codex/") {
			return loadCodexJSONLPreview(cleanPath, maxLocalPreviewCount), true
		}
		return loadClaudeJSONLPreview(cleanPath, maxLocalPreviewCount), true
	case strings.HasSuffix(strings.ToLower(cleanPath), ".json"):
		return loadGeminiJSONPreview(cleanPath, maxLocalPreviewCount), true
	default:
		return nil, false
	}
}

// --- OpenCode SQLite (modern opencode.db) ---

func parseOpenCodeModelField(raw string) string {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return ""
	}
	if strings.HasPrefix(raw, "{") {
		var obj struct {
			ID         string `json:"id"`
			ModelID    string `json:"modelID"`
			ProviderID string `json:"providerID"`
		}
		if json.Unmarshal([]byte(raw), &obj) == nil {
			if s := strings.TrimSpace(obj.ID); s != "" {
				return s
			}
			if s := strings.TrimSpace(obj.ModelID); s != "" {
				return s
			}
			return strings.TrimSpace(obj.ProviderID)
		}
	}
	return raw
}

func scanOpenCodeSQLite(ctx context.Context, dbPath string, branchCache map[string]string, limit int) []model.AILocalAgentSession {
	info, err := os.Stat(dbPath)
	if err != nil || info.IsDir() || info.Size() == 0 {
		return nil
	}
	db, err := store.OpenReadOnlySQLite(dbPath)
	if err != nil {
		return nil
	}
	defer db.Close()

	qCtx, cancel := context.WithTimeout(ctx, 30*time.Second)
	defer cancel()
	// Keep counters and messages on the same snapshot during a live reply.
	tx, err := db.BeginTx(qCtx, &sql.TxOptions{ReadOnly: true})
	if err != nil {
		return nil
	}
	defer tx.Rollback()

	// Verify modern session_v2 schema exists.
	var hasV2 int
	if err := tx.QueryRowContext(qCtx, `SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name='session_v2'`).Scan(&hasV2); err != nil || hasV2 == 0 {
		return nil
	}

	const query = `
		SELECT
			s.id,
			COALESCE(s.title, ''),
			COALESCE(s.directory, ''),
			COALESCE(p.worktree, ''),
			COALESCE(p.name, ''),
			COALESCE(s.model, ''),
			COALESCE(s.cost, 0),
			COALESCE(s.tokens_input, 0),
			COALESCE(s.tokens_output, 0),
			COALESCE(s.tokens_reasoning, 0),
			COALESCE(s.tokens_cache_read, 0),
			COALESCE(s.tokens_cache_write, 0),
			COALESCE(s.time_created, 0),
			COALESCE(s.time_updated, 0),
			(SELECT COUNT(*) FROM session_message m WHERE m.session_id = s.id AND m.type = 'user') AS turns,
			(SELECT COUNT(*) FROM session_part pt WHERE pt.session_id = s.id AND pt.type = 'tool') AS tool_calls
		FROM session_v2 s
		LEFT JOIN project p ON p.id = s.project_id
		WHERE s.time_archived IS NULL
		ORDER BY s.time_updated DESC
		LIMIT ?
	`
	rows, err := tx.QueryContext(qCtx, query, limit)
	if err != nil {
		return nil
	}
	defer rows.Close()

	var out []model.AILocalAgentSession
	for rows.Next() {
		var (
			id, title, dir, worktree, projName, modelRaw string
			cost                                         float64
			tokIn, tokOut, tokReason, tokCR, tokCW       int64
			createdMs, updatedMs                         int64
			turns, toolCalls                             int
		)
		if err := rows.Scan(&id, &title, &dir, &worktree, &projName, &modelRaw, &cost, &tokIn, &tokOut, &tokReason, &tokCR, &tokCW, &createdMs, &updatedMs, &turns, &toolCalls); err != nil {
			continue
		}
		id = strings.TrimSpace(id)
		if id == "" {
			continue
		}
		projectPath := strings.TrimSpace(dir)
		if projectPath == "" {
			projectPath = strings.TrimSpace(worktree)
		}
		pName := strings.TrimSpace(projName)
		if pName == "" {
			pName = pathBaseName(projectPath)
		}
		cleanTitle := cleanLocalSnippet(title, 100)
		if cleanTitle == "" {
			cleanTitle = id
		}
		modelID := parseOpenCodeModelField(modelRaw)
		var models []string
		if modelID != "" {
			models = []string{modelID}
		}
		branch := readGitBranchReadOnly(projectPath, branchCache)
		// OpenCode v2 reports visible output and reasoning separately.
		// The workbench includes reasoning in output and also displays its share.
		out = append(out, model.AILocalAgentSession{
			Client:           "opencode",
			SessionID:        id,
			Title:            cleanTitle,
			ProjectName:      pName,
			ProjectPath:      projectPath,
			GitBranch:        branch,
			Model:            modelID,
			Models:           models,
			InputTokens:      max(0, tokIn),
			OutputTokens:     max(0, tokOut) + max(0, tokReason),
			CacheReadTokens:  max(0, tokCR),
			CacheWriteTokens: max(0, tokCW),
			ReasoningTokens:  max(0, tokReason),
			EstimatedCostUSD: max(0.0, cost),
			CostKnown:        cost > 0,
			CacheReported:    true,
			Turns:            max(0, turns),
			ToolCalls:        max(0, toolCalls),
			StartedAtMs:      normalizeEpochMs(createdMs, updatedMs),
			UpdatedAtMs:      normalizeEpochMs(updatedMs, createdMs),
			FilePath:         dbPath,
		})
	}
	if rows.Err() != nil {
		return nil
	}
	stmt, queryErr := store.OpenCodeUsageQuery(qCtx, tx)
	if stmt != nil {
		defer stmt.Close()
	}
	for i := range out {
		s := &out[i]
		if queryErr != nil || (stmt != nil && !readOpenCodeUsage(qCtx, stmt, s)) {
			s.Partial = true
		}
		if !s.CostKnown && len(s.Usage) == 0 {
			s.EstimatedCostUSD, s.CostKnown = estimateLocalCostUSD(s.Model, s.InputTokens, s.OutputTokens, s.CacheReadTokens, s.CacheWriteTokens)
		}
	}
	return out
}

func readOpenCodeUsage(ctx context.Context, stmt *sql.Stmt, s *model.AILocalAgentSession) bool {
	rows, err := stmt.QueryContext(ctx, s.SessionID)
	if err != nil {
		return false
	}
	defer rows.Close()
	var tracker localUsageTracker
	var models []string
	for rows.Next() {
		var kind, name string
		var at int64
		var raw []byte
		var cost float64
		var tools int
		if err := rows.Scan(&kind, &at, &name, &raw, &cost, &tools); err != nil {
			return false
		}
		at = normalizeEpochMs(at, 0)
		if kind == "user" {
			tracker.user(at, name)
			continue
		}
		if name != "" && !slices.Contains(models, name) {
			models = append(models, name)
		}
		var tokens struct {
			Input, Output, Reasoning int64
			Cache                    struct{ Read, Write int64 }
		}
		if json.Unmarshal(raw, &tokens) != nil {
			return false
		}
		u := localTokenCount{
			input: max(0, tokens.Input), output: max(0, tokens.Output) + max(0, tokens.Reasoning),
			reasoning: max(0, tokens.Reasoning), cached: max(0, tokens.Cache.Read), written: max(0, tokens.Cache.Write),
		}
		prompt := u.input + u.cached + u.written
		if s.CostKnown {
			tracker.recordPriced(at, name, u, prompt, max(0, cost), true)
		} else {
			tracker.record(at, name, u, prompt)
		}
		if tools > 0 {
			tracker.slice(at, name).Tools += tools
		}
		if kind == "compaction" {
			tracker.compact()
		}
	}
	if rows.Err() != nil {
		return false
	}
	// Removed history and background work can leave the session counters
	// higher than the sum of the surviving messages. Keep the difference
	// undated and unattributed rather than billing the last reply twice.
	var measured model.AILocalAgentSession
	tracker.apply(&measured)
	rest := model.AILocalUsageSlice{
		Input:     s.InputTokens - measured.InputTokens,
		Output:    s.OutputTokens - measured.OutputTokens,
		Reasoning: s.ReasoningTokens - measured.ReasoningTokens,
		Read:      s.CacheReadTokens - measured.CacheReadTokens,
		Write:     s.CacheWriteTokens - measured.CacheWriteTokens,
	}
	if s.CostKnown {
		rest.Cost = s.EstimatedCostUSD - measured.EstimatedCostUSD
		if rest.Cost < -1e-8 {
			return false
		}
		rest.Priced = rest.Cost > 1e-8
		if !rest.Priced {
			rest.Cost = 0
		}
	}
	if min(rest.Input, rest.Output-rest.Reasoning, rest.Reasoning, rest.Read, rest.Write) < 0 {
		return false
	}
	if len(measured.Usage) == 0 {
		return true
	}
	if !s.CostKnown {
		s.EstimatedCostUSD, s.CostKnown = measured.EstimatedCostUSD, measured.CostKnown
	}
	if len(models) > 0 {
		s.Models = models
	}
	s.Turns, s.ToolCalls = measured.Turns, measured.ToolCalls
	s.Compactions, s.RecentInputs = measured.Compactions, measured.RecentInputs
	s.LastInput, s.PeakInput, s.PeakAt = measured.LastInput, measured.PeakInput, measured.PeakAt
	s.Usage = measured.Usage
	if rest.Input+rest.Output+rest.Read+rest.Write > 0 || rest.Priced {
		s.Usage = append([]model.AILocalUsageSlice{rest}, s.Usage...)
	}
	return true
}

func loadOpenCodeSQLitePreview(ctx context.Context, dbPath, sessionID string, maxCount int) []model.AILocalAgentMessage {
	db, err := store.OpenReadOnlySQLite(dbPath)
	if err != nil {
		return nil
	}
	defer db.Close()

	qCtx, cancel := context.WithTimeout(ctx, 3*time.Second)
	defer cancel()

	// Pull user messages and assistant text parts ordered by message seq.
	rows, err := db.QueryContext(qCtx, `
		SELECT m.type, m.data, COALESCE((
			SELECT group_concat(p.data, CHAR(10))
			FROM (
				SELECT data FROM session_part
				WHERE message_id = m.id AND type = 'text'
				ORDER BY ordinal ASC LIMIT 4
			) p
		), '')
		FROM session_message m
		WHERE m.session_id = ? AND m.type IN ('user', 'assistant')
		ORDER BY m.seq ASC
		LIMIT 80
	`, sessionID)
	if err != nil {
		return nil
	}
	defer rows.Close()

	var msgs []model.AILocalAgentMessage
	for rows.Next() {
		var mType, mData, partsConcat string
		if err := rows.Scan(&mType, &mData, &partsConcat); err != nil {
			continue
		}
		var text string
		if mType == "user" {
			var obj struct {
				Text string `json:"text"`
			}
			if json.Unmarshal([]byte(mData), &obj) == nil {
				text = obj.Text
			}
		} else {
			for _, partJSON := range strings.Split(partsConcat, "\n") {
				partJSON = strings.TrimSpace(partJSON)
				if partJSON == "" {
					continue
				}
				var pObj struct {
					Text string `json:"text"`
				}
				if json.Unmarshal([]byte(partJSON), &pObj) == nil && strings.TrimSpace(pObj.Text) != "" {
					if text != "" {
						text += " "
					}
					text += strings.TrimSpace(pObj.Text)
				}
			}
			if text == "" {
				var obj struct {
					Content any `json:"content"`
				}
				if json.Unmarshal([]byte(mData), &obj) == nil {
					text = extractAnyText(obj.Content)
				}
			}
		}
		snippet := cleanLocalSnippet(text, maxLocalPreviewRunes)
		if snippet != "" {
			msgs = appendPreviewMsg(msgs, mType, snippet, maxCount)
		}
	}
	return msgs
}

// --- Antigravity CLI (~/.gemini/antigravity-cli/conversation_summaries.db) ---

func fileURIToLocalPath(raw string) string {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return ""
	}
	if !strings.HasPrefix(strings.ToLower(raw), "file://") {
		return raw
	}
	u, err := url.Parse(raw)
	if err != nil {
		return ""
	}
	p, err := url.PathUnescape(u.Path)
	if err != nil {
		p = u.Path
	}
	if len(u.Host) == 2 && u.Host[1] == ':' {
		p = u.Host + p
	} else if len(p) >= 3 && p[0] == '/' && p[2] == ':' {
		// On Windows file:///C:/foo becomes /C:/foo -> trim leading slash.
		p = p[1:]
	}
	return filepath.FromSlash(p)
}

func scanAntigravitySQLite(ctx context.Context, agyRoot string, branchCache map[string]string, limit int) []model.AILocalAgentSession {
	dbPath := filepath.Join(agyRoot, "conversation_summaries.db")
	info, err := os.Stat(dbPath)
	if err != nil || info.IsDir() || info.Size() == 0 {
		return nil
	}
	db, err := store.OpenReadOnlySQLite(dbPath)
	if err != nil {
		return nil
	}
	defer db.Close()

	qCtx, cancel := context.WithTimeout(ctx, 3*time.Second)
	defer cancel()

	var hasTable int
	if err := db.QueryRowContext(qCtx, `SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name='conversation_summaries'`).Scan(&hasTable); err != nil || hasTable == 0 {
		return nil
	}

	childTitle := "''"
	var parents bool
	if db.QueryRowContext(qCtx, `SELECT count(*)=2 FROM pragma_table_info('conversation_summaries')
		WHERE name IN ('parent_conversation_id','agent_name')`).Scan(&parents) == nil && parents {
		childTitle = `COALESCE((SELECT p.title || ' · ' || c.agent_name FROM conversation_summaries p
			WHERE p.conversation_id=c.parent_conversation_id AND p.title<>'' AND c.agent_name<>''),'')`
	}
	rows, err := db.QueryContext(qCtx, `
		SELECT
			conversation_id,
			COALESCE(title, ''),
			COALESCE(preview, ''),
			`+childTitle+`,
			COALESCE(CAST(last_modified_time AS TEXT), ''),
			COALESCE(workspace_uris, ''),
			COALESCE(project_id, '')
		FROM conversation_summaries c
		ORDER BY last_modified_time DESC
		LIMIT ?
	`, limit)
	if err != nil {
		return nil
	}
	defer rows.Close()

	var out []model.AILocalAgentSession
	for rows.Next() {
		var id, title, preview, child, modTimeRaw, workspaceURIs, projectID string
		if err := rows.Scan(&id, &title, &preview, &child, &modTimeRaw, &workspaceURIs, &projectID); err != nil {
			continue
		}
		id = strings.TrimSpace(id)
		if id == "" {
			continue
		}
		projectPath := ""
		var uris []string
		if json.Unmarshal([]byte(workspaceURIs), &uris) == nil && len(uris) > 0 {
			projectPath = fileURIToLocalPath(uris[0])
		}
		projectName := pathBaseName(projectPath)
		if projectName == "" {
			projectName = strings.TrimSpace(projectID)
		}
		cleanTitle := cleanLocalSnippet(title, 100)
		if cleanTitle == "" {
			cleanTitle = cleanLocalSnippet(preview, 100)
		}
		if cleanTitle == "" {
			cleanTitle = cleanLocalSnippet(child, 100)
		}
		updatedMs := parseFlexibleTimeMs(modTimeRaw)
		if updatedMs <= 0 {
			updatedMs = info.ModTime().UnixMilli()
		}
		var previewMsgs []model.AILocalAgentMessage
		if p := cleanLocalSnippet(preview, maxLocalSnippetRunes); p != "" {
			previewMsgs = []model.AILocalAgentMessage{{Role: "user", Text: p}}
		}
		out = append(out, model.AILocalAgentSession{
			Client:          "agy",
			SessionID:       id,
			Title:           cleanTitle,
			ProjectName:     projectName,
			ProjectPath:     projectPath,
			GitBranch:       readGitBranchReadOnly(projectPath, branchCache),
			UpdatedAtMs:     updatedMs,
			FilePath:        dbPath,
			PreviewMessages: previewMsgs,
		})
	}
	// step_count includes internal actions. Only explicit transcript prompts
	// represent user turns. Finish the SQLite read before walking the logs.
	for i := range out {
		if ctx.Err() != nil {
			break
		}
		readAntigravityTranscript(agyRoot, &out[i], 0)
	}
	return out
}

// Adapted from yetone/magpie internal/sessions/agy.go (MIT, see
// ../ai/gateway/AI-Gateway-LICENSE.txt). A rewritten step replaces the earlier
// counters. Keep only bounded display text, never thinking or tool arguments.
func readAntigravityTranscript(root string, s *model.AILocalAgentSession, preview int) {
	if !filepath.IsLocal(s.SessionID) || strings.ContainsAny(s.SessionID, `/\`) || s.SessionID == "." {
		return
	}
	dir := filepath.Join(root, "brain", s.SessionID, ".system_generated", "logs")
	type step struct {
		at                     int64
		role, name, text       string
		tokens                 localTokenCount
		tools                  int
		cacheKnown, checkpoint bool
	}
	var steps []step
	for _, file := range []string{"transcript_full.jsonl", "transcript.jsonl"} {
		path := filepath.Join(dir, file)
		if fi, err := os.Lstat(path); err != nil || !fi.Mode().IsRegular() || fi.Size() == 0 {
			continue
		}
		byIndex := map[int64]int{}
		_, partial := walkAgentLines(path, func(row map[string]any) {
			kind, _ := row["type"].(string)
			source, _ := row["source"].(string)
			v := step{at: parseAnyTimestampMs(row["created_at"])}
			switch {
			case kind == "USER_INPUT" && source == "USER_EXPLICIT":
				v.role = "user"
			case kind == "PLANNER_RESPONSE" && source == "MODEL":
				v.role = "assistant"
			case kind == "CHECKPOINT" && source == "SYSTEM":
				v.checkpoint = true
			case kind == "":
				v.role, _ = row["role"].(string)
				if v.role == "model" {
					v.role = "assistant"
				}
				if v.role != "user" && v.role != "assistant" {
					return
				}
				v.at = parseAnyTimestampMs(row["timestamp"])
			default:
				return
			}
			if v.role == "assistant" || v.checkpoint {
				v.name, _ = row["model"].(string)
				v.tokens = localTokenCount{input: anyInt64(row["input_tokens"]),
					output: anyInt64(row["output_tokens"]), cached: anyInt64(row["cache_read_tokens"])}
				v.cacheKnown = row["cache_read_tokens"] != nil
				tools, _ := row["tool_calls"].([]any)
				v.tools = len(tools)
			}
			if !v.checkpoint && (preview > 0 || (v.role == "user" && s.Title == "")) {
				txt := extractAnyText(row["content"])
				if txt == "" {
					txt = extractAnyText(row["text"])
				}
				if v.role == "user" {
					if _, rest, ok := strings.Cut(txt, "<USER_REQUEST>"); ok {
						txt, _, _ = strings.Cut(rest, "</USER_REQUEST>")
					}
				}
				v.text = cleanLocalSnippet(txt, maxLocalPreviewRunes)
			}
			if idx, ok := row["step_index"].(float64); ok {
				if pos, seen := byIndex[int64(idx)]; seen {
					steps[pos] = v
					return
				}
				byIndex[int64(idx)] = len(steps)
			}
			steps = append(steps, v)
		})
		s.Partial = partial
		if len(steps) > 0 {
			break
		}
	}
	var usage localUsageTracker
	models := map[string]bool{}
	for _, v := range steps {
		if v.at > 0 && (s.StartedAtMs == 0 || v.at < s.StartedAtMs) {
			s.StartedAtMs = v.at
		}
		s.UpdatedAtMs = max(s.UpdatedAtMs, v.at)
		if preview > 0 && v.text != "" {
			s.PreviewMessages = appendPreviewMsg(s.PreviewMessages, v.role, v.text, preview)
		}
		if v.role == "user" {
			if s.Title == "" {
				s.Title = cleanLocalSnippet(v.text, 100)
			}
			usage.user(v.at, "")
			continue
		}
		if v.name != "" {
			s.Model = v.name
			models[v.name] = true
		}
		usage.cacheReported = usage.cacheReported || v.cacheKnown
		usage.record(v.at, v.name, v.tokens, v.tokens.input+v.tokens.cached)
		if v.tools > 0 {
			usage.slice(v.at, v.name).Tools += v.tools
		}
		if v.checkpoint {
			usage.compact()
		}
	}
	s.Models = sortedKeys(models)
	usage.apply(s)
}

func loadAntigravityPreview(ctx context.Context, agyRoot, sessionID string, maxCount int) []model.AILocalAgentMessage {
	s := model.AILocalAgentSession{SessionID: sessionID}
	readAntigravityTranscript(agyRoot, &s, maxCount)
	if len(s.PreviewMessages) > 0 {
		return s.PreviewMessages
	}
	dbPath := filepath.Join(agyRoot, "conversation_summaries.db")
	db, err := store.OpenReadOnlySQLite(dbPath)
	if err != nil {
		return nil
	}
	defer db.Close()
	qCtx, cancel := context.WithTimeout(ctx, 2*time.Second)
	defer cancel()
	var preview string
	if err := db.QueryRowContext(qCtx, `SELECT COALESCE(preview, '') FROM conversation_summaries WHERE conversation_id = ?`, sessionID).Scan(&preview); err == nil {
		if s := cleanLocalSnippet(preview, maxLocalPreviewRunes); s != "" {
			return []model.AILocalAgentMessage{{Role: "user", Text: s}}
		}
	}
	return nil
}

// --- Codex CLI (~/.codex/sessions/**/*.jsonl) ---

func readCodexTitles(codexDir string) map[string]string {
	titles := map[string]string{}
	walkAgentLines(filepath.Join(codexDir, "session_index.jsonl"), func(row map[string]any) {
		id, _ := row["id"].(string)
		title, _ := row["thread_name"].(string)
		if t := cleanLocalSnippet(title, 100); id != "" && t != "" && t != id {
			titles[strings.ToLower(id)] = t
		}
	})
	return titles
}

func scanCodexJSONL(ctx context.Context, codexDir string, branchCache map[string]string, limit int, cache *localFileCache) []model.AILocalAgentSession {
	sessionsDir := filepath.Join(codexDir, "sessions")
	files := collectRecentFiles(sessionsDir, limit, ".jsonl", ".jsonl.zst")
	if len(files) == 0 {
		return nil
	}
	titles := readCodexTitles(codexDir)
	threads := store.LocalCodexThreads(ctx, codexDir)
	var out []model.AILocalAgentSession
	for _, f := range files {
		if ctx.Err() != nil {
			break
		}
		if cache != nil {
			// Refresh older cache entries that used a copied parent's ID.
			if old, ok := cache.byPath[f.path]; ok {
				if id := codexRolloutID(f.path); localAgentUUIDRe.MatchString(id) && id != old.SessionID {
					delete(cache.byPath, f.path)
				}
			}
		}
		item, ok := cache.read(f, func() (model.AILocalAgentSession, bool) {
			return parseCodexFile(f.path, f.modMs, f.size, titles, branchCache, 6, maxLocalSnippetRunes)
		})
		if ok {
			// Codex renames live in session_index.jsonl, outside the recorded file.
			key := strings.ToLower(item.SessionID)
			thread := threads[key]
			if t := titles[key]; t != "" {
				item.Title = t
			} else if t := cleanLocalSnippet(thread.Title, 100); t != "" {
				item.Title = t
			}
			if item.Model == "" && thread.Model != "" {
				item.Model = thread.Model
				item.Models = []string{thread.Model}
			}
			out = append(out, item)
		}
	}
	return out
}

func loadCodexJSONLPreview(filePath string, maxCount int) []model.AILocalAgentMessage {
	info, err := os.Stat(filePath)
	if err != nil || info.IsDir() {
		return nil
	}
	item, ok := parseCodexFile(filePath, info.ModTime().UnixMilli(), info.Size(), nil, map[string]string{}, maxCount, maxLocalPreviewRunes)
	if !ok {
		return nil
	}
	return item.PreviewMessages
}

func codexRolloutID(filePath string) string {
	id := filepath.Base(filePath)
	if strings.EqualFold(filepath.Ext(id), ".zst") {
		id = strings.TrimSuffix(id, filepath.Ext(id))
	}
	id = strings.TrimSuffix(id, filepath.Ext(id))
	if len(id) >= 36 && localAgentUUIDRe.MatchString(id) {
		id = id[len(id)-36:]
	}
	return id
}

func parseCodexFile(filePath string, modMs, size int64, titles map[string]string, branchCache map[string]string, maxPreview, maxChars int) (model.AILocalAgentSession, bool) {
	id := codexRolloutID(filePath)
	var (
		cwd, branch, title, first, lastModel string
		recordModel                          string
		startedMs                            int64
		updatedMs                            int64
		usage                                localUsageTracker
		records                              localUsageTracker
		responses                            = map[string]bool{}
		fallbackTurn                         int64
		eventTurns                           int
		models                               = map[string]bool{}
		preview                              []model.AILocalAgentMessage
	)

	metadataOnly, hasID := true, false
	valid, partial := walkAgentPrefix(filePath, size, func(row map[string]any) {
		ts := parseAnyTimestampMs(row["timestamp"])
		if ts > 0 {
			if startedMs == 0 || ts < startedMs {
				startedMs = ts
			}
			if ts > updatedMs {
				updatedMs = ts
			}
		}
		rType, _ := row["type"].(string)
		payload, _ := row["payload"].(map[string]any)
		if rType != "session_meta" && rType != "turn_context" {
			metadataOnly = false
		}
		switch rType {
		case "session_meta":
			// Forks can contain another session_meta from the copied history.
			// The first header owns the file, project and session identity.
			if payload != nil && !hasID {
				if v, _ := payload["id"].(string); v != "" {
					hasID = true
					id = v
				}
				if v, _ := payload["cwd"].(string); v != "" {
					cwd = v
				}
				if g, ok := payload["git"].(map[string]any); ok {
					if b, _ := g["branch"].(string); strings.TrimSpace(b) != "" {
						branch = strings.TrimSpace(b)
					}
				}
				if m, _ := payload["model"].(string); strings.TrimSpace(m) != "" {
					if lastModel != "" && lastModel != strings.TrimSpace(m) {
						usage.window, usage.lastInput, usage.recent = 0, 0, nil
					}
					lastModel = strings.TrimSpace(m)
					models[lastModel] = true
				}
			}
		case "compacted":
			usage.compact()
		case "turn_context":
			if payload != nil {
				if cwd == "" {
					if v, _ := payload["cwd"].(string); v != "" {
						cwd = v
					}
				}
				if m, _ := payload["model"].(string); strings.TrimSpace(m) != "" {
					if lastModel != "" && lastModel != strings.TrimSpace(m) {
						usage.window, usage.lastInput, usage.recent = 0, 0, nil
					}
					lastModel = strings.TrimSpace(m)
					models[lastModel] = true
				}
			}
		case "token_usage_record":
			// Newer Codex builds emit both this record and a token_count for
			// the same reply. Use records only if the rollout has no counts.
			if usage.prev != (localTokenCount{}) {
				break
			}
			response, _ := payload["response_id"].(string)
			thread, _ := payload["thread_id"].(string)
			if (thread != "" && thread != id) || (response != "" && responses[response]) {
				break
			}
			responses[response] = true
			name, _ := payload["model"].(string)
			if name == "" {
				name = lastModel
			} else {
				recordModel = name
			}
			records.codex(ts, name, map[string]any{
				"total_token_usage": payload["thread_token_usage"],
				"last_token_usage":  payload["usage"],
			})
		case "event_msg":
			if payload == nil {
				return
			}
			pType, _ := payload["type"].(string)
			switch pType {
			case "token_count":
				if info, ok := payload["info"].(map[string]any); ok {
					usage.codex(ts, lastModel, info)
				}
			case "context_compacted":
				usage.compact()
			case "user_message":
				txt := extractAnyText(payload["message"])
				if short := cleanLocalSnippet(txt, 100); short != "" {
					if first == "" {
						first = short
					}
					eventTurns++
					usage.user(ts, lastModel)
					preview = appendPreviewMsg(preview, "user", cleanLocalSnippet(txt, maxChars), maxPreview)
				}
			case "agent_message":
				txt := extractAnyText(payload["message"])
				if s := cleanLocalSnippet(txt, maxChars); s != "" {
					preview = appendPreviewMsg(preview, "assistant", s, maxPreview)
				}
			}
		case "response_item":
			if payload == nil {
				return
			}
			pType, _ := payload["type"].(string)
			if pType == "function_call" || pType == "custom_tool_call" {
				usage.tool(ts, lastModel, payload)
			} else if role, _ := payload["role"].(string); role == "user" || role == "assistant" {
				txt := extractAnyText(payload["content"])
				if role == "user" {
					if short := cleanLocalSnippet(txt, 100); short != "" {
						if first == "" {
							first = short
						}
						if eventTurns == 0 {
							fallbackTurn = ts
						}
						preview = appendPreviewMsg(preview, "user", cleanLocalSnippet(txt, maxChars), maxPreview)
					}
				} else if s := cleanLocalSnippet(txt, maxChars); s != "" {
					preview = appendPreviewMsg(preview, "assistant", s, maxPreview)
				}
			}
		}
		if title == "" && titles != nil {
			title = titles[strings.ToLower(id)]
		}
	})
	if !valid {
		return model.AILocalAgentSession{}, false
	}
	if id == "" {
		return model.AILocalAgentSession{}, false
	}
	if title == "" || title == id {
		title = first
	}
	if title == "" {
		title = id
	}
	if branch == "" && cwd != "" {
		branch = readGitBranchReadOnly(cwd, branchCache)
	}
	if eventTurns == 0 && first != "" {
		usage.user(fallbackTurn, lastModel)
	}
	if usage.prev == (localTokenCount{}) && records.prev != (localTokenCount{}) {
		if recordModel != "" {
			lastModel = recordModel
		}
		for _, row := range usage.days {
			target := records.slice(row.AtMs, row.Model)
			target.Turns += row.Turns
			target.Tools += row.Tools
		}
		for _, row := range records.days {
			if row.Model != "" && row.Calls > 0 {
				models[row.Model] = true
			}
		}
		records.compactions, records.repeated, records.window = usage.compactions, usage.repeated, usage.window
		usage = records
	}
	// A copied log can be much newer than its last recorded interaction.
	if updatedMs == 0 {
		updatedMs = modMs
	}
	if startedMs == 0 {
		startedMs = updatedMs
	}
	result := model.AILocalAgentSession{
		MetadataOnly:    metadataOnly && hasID && !partial,
		FileBytes:       size,
		Partial:         partial,
		Client:          "codex",
		SessionID:       id,
		Title:           title,
		ProjectName:     pathBaseName(cwd),
		ProjectPath:     cwd,
		GitBranch:       branch,
		Model:           lastModel,
		Models:          sortedKeys(models),
		StartedAtMs:     startedMs,
		UpdatedAtMs:     updatedMs,
		FilePath:        filePath,
		PreviewMessages: preview,
	}
	usage.apply(&result)
	return result, true
}

// --- Claude Code (~/.claude/projects/**/*.jsonl) ---

func scanClaudeJSONL(ctx context.Context, projectsDir string, branchCache map[string]string, limit int, cache *localFileCache) []model.AILocalAgentSession {
	files := collectRecentFiles(projectsDir, limit, ".jsonl")
	if len(files) == 0 {
		return nil
	}
	var out []model.AILocalAgentSession
	for _, f := range files {
		if ctx.Err() != nil {
			break
		}
		item, ok := cache.read(f, func() (model.AILocalAgentSession, bool) {
			return parseClaudeFile(f.path, f.modMs, f.size, branchCache, 6, maxLocalSnippetRunes)
		})
		if ok {
			out = append(out, item)
		}
	}
	return out
}

func loadClaudeJSONLPreview(filePath string, maxCount int) []model.AILocalAgentMessage {
	info, err := os.Stat(filePath)
	if err != nil || info.IsDir() {
		return nil
	}
	item, ok := parseClaudeFile(filePath, info.ModTime().UnixMilli(), info.Size(), map[string]string{}, maxCount, maxLocalPreviewRunes)
	if !ok {
		return nil
	}
	return item.PreviewMessages
}

func parseClaudeFile(filePath string, modMs, size int64, branchCache map[string]string, maxPreview, maxChars int) (model.AILocalAgentSession, bool) {
	stem := strings.TrimSuffix(filepath.Base(filePath), filepath.Ext(filePath))
	id := stem
	type usageRec struct {
		in, out, cr, cw, at int64
		model               string
	}
	var (
		cwd, branch, title, first, lastModel string
		autoTitle, summary                   string
		forkHead, hasMessage                 bool
		startedMs                            int64
		updatedMs                            int64
		usage                                localUsageTracker
		variantOrder                         []string
		contextStart                         int
		seenTools                            = map[string]bool{}
		models                               = map[string]bool{}
		byMsg                                = map[string]usageRec{}
		anonIdx                              int
		preview                              []model.AILocalAgentMessage
	)

	valid, partial := walkAgentLines(filePath, func(row map[string]any) {
		ts := parseAnyTimestampMs(row["timestamp"])
		if ts > 0 {
			if startedMs == 0 || ts < startedMs {
				startedMs = ts
			}
			if ts > updatedMs {
				updatedMs = ts
			}
		}
		if v, _ := row["sessionId"].(string); v != "" {
			id = v
		}
		if cwd == "" {
			if v, _ := row["cwd"].(string); v != "" {
				cwd = v
			}
		}
		if branch == "" {
			if v, _ := row["gitBranch"].(string); strings.TrimSpace(v) != "" {
				branch = strings.TrimSpace(v)
			}
		}
		rType, _ := row["type"].(string)
		switch rType {
		case "fork-context-ref":
			// A fork can start with the parent's last reply and its usage.
			forkHead = !hasMessage
		case "system":
			if row["subtype"] == "compact_boundary" {
				usage.compact()
				contextStart = len(variantOrder)
			}
		case "custom-title":
			if v := cleanLocalSnippet(row["customTitle"], 100); v != "" {
				title = v
			}
		case "ai-title":
			if v := cleanLocalSnippet(row["aiTitle"], 100); v != "" {
				autoTitle = v
			}
		case "summary":
			if v := cleanLocalSnippet(row["summary"], 100); v != "" {
				summary = v
			}
		case "assistant":
			if forkHead {
				return
			}
			msg, ok := row["message"].(map[string]any)
			if !ok {
				return
			}
			hasMessage = true
			m, _ := msg["model"].(string)
			m = strings.TrimSpace(m)
			if m != "" && !strings.HasPrefix(m, "<") {
				lastModel = m
				models[m] = true
			}
			if content, ok := msg["content"].([]any); ok {
				for _, b := range content {
					if bm, ok := b.(map[string]any); ok && bm["type"] == "tool_use" {
						toolID, _ := bm["id"].(string)
						if toolID == "" || !seenTools[toolID] {
							usage.tool(ts, lastModel, bm)
							seenTools[toolID] = true
						}
					}
				}
			}
			if s := cleanLocalSnippet(extractAnyText(msg["content"]), maxChars); s != "" {
				preview = appendPreviewMsg(preview, "assistant", s, maxPreview)
			}
			if u, ok := msg["usage"].(map[string]any); ok {
				usage.cacheReported = usage.cacheReported || u["cache_read_input_tokens"] != nil
				slot, _ := msg["id"].(string)
				if slot == "" {
					slot, _ = row["requestId"].(string)
				}
				if slot == "" {
					anonIdx++
					slot = "anon_" + strconv.Itoa(anonIdx)
				}
				if _, seen := byMsg[slot]; !seen {
					variantOrder = append(variantOrder, slot)
				}
				byMsg[slot] = usageRec{
					at:    ts,
					in:    anyInt64(u["input_tokens"]),
					out:   anyInt64(u["output_tokens"]),
					cr:    anyInt64(u["cache_read_input_tokens"]),
					cw:    anyInt64(u["cache_creation_input_tokens"]),
					model: m,
				}
			}
		default:
			if row["isMeta"] == true || row["isCompactSummary"] == true || row["toolUseResult"] != nil {
				return
			}
			var userContent any
			if rType == "user" {
				if msg, ok := row["message"].(map[string]any); ok {
					userContent = msg["content"]
				}
			} else if row["role"] == "user" {
				userContent = row["content"]
			}
			if userContent != nil {
				forkHead = false
				hasMessage = true
				txt := extractAnyText(userContent)
				if short := cleanLocalSnippet(txt, 100); short != "" {
					usage.user(ts, lastModel)
					if first == "" {
						first = short
					}
					preview = appendPreviewMsg(preview, "user", cleanLocalSnippet(txt, maxChars), maxPreview)
				}
			}
		}
	})
	if !valid || !hasMessage {
		return model.AILocalAgentSession{}, false
	}
	// Claude writes the parent's sessionId into subagent logs. Keep each
	// agent's own requests without letting a newer child hide its parent.
	if filepath.Base(filepath.Dir(filePath)) == "subagents" || strings.HasPrefix(stem, "agent-") {
		if id != stem {
			id += "/" + stem
		}
	}
	for _, candidate := range []string{title, autoTitle, summary, first} {
		if candidate != "" && candidate != id && !localAgentUUIDRe.MatchString(candidate) {
			title = candidate
			break
		}
	}
	if branch == "" && cwd != "" {
		branch = readGitBranchReadOnly(cwd, branchCache)
	}
	// Streaming updates are deduplicated before accounting. Replay only
	// the current epoch into live context, retaining lifetime costs/peaks.
	var previousModel string
	for i, slot := range variantOrder {
		rec := byMsg[slot]
		m := rec.model
		if m == "" {
			m = lastModel
		}
		if previousModel != m {
			usage.recent = nil
			previousModel = m
		}
		usage.record(rec.at, m, localTokenCount{input: rec.in, output: rec.out, cached: rec.cr, written: rec.cw}, rec.in+rec.cr+rec.cw)
		if i+1 == contextStart {
			usage.lastInput, usage.recent = 0, nil
		}
	}
	// A copied log can be much newer than its last recorded interaction.
	if updatedMs == 0 {
		updatedMs = modMs
	}
	if startedMs == 0 {
		startedMs = updatedMs
	}
	result := model.AILocalAgentSession{
		FileBytes:       size,
		Partial:         partial,
		Client:          "claude-code",
		SessionID:       id,
		Title:           title,
		ProjectName:     pathBaseName(cwd),
		ProjectPath:     cwd,
		GitBranch:       branch,
		Model:           lastModel,
		Models:          sortedKeys(models),
		StartedAtMs:     startedMs,
		UpdatedAtMs:     updatedMs,
		FilePath:        filePath,
		PreviewMessages: preview,
	}
	usage.apply(&result)
	return result, true
}

// --- Gemini CLI (~/.gemini/tmp/*/chats/session-*.json) ---

func scanGeminiCLIJSON(ctx context.Context, tmpDir string, branchCache map[string]string, limit int, cache *localFileCache) []model.AILocalAgentSession {
	files := collectRecentFiles(tmpDir, limit, ".json")
	var out []model.AILocalAgentSession
	for _, f := range files {
		if ctx.Err() != nil {
			break
		}
		slashed := filepath.ToSlash(f.path)
		if !strings.Contains(slashed, "/chats/") || !strings.HasPrefix(filepath.Base(f.path), "session-") {
			continue
		}
		item, ok := cache.read(f, func() (model.AILocalAgentSession, bool) {
			return parseGeminiCLIFile(f.path, f.modMs, branchCache, 6, maxLocalSnippetRunes)
		})
		if ok {
			out = append(out, item)
		}
	}
	return out
}

func loadGeminiJSONPreview(filePath string, maxCount int) []model.AILocalAgentMessage {
	info, err := os.Stat(filePath)
	if err != nil || info.IsDir() {
		return nil
	}
	item, ok := parseGeminiCLIFile(filePath, info.ModTime().UnixMilli(), map[string]string{}, maxCount, maxLocalPreviewRunes)
	if !ok {
		return nil
	}
	return item.PreviewMessages
}

func parseGeminiCLIFile(filePath string, modMs int64, branchCache map[string]string, maxPreview, maxChars int) (model.AILocalAgentSession, bool) {
	raw := readBoundedFile(filePath, 32<<20, false)
	if raw == "" {
		return model.AILocalAgentSession{}, false
	}
	var obj map[string]any
	if json.Unmarshal([]byte(raw), &obj) != nil {
		return model.AILocalAgentSession{}, false
	}
	id, _ := obj["sessionId"].(string)
	if id == "" {
		id = strings.TrimSuffix(filepath.Base(filePath), ".json")
	}
	cwd, _ := obj["cwd"].(string)
	branch, _ := obj["gitBranch"].(string)
	startedMs := parseAnyTimestampMs(obj["startTime"])
	updatedMs := parseAnyTimestampMs(obj["lastUpdated"])
	if updatedMs == 0 {
		updatedMs = modMs
	}
	if startedMs == 0 {
		startedMs = updatedMs
	}
	var (
		first, lastModel string
		usage            localUsageTracker
		models           = map[string]bool{}
		preview          []model.AILocalAgentMessage
	)
	if msgs, ok := obj["messages"].([]any); ok {
		for _, mRaw := range msgs {
			m, ok := mRaw.(map[string]any)
			if !ok {
				continue
			}
			ts := parseAnyTimestampMs(m["timestamp"])
			mType, _ := m["type"].(string)
			if mType == "" {
				mType, _ = m["role"].(string)
			}
			if mv, _ := m["model"].(string); strings.TrimSpace(mv) != "" {
				lastModel = strings.TrimSpace(mv)
				models[lastModel] = true
			}
			txt := extractAnyText(m["content"])
			if mType == "user" {
				usage.user(ts, lastModel)
				if first == "" {
					first = cleanLocalSnippet(txt, 100)
				}
				if s := cleanLocalSnippet(txt, maxChars); s != "" {
					preview = appendPreviewMsg(preview, "user", s, maxPreview)
				}
			} else if mType == "gemini" || mType == "assistant" || mType == "model" {
				if s := cleanLocalSnippet(txt, maxChars); s != "" {
					preview = appendPreviewMsg(preview, "assistant", s, maxPreview)
				}
			}
			if tc, ok := m["toolCalls"].([]any); ok {
				for _, raw := range tc {
					tool, _ := raw.(map[string]any)
					usage.tool(ts, lastModel, tool)
				}
			}
			if t, ok := m["tokens"].(map[string]any); ok {
				rawIn := anyInt64(t["input"])
				usage.cacheReported = usage.cacheReported || t["cached"] != nil
				cached := anyInt64(t["cached"])
				cached = min(rawIn, cached)
				usage.record(ts, lastModel, localTokenCount{input: rawIn - cached, cached: cached, output: anyInt64(t["output"]), reasoning: anyInt64(t["thoughts"])}, rawIn)
			}
		}
	}
	if branch == "" && cwd != "" {
		branch = readGitBranchReadOnly(cwd, branchCache)
	}
	title := first
	if title == "" {
		title = id
	}
	result := model.AILocalAgentSession{
		Client:          "gemini-cli",
		SessionID:       id,
		Title:           title,
		ProjectName:     pathBaseName(cwd),
		ProjectPath:     cwd,
		GitBranch:       branch,
		Model:           lastModel,
		Models:          sortedKeys(models),
		StartedAtMs:     startedMs,
		UpdatedAtMs:     updatedMs,
		FilePath:        filePath,
		PreviewMessages: preview,
	}
	usage.apply(&result)
	return result, true
}

// --- Shared helpers ---

type recentFile struct {
	path  string
	modMs int64
	modNS int64
	size  int64
}

func collectRecentFiles(root string, limit int, extensions ...string) []recentFile {
	info, err := os.Stat(root)
	if err != nil || !info.IsDir() {
		return nil
	}
	var out []recentFile
	_ = filepath.WalkDir(root, func(p string, d os.DirEntry, err error) error {
		if err != nil {
			return nil
		}
		if d.Type()&os.ModeSymlink != 0 {
			if d.IsDir() {
				return filepath.SkipDir
			}
			return nil
		}
		name := strings.ToLower(d.Name())
		if d.IsDir() || !slices.ContainsFunc(extensions, func(ext string) bool { return strings.HasSuffix(name, ext) }) {
			return nil
		}
		fi, err := d.Info()
		if err != nil || !fi.Mode().IsRegular() || fi.Size() <= 0 {
			return nil
		}
		out = append(out, recentFile{path: p, modMs: fi.ModTime().UnixMilli(), modNS: fi.ModTime().UnixNano(), size: fi.Size()})
		return nil
	})
	sort.Slice(out, func(i, j int) bool { return out[i].modMs > out[j].modMs })
	if len(out) > limit {
		out = out[:limit]
	}
	return out
}

func readBoundedFile(path string, maxBytes int64, tail bool) string {
	f, err := os.Open(path)
	if err != nil {
		return ""
	}
	defer f.Close()
	fi, err := f.Stat()
	if err != nil || !fi.Mode().IsRegular() || fi.Size() <= 0 {
		return ""
	}
	size := fi.Size()
	toRead := min(size, maxBytes)
	if tail && size > toRead {
		if _, err := f.Seek(size-toRead, io.SeekStart); err != nil {
			return ""
		}
	}
	buf := make([]byte, toRead)
	n, _ := io.ReadFull(f, buf)
	return string(buf[:n])
}

func readGitBranchReadOnly(dirPath string, cache map[string]string) string {
	key := strings.TrimSpace(dirPath)
	if key == "" || !filepath.IsAbs(key) || strings.HasPrefix(key, "//") || strings.HasPrefix(key, `\\`) {
		return ""
	}
	if cached, ok := cache[key]; ok {
		return cached
	}
	branch := ""
	cur := filepath.Clean(key)
	for depth := 0; depth < 4; depth++ {
		dotGit := filepath.Join(cur, ".git")
		fi, err := os.Lstat(dotGit)
		if err == nil {
			var headPath string
			if fi.IsDir() {
				headPath = filepath.Join(dotGit, "HEAD")
			} else if fi.Mode().IsRegular() {
				ptr := readBoundedFile(dotGit, 1024, false)
				for _, line := range strings.Split(ptr, "\n") {
					line = strings.TrimSpace(line)
					if strings.HasPrefix(strings.ToLower(line), "gitdir:") {
						target := strings.TrimSpace(line[len("gitdir:"):])
						if strings.HasPrefix(target, "//") || strings.HasPrefix(target, "\\\\") {
							break
						}
						if !filepath.IsAbs(target) {
							target = filepath.Join(cur, target)
						}
						headPath = filepath.Join(target, "HEAD")
						break
					}
				}
			}
			if headPath != "" {
				head := strings.TrimSpace(readBoundedFile(headPath, 256, false))
				if strings.HasPrefix(head, "ref:") {
					ref := strings.TrimSpace(head[4:])
					branch = strings.TrimPrefix(ref, "refs/heads/")
				} else if len(head) >= 7 {
					branch = head[:7]
				}
				break
			}
		}
		parent := filepath.Dir(cur)
		if parent == cur {
			break
		}
		cur = parent
	}
	cache[key] = branch
	return branch
}

func pathBaseName(p string) string {
	clean := strings.TrimRight(strings.ReplaceAll(strings.TrimSpace(p), "\\", "/"), "/")
	if clean == "" {
		return ""
	}
	if idx := strings.LastIndex(clean, "/"); idx >= 0 {
		return clean[idx+1:]
	}
	return clean
}

func cleanLocalSnippet(raw any, maxRunes int) string {
	s, ok := raw.(string)
	if !ok {
		return ""
	}
	s = strings.TrimSpace(s)
	if s == "" || strings.HasPrefix(s, "# AGENTS.md instructions") || strings.HasPrefix(s, "<INSTRUCTIONS>") {
		return ""
	}
	s = strings.TrimSpace(localAgentContextRe.ReplaceAllString(s, " "))
	if loc := localAgentReqRe.FindStringIndex(s); loc != nil {
		s = strings.TrimSpace(s[loc[1]:])
	}
	if strings.HasPrefix(s, "<") || strings.HasPrefix(s, "# Files mentioned") || strings.HasPrefix(s, "# Context from my IDE") || localAgentUUIDRe.MatchString(s) {
		return ""
	}
	s = strings.TrimSpace(localAgentWSRe.ReplaceAllString(s, " "))
	runes := []rune(s)
	if len(runes) <= maxRunes {
		return s
	}
	return string(runes[:maxRunes-1]) + "…"
}

func extractAnyText(v any) string {
	switch x := v.(type) {
	case string:
		return x
	case []any:
		var b strings.Builder
		for _, item := range x {
			m, ok := item.(map[string]any)
			if !ok {
				continue
			}
			t, _ := m["type"].(string)
			if t != "" && t != "text" && t != "input_text" && t != "output_text" {
				continue
			}
			if txt, _ := m["text"].(string); strings.TrimSpace(txt) != "" {
				if b.Len() > 0 {
					b.WriteByte(' ')
				}
				b.WriteString(strings.TrimSpace(txt))
			}
		}
		return b.String()
	default:
		return ""
	}
}

func appendPreviewMsg(target []model.AILocalAgentMessage, role, text string, maxCount int) []model.AILocalAgentMessage {
	if text == "" {
		return target
	}
	if len(target) > 0 && target[len(target)-1].Role == role && target[len(target)-1].Text == text {
		return target
	}
	if len(target) < maxCount {
		return append(target, model.AILocalAgentMessage{Role: role, Text: text})
	}
	if maxCount >= 4 {
		target = append(target[:2], target[3:]...)
		return append(target, model.AILocalAgentMessage{Role: role, Text: text})
	}
	return target
}

func anyInt64(v any) int64 {
	switch x := v.(type) {
	case float64:
		if x < 0 {
			return 0
		}
		return int64(x)
	case int64:
		return max(0, x)
	case int:
		return max(0, int64(x))
	default:
		return 0
	}
}

func normalizeEpochMs(primary, fallback int64) int64 {
	v := primary
	if v <= 0 {
		v = fallback
	}
	if v > 0 && v < 1_000_000_000_000 {
		return v * 1000
	}
	return v
}

func parseAnyTimestampMs(v any) int64 {
	switch x := v.(type) {
	case float64:
		return normalizeEpochMs(int64(x), 0)
	case int64:
		return normalizeEpochMs(x, 0)
	case string:
		return parseFlexibleTimeMs(x)
	default:
		return 0
	}
}

func parseFlexibleTimeMs(s string) int64 {
	s = strings.TrimSpace(s)
	if s == "" {
		return 0
	}
	for _, layout := range []string{
		time.RFC3339Nano,
		time.RFC3339,
		"2006-01-02 15:04:05.999999999-07:00",
		"2006-01-02 15:04:05.999999999Z07:00",
		"2006-01-02 15:04:05-07:00",
		"2006-01-02 15:04:05",
	} {
		if t, err := time.Parse(layout, s); err == nil {
			return t.UnixMilli()
		}
	}
	return 0
}

func sortedKeys(m map[string]bool) []string {
	if len(m) == 0 {
		return nil
	}
	out := make([]string, 0, len(m))
	for k := range m {
		out = append(out, k)
	}
	slices.Sort(out)
	return out
}

type localModelRate struct {
	pattern    string
	in, out    float64
	cacheRead  float64
	cacheWrite float64
}

var localKnownRates = []localModelRate{
	{pattern: "gpt-5-nano", in: 0.05, out: 0.4, cacheRead: 0.005},
	{pattern: "gpt-5-mini", in: 0.25, out: 2.0, cacheRead: 0.025},
	{pattern: "gpt-5", in: 1.25, out: 10.0, cacheRead: 0.125},
	{pattern: "o4-mini", in: 1.1, out: 4.4, cacheRead: 0.275},
	{pattern: "o3", in: 2.0, out: 8.0, cacheRead: 0.5},
	{pattern: "gpt-4.1-mini", in: 0.4, out: 1.6, cacheRead: 0.1},
	{pattern: "gpt-4.1", in: 2.0, out: 8.0, cacheRead: 0.5},
	{pattern: "gpt-4o-mini", in: 0.15, out: 0.6, cacheRead: 0.075},
	{pattern: "gpt-4o", in: 2.5, out: 10.0, cacheRead: 1.25},
	{pattern: "claude-opus-4", in: 15.0, out: 75.0, cacheRead: 1.5, cacheWrite: 18.75},
	{pattern: "claude-sonnet-4", in: 3.0, out: 15.0, cacheRead: 0.3, cacheWrite: 3.75},
	{pattern: "claude-haiku-4", in: 1.0, out: 5.0, cacheRead: 0.1, cacheWrite: 1.25},
	{pattern: "claude-3-7-sonnet", in: 3.0, out: 15.0, cacheRead: 0.3, cacheWrite: 3.75},
	{pattern: "claude-3-5-sonnet", in: 3.0, out: 15.0, cacheRead: 0.3, cacheWrite: 3.75},
	{pattern: "gemini-2.5-pro", in: 1.25, out: 10.0, cacheRead: 0.31},
	{pattern: "gemini-2.5-flash", in: 0.3, out: 2.5, cacheRead: 0.075},
	{pattern: "deepseek-reasoner", in: 0.55, out: 2.19, cacheRead: 0.14},
	{pattern: "deepseek-chat", in: 0.27, out: 1.1, cacheRead: 0.07},
	{pattern: "deepseek-flash", in: 0.27, out: 1.1, cacheRead: 0.07},
	{pattern: "kimi-k2", in: 0.6, out: 2.5, cacheRead: 0.15},
	{pattern: "glm-4", in: 0.5, out: 1.5},
	{pattern: "qwen3-coder", in: 0.4, out: 1.6},
}

func estimateLocalCostUSD(modelID string, inTok, outTok, cacheRead, cacheWrite int64) (float64, bool) {
	if inTok+outTok+cacheRead+cacheWrite <= 0 {
		return 0, false
	}
	key := strings.ToLower(strings.TrimSpace(modelID))
	if idx := strings.LastIndex(key, "/"); idx >= 0 && idx+1 < len(key) {
		key = key[idx+1:]
	}
	if key == "" {
		return 0, false
	}
	for _, r := range localKnownRates {
		if key == r.pattern || strings.Contains(key, r.pattern) {
			cr := r.cacheRead
			if cr <= 0 {
				cr = r.in * 0.25
			}
			cw := r.cacheWrite
			if cw <= 0 {
				cw = r.in * 1.25
			}
			cost := (float64(inTok)*r.in + float64(outTok)*r.out + float64(cacheRead)*cr + float64(cacheWrite)*cw) / 1e6
			return cost, true
		}
	}
	return 0, false
}

// Keep unused sql import check clean when only driver methods are invoked.
var _ *sql.DB
