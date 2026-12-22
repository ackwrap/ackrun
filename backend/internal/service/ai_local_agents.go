//go:build with_ai

package service

import (
	"bufio"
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
	"strings"
	"time"

	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/store"
)

const (
	maxLocalAgentSessions  = 200
	maxLocalPreviewCount   = 18
	maxLocalFileFullRead   = 2 << 20
	maxLocalHeadTailRead   = 256 << 10
	maxLocalSnippetRunes   = 180
	maxLocalPreviewRunes   = 360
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
		appendUnique(scanCodexJSONL(ctx, filepath.Join(home, ".codex"), branchCache, maxTotal))
		// 4. Claude Code (~/.claude/projects/**/*.jsonl)
		appendUnique(scanClaudeJSONL(ctx, filepath.Join(home, ".claude", "projects"), branchCache, maxTotal))
		// 5. Gemini CLI (~/.gemini/tmp/*/chats/session-*.json)
		appendUnique(scanGeminiCLIJSON(ctx, filepath.Join(home, ".gemini", "tmp"), branchCache, maxTotal))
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

	qCtx, cancel := context.WithTimeout(ctx, 4*time.Second)
	defer cancel()

	// Verify modern session_v2 schema exists.
	var hasV2 int
	if err := db.QueryRowContext(qCtx, `SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name='session_v2'`).Scan(&hasV2); err != nil || hasV2 == 0 {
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
	rows, err := db.QueryContext(qCtx, query, limit)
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
		costKnown := cost > 0
		if !costKnown && modelID != "" && (tokIn+tokOut+tokCR+tokCW) > 0 {
			if est, ok := estimateLocalCostUSD(modelID, tokIn, tokOut, tokCR, tokCW); ok {
				cost = est
				costKnown = true
			}
		}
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
			OutputTokens:     max(0, tokOut),
			CacheReadTokens:  max(0, tokCR),
			CacheWriteTokens: max(0, tokCW),
			ReasoningTokens:  max(0, tokReason),
			EstimatedCostUSD: max(0.0, cost),
			CostKnown:        costKnown,
			Turns:            max(0, turns),
			ToolCalls:        max(0, toolCalls),
			StartedAtMs:      normalizeEpochMs(createdMs, updatedMs),
			UpdatedAtMs:      normalizeEpochMs(updatedMs, createdMs),
			FilePath:         dbPath,
		})
	}
	return out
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

	rows, err := db.QueryContext(qCtx, `
		SELECT
			conversation_id,
			COALESCE(title, ''),
			COALESCE(preview, ''),
			COALESCE(step_count, 0),
			COALESCE(CAST(last_modified_time AS TEXT), ''),
			COALESCE(workspace_uris, ''),
			COALESCE(project_id, '')
		FROM conversation_summaries
		ORDER BY last_modified_time DESC
		LIMIT ?
	`, limit)
	if err != nil {
		return nil
	}
	defer rows.Close()

	var out []model.AILocalAgentSession
	for rows.Next() {
		var (
			id, title, preview, modTimeRaw, workspaceURIs, projectID string
			steps                                                    int
		)
		if err := rows.Scan(&id, &title, &preview, &steps, &modTimeRaw, &workspaceURIs, &projectID); err != nil {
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
			cleanTitle = id
		}
		updatedMs := parseFlexibleTimeMs(modTimeRaw)
		if updatedMs == 0 {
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
			Turns:           max(0, steps),
			StartedAtMs:     updatedMs,
			UpdatedAtMs:     updatedMs,
			FilePath:        dbPath,
			PreviewMessages: previewMsgs,
		})
	}
	return out
}

func loadAntigravityPreview(ctx context.Context, agyRoot, sessionID string, maxCount int) []model.AILocalAgentMessage {
	// First check brain/<id>/.system_generated/logs/transcript.jsonl if present.
	if !strings.ContainsAny(sessionID, `/\`) && sessionID != "." && sessionID != ".." {
		transcript := filepath.Join(agyRoot, "brain", sessionID, ".system_generated", "logs", "transcript.jsonl")
		if raw := readBoundedFile(transcript, maxLocalHeadTailRead, false); raw != "" {
			var msgs []model.AILocalAgentMessage
			scanner := bufio.NewScanner(strings.NewReader(raw))
			scanner.Buffer(make([]byte, 0, 64<<10), 1<<20)
			for scanner.Scan() {
				var row map[string]any
				if json.Unmarshal(scanner.Bytes(), &row) != nil {
					continue
				}
				role, _ := row["role"].(string)
				if role != "user" && role != "assistant" && role != "model" {
					continue
				}
				if role == "model" {
					role = "assistant"
				}
				txt := extractAnyText(row["text"])
				if txt == "" {
					txt = extractAnyText(row["content"])
				}
				if snippet := cleanLocalSnippet(txt, maxLocalPreviewRunes); snippet != "" {
					msgs = appendPreviewMsg(msgs, role, snippet, maxCount)
				}
			}
			if len(msgs) > 0 {
				return msgs
			}
		}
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
	raw := readBoundedFile(filepath.Join(codexDir, "session_index.jsonl"), 4<<20, true)
	if raw == "" {
		return titles
	}
	for _, line := range strings.Split(raw, "\n") {
		var row struct {
			ID         string `json:"id"`
			ThreadName string `json:"thread_name"`
		}
		if json.Unmarshal([]byte(line), &row) == nil && row.ID != "" {
			if t := cleanLocalSnippet(row.ThreadName, 100); t != "" && t != row.ID {
				titles[strings.ToLower(row.ID)] = t
			}
		}
	}
	return titles
}

func scanCodexJSONL(ctx context.Context, codexDir string, branchCache map[string]string, limit int) []model.AILocalAgentSession {
	sessionsDir := filepath.Join(codexDir, "sessions")
	files := collectRecentFiles(sessionsDir, ".jsonl", limit)
	if len(files) == 0 {
		return nil
	}
	titles := readCodexTitles(codexDir)
	var out []model.AILocalAgentSession
	for _, f := range files {
		if ctx.Err() != nil {
			break
		}
		if item, ok := parseCodexFile(f.path, f.modMs, f.size, titles, branchCache, 6, maxLocalSnippetRunes); ok {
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

func parseCodexFile(filePath string, modMs, size int64, titles map[string]string, branchCache map[string]string, maxPreview, maxChars int) (model.AILocalAgentSession, bool) {
	id := strings.TrimSuffix(filepath.Base(filePath), filepath.Ext(filePath))
	if len(id) >= 36 && localAgentUUIDRe.MatchString(id) {
		id = id[len(id)-36:]
	}
	var (
		cwd, branch, title, first, lastModel string
		startedMs                            int64
		updatedMs                            = modMs
		hasTotal                             bool
		totIn, totOut, totCR, totReason      int64
		deltaIn, deltaOut, deltaCR, deltaRsn int64
		turns, toolCalls                     int
		models                               = map[string]bool{}
		preview                              []model.AILocalAgentMessage
	)

	scanChunk := func(raw string) {
		for _, line := range strings.Split(raw, "\n") {
			if strings.TrimSpace(line) == "" {
				continue
			}
			var row map[string]any
			if json.Unmarshal([]byte(line), &row) != nil {
				continue
			}
			if ts := parseAnyTimestampMs(row["timestamp"]); ts > 0 {
				if startedMs == 0 || ts < startedMs {
					startedMs = ts
				}
				if ts > updatedMs {
					updatedMs = ts
				}
			}
			rType, _ := row["type"].(string)
			payload, _ := row["payload"].(map[string]any)
			switch rType {
			case "session_meta":
				if payload != nil {
					if v, _ := payload["id"].(string); v != "" {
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
						lastModel = strings.TrimSpace(m)
						models[lastModel] = true
					}
				}
			case "turn_context":
				if payload != nil {
					if cwd == "" {
						if v, _ := payload["cwd"].(string); v != "" {
							cwd = v
						}
					}
					if m, _ := payload["model"].(string); strings.TrimSpace(m) != "" {
						lastModel = strings.TrimSpace(m)
						models[lastModel] = true
					}
				}
			case "event_msg":
				if payload == nil {
					continue
				}
				pType, _ := payload["type"].(string)
				switch pType {
				case "token_count":
					if info, ok := payload["info"].(map[string]any); ok {
						if u, ok := info["total_token_usage"].(map[string]any); ok {
							hasTotal = true
							rawIn := anyInt64(u["input_tokens"])
							cached := anyInt64(u["cached_input_tokens"])
							if rawIn >= cached {
								totIn = rawIn - cached
							} else {
								totIn = rawIn
							}
							totCR = cached
							totOut = anyInt64(u["output_tokens"])
							totReason = anyInt64(u["reasoning_output_tokens"])
						} else if u, ok := info["last_token_usage"].(map[string]any); ok {
							rawIn := anyInt64(u["input_tokens"])
							cached := anyInt64(u["cached_input_tokens"])
							if rawIn >= cached {
								deltaIn += rawIn - cached
							} else {
								deltaIn += rawIn
							}
							deltaCR += cached
							deltaOut += anyInt64(u["output_tokens"])
							deltaRsn += anyInt64(u["reasoning_output_tokens"])
						}
					}
				case "user_message":
					txt := extractAnyText(payload["message"])
					if short := cleanLocalSnippet(txt, 100); short != "" {
						if first == "" {
							first = short
						}
						turns++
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
					continue
				}
				pType, _ := payload["type"].(string)
				if pType == "function_call" || pType == "custom_tool_call" {
					toolCalls++
				} else if role, _ := payload["role"].(string); role == "user" || role == "assistant" {
					txt := extractAnyText(payload["content"])
					if role == "user" {
						if short := cleanLocalSnippet(txt, 100); short != "" {
							if first == "" {
								first = short
							}
							if turns == 0 {
								turns++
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
		}
	}

	if size <= maxLocalFileFullRead {
		raw := readBoundedFile(filePath, maxLocalFileFullRead, false)
		if raw == "" {
			return model.AILocalAgentSession{}, false
		}
		scanChunk(raw)
	} else {
		head := readBoundedFile(filePath, maxLocalHeadTailRead, false)
		if head == "" {
			return model.AILocalAgentSession{}, false
		}
		scanChunk(head)
		scanChunk(readBoundedFile(filePath, maxLocalHeadTailRead, true))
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
	if !hasTotal {
		totIn, totOut, totCR, totReason = deltaIn, deltaOut, deltaCR, deltaRsn
	}
	cost, costKnown := estimateLocalCostUSD(lastModel, totIn, totOut, totCR, 0)
	if startedMs == 0 {
		startedMs = updatedMs
	}
	return model.AILocalAgentSession{
		Client:           "codex",
		SessionID:        id,
		Title:            title,
		ProjectName:      pathBaseName(cwd),
		ProjectPath:      cwd,
		GitBranch:        branch,
		Model:            lastModel,
		Models:           sortedKeys(models),
		InputTokens:      totIn,
		OutputTokens:     totOut,
		CacheReadTokens:  totCR,
		ReasoningTokens:  totReason,
		EstimatedCostUSD: cost,
		CostKnown:        costKnown,
		Turns:            turns,
		ToolCalls:        toolCalls,
		StartedAtMs:      startedMs,
		UpdatedAtMs:      updatedMs,
		FilePath:         filePath,
		PreviewMessages:  preview,
	}, true
}

// --- Claude Code (~/.claude/projects/**/*.jsonl) ---

func scanClaudeJSONL(ctx context.Context, projectsDir string, branchCache map[string]string, limit int) []model.AILocalAgentSession {
	files := collectRecentFiles(projectsDir, ".jsonl", limit)
	if len(files) == 0 {
		return nil
	}
	var out []model.AILocalAgentSession
	for _, f := range files {
		if ctx.Err() != nil {
			break
		}
		if item, ok := parseClaudeFile(f.path, f.modMs, f.size, branchCache, 6, maxLocalSnippetRunes); ok {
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
	id := strings.TrimSuffix(filepath.Base(filePath), filepath.Ext(filePath))
	type usageRec struct {
		in, out, cr, cw int64
		model           string
	}
	var (
		cwd, branch, title, first, lastModel string
		startedMs                            int64
		updatedMs                            = modMs
		turns, toolCalls                     int
		models                               = map[string]bool{}
		byMsg                                = map[string]usageRec{}
		anonIdx                              int
		preview                              []model.AILocalAgentMessage
	)

	scanChunk := func(raw string) {
		for _, line := range strings.Split(raw, "\n") {
			if strings.TrimSpace(line) == "" {
				continue
			}
			var row map[string]any
			if json.Unmarshal([]byte(line), &row) != nil {
				continue
			}
			if ts := parseAnyTimestampMs(row["timestamp"]); ts > 0 {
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
			case "custom-title":
				if v := cleanLocalSnippet(row["customTitle"], 100); v != "" {
					title = v
				}
			case "assistant":
				msg, ok := row["message"].(map[string]any)
				if !ok {
					continue
				}
				m, _ := msg["model"].(string)
				m = strings.TrimSpace(m)
				if m != "" && !strings.HasPrefix(m, "<") {
					lastModel = m
					models[m] = true
				}
				if content, ok := msg["content"].([]any); ok {
					for _, b := range content {
						if bm, ok := b.(map[string]any); ok && bm["type"] == "tool_use" {
							toolCalls++
						}
					}
				}
				if s := cleanLocalSnippet(extractAnyText(msg["content"]), maxChars); s != "" {
					preview = appendPreviewMsg(preview, "assistant", s, maxPreview)
				}
				if u, ok := msg["usage"].(map[string]any); ok {
					slot, _ := msg["id"].(string)
					if slot == "" {
						slot, _ = row["requestId"].(string)
					}
					if slot == "" {
						anonIdx++
						slot = "anon_" + string(rune('0'+anonIdx%10)) + "_" + id
					}
					byMsg[slot] = usageRec{
						in:    anyInt64(u["input_tokens"]),
						out:   anyInt64(u["output_tokens"]),
						cr:    anyInt64(u["cache_read_input_tokens"]),
						cw:    anyInt64(u["cache_creation_input_tokens"]),
						model: m,
					}
				}
			default:
				if isMeta, _ := row["isMeta"].(bool); isMeta {
					continue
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
					txt := extractAnyText(userContent)
					if short := cleanLocalSnippet(txt, 100); short != "" {
						turns++
						if first == "" {
							first = short
						}
						preview = appendPreviewMsg(preview, "user", cleanLocalSnippet(txt, maxChars), maxPreview)
					}
				}
			}
		}
	}

	if size <= maxLocalFileFullRead {
		raw := readBoundedFile(filePath, maxLocalFileFullRead, false)
		if raw == "" {
			return model.AILocalAgentSession{}, false
		}
		scanChunk(raw)
	} else {
		head := readBoundedFile(filePath, maxLocalHeadTailRead, false)
		if head == "" {
			return model.AILocalAgentSession{}, false
		}
		scanChunk(head)
		scanChunk(readBoundedFile(filePath, maxLocalHeadTailRead, true))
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
	var totIn, totOut, totCR, totCW int64
	var totalCost float64
	var anyPriced bool
	for _, rec := range byMsg {
		totIn += rec.in
		totOut += rec.out
		totCR += rec.cr
		totCW += rec.cw
		m := rec.model
		if m == "" {
			m = lastModel
		}
		if est, ok := estimateLocalCostUSD(m, rec.in, rec.out, rec.cr, rec.cw); ok {
			totalCost += est
			anyPriced = true
		}
	}
	if startedMs == 0 {
		startedMs = updatedMs
	}
	return model.AILocalAgentSession{
		Client:           "claude-code",
		SessionID:        id,
		Title:            title,
		ProjectName:      pathBaseName(cwd),
		ProjectPath:      cwd,
		GitBranch:        branch,
		Model:            lastModel,
		Models:           sortedKeys(models),
		InputTokens:      totIn,
		OutputTokens:     totOut,
		CacheReadTokens:  totCR,
		CacheWriteTokens: totCW,
		EstimatedCostUSD: totalCost,
		CostKnown:        anyPriced,
		Turns:            turns,
		ToolCalls:        toolCalls,
		StartedAtMs:      startedMs,
		UpdatedAtMs:      updatedMs,
		FilePath:         filePath,
		PreviewMessages:  preview,
	}, true
}

// --- Gemini CLI (~/.gemini/tmp/*/chats/session-*.json) ---

func scanGeminiCLIJSON(ctx context.Context, tmpDir string, branchCache map[string]string, limit int) []model.AILocalAgentSession {
	files := collectRecentFiles(tmpDir, ".json", limit)
	var out []model.AILocalAgentSession
	for _, f := range files {
		if ctx.Err() != nil {
			break
		}
		slashed := filepath.ToSlash(f.path)
		if !strings.Contains(slashed, "/chats/") || !strings.HasPrefix(filepath.Base(f.path), "session-") {
			continue
		}
		if item, ok := parseGeminiCLIFile(f.path, f.modMs, branchCache, 6, maxLocalSnippetRunes); ok {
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
	raw := readBoundedFile(filePath, 1<<20, false)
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
		first, lastModel                string
		totIn, totOut, totCR, totReason int64
		turns, toolCalls                int
		models                          = map[string]bool{}
		preview                         []model.AILocalAgentMessage
	)
	if msgs, ok := obj["messages"].([]any); ok {
		for _, mRaw := range msgs {
			m, ok := mRaw.(map[string]any)
			if !ok {
				continue
			}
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
				turns++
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
				toolCalls += len(tc)
			}
			if t, ok := m["tokens"].(map[string]any); ok {
				rawIn := anyInt64(t["input"])
				cached := anyInt64(t["cached"])
				if rawIn >= cached {
					totIn += rawIn - cached
				} else {
					totIn += rawIn
				}
				totCR += cached
				totOut += anyInt64(t["output"])
				totReason += anyInt64(t["thoughts"])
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
	cost, costKnown := estimateLocalCostUSD(lastModel, totIn, totOut, totCR, 0)
	return model.AILocalAgentSession{
		Client:           "gemini-cli",
		SessionID:        id,
		Title:            title,
		ProjectName:      pathBaseName(cwd),
		ProjectPath:      cwd,
		GitBranch:        branch,
		Model:            lastModel,
		Models:           sortedKeys(models),
		InputTokens:      totIn,
		OutputTokens:     totOut,
		CacheReadTokens:  totCR,
		ReasoningTokens:  totReason,
		EstimatedCostUSD: cost,
		CostKnown:        costKnown,
		Turns:            turns,
		ToolCalls:        toolCalls,
		StartedAtMs:      startedMs,
		UpdatedAtMs:      updatedMs,
		FilePath:         filePath,
		PreviewMessages:  preview,
	}, true
}

// --- Shared helpers ---

type recentFile struct {
	path  string
	modMs int64
	size  int64
}

func collectRecentFiles(root, ext string, limit int) []recentFile {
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
		if d.IsDir() || !strings.HasSuffix(strings.ToLower(d.Name()), ext) {
			return nil
		}
		fi, err := d.Info()
		if err != nil || fi.Size() <= 0 {
			return nil
		}
		out = append(out, recentFile{path: p, modMs: fi.ModTime().UnixMilli(), size: fi.Size()})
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
	if err != nil || fi.Size() <= 0 {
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
	if key == "" {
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
