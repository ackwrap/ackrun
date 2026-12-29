//go:build with_ai

package service

import (
	"context"
	"os"
	"path/filepath"
	"regexp"
	"strings"

	"github.com/ackwrap/ackrun/internal/model"
)

// Resolve desktop-only sources in the existing per-user index process, never
// against the account running the network service.
type desktopAgentPaths struct{ claude, projects, chats, ide, grok string }

func desktopPaths(home string) desktopAgentPaths {
	dir := func(key, fallback string) string {
		if path := os.Getenv(key); filepath.IsAbs(path) {
			return filepath.Clean(path)
		}
		return fallback
	}
	cursor := filepath.Join(home, ".cursor")
	config := cursor
	if xdg := dir("XDG_CONFIG_HOME", ""); xdg != "" {
		config = filepath.Join(xdg, "cursor")
	}
	p := desktopAgentPaths{
		grok:     filepath.Join(dir("GROK_HOME", filepath.Join(home, ".grok")), "sessions"),
		claude:   filepath.Join(dir("CLAUDE_CONFIG_DIR", filepath.Join(home, ".claude")), "projects"),
		projects: filepath.Join(dir("CURSOR_DATA_DIR", cursor), "projects"),
		chats:    filepath.Join(dir("CURSOR_CONFIG_DIR", config), "chats"),
	}
	if base, err := os.UserConfigDir(); err == nil && filepath.IsAbs(base) {
		p.ide = filepath.Join(base, "Cursor", "User", "globalStorage", "state.vscdb")
	}
	return p
}

// Validate the layout again when a cached entry is opened. A path in an
// index isn't permission to read any SQLite database or follow a link.
func desktopFile(root, path string) []string {
	if root == "" || !filepath.IsAbs(path) {
		return nil
	}
	rel, err := filepath.Rel(root, path)
	if err != nil || !filepath.IsLocal(rel) {
		return nil
	}
	parts := strings.Split(filepath.ToSlash(rel), "/")
	if info, err := os.Lstat(root); err != nil || !info.IsDir() {
		return nil
	}
	for i, part := range parts {
		root = filepath.Join(root, part)
		info, err := os.Lstat(root)
		if err != nil || (i < len(parts)-1 && !info.IsDir()) || (i == len(parts)-1 && !info.Mode().IsRegular()) {
			return nil
		}
	}
	return parts
}

func (p desktopAgentPaths) preview(ctx context.Context, home, id, path string) ([]model.AILocalAgentMessage, bool) {
	path = filepath.Clean(path)
	if id == "" || !filepath.IsAbs(path) {
		return nil, false
	}
	switch {
	case filepath.Base(path) == "updates.jsonl" && isPathWithinRoots(path, []string{p.grok}):
		if parts := desktopFile(p.grok, path); len(parts) == 3 {
			summary, _ := grokSummary(p.grok, path)
			s, ok := grokTranscript(path, summary, maxLocalPreviewCount)
			if ok && s.SessionID == id {
				return s.PreviewMessages, true
			}
		}
	case path == p.ide && len(desktopFile(filepath.Dir(path), path)) == 1:
		items := cursorIDE(ctx, path, id)
		if len(items) == 1 {
			return items[0].PreviewMessages, true
		}
	case filepath.Base(path) == "store.db":
		if parts := desktopFile(p.chats, path); len(parts) == 3 && parts[1] == id {
			item, ok := cursorChat(ctx, path, maxLocalPreviewCount, false)
			return item.PreviewMessages, ok
		}
	case cursorTranscriptID(p.projects, path) == id:
		item, ok := cursorTranscript(path, id, maxLocalPreviewCount)
		return item.PreviewMessages, ok
	case filepath.Ext(path) == ".jsonl" && isPathWithinRoots(path, []string{p.claude}):
		if len(desktopFile(p.claude, path)) > 0 {
			return loadClaudeJSONLPreview(path, maxLocalPreviewCount), true
		}
	default:
		return loadLocalAgentPreviewFromHomes(ctx, []string{home}, id, path)
	}
	return nil, false
}

// Cursor writes both <id>.jsonl and <id>/<id>.jsonl. Ignore tool logs,
// subdirectories of other features and unrelated JSONL under projects/.
func cursorTranscriptID(root, path string) string {
	if filepath.Ext(path) != ".jsonl" {
		return ""
	}
	parts := desktopFile(root, path)
	if len(parts) < 3 || parts[1] != "agent-transcripts" {
		return ""
	}
	stem := strings.TrimSuffix(filepath.Base(path), ".jsonl")
	switch {
	case len(parts) == 3, len(parts) == 4 && parts[2] == stem:
		return stem
	case len(parts) == 5 && parts[3] == "subagents":
		return parts[2] + "/" + stem
	}
	return ""
}

func scanCursor(ctx context.Context, cache *localFileCache) []model.AILocalAgentSession {
	paths := cache.desktop
	var items []model.AILocalAgentSession
	seen := make(map[string]int)
	add := func(s model.AILocalAgentSession) {
		// A CLI or IDE conversation may also have a transcript. Keep the
		// readable log, enriching it with the native title and workspace.
		if i, ok := seen[s.SessionID]; ok {
			log := &items[i]
			if log.FilePath == s.FilePath || filepath.Ext(log.FilePath) != ".jsonl" {
				return
			}
			// The derived title and client also depend on a live database.
			// Never restore them as if they were part of an unchanged log.
			delete(cache.modified, log.FilePath)
			if s.Client == "cursor" {
				log.Client = s.Client
			}
			if s.Title != "" {
				log.Title = s.Title
			}
			if s.ProjectPath != "" {
				log.ProjectPath, log.ProjectName = s.ProjectPath, s.ProjectName
			}
			if log.Model == "" {
				log.Model, log.Models = s.Model, s.Models
			}
			return
		}
		seen[s.SessionID] = len(items)
		items = append(items, s)
	}
	projects, _ := os.ReadDir(paths.projects)
	for _, project := range projects {
		if !project.IsDir() {
			continue
		}
		dir := filepath.Join(paths.projects, project.Name(), "agent-transcripts")
		for _, f := range collectRecentFiles(dir, 1<<31-1, ".jsonl") {
			if ctx.Err() != nil {
				return items
			}
			id := cursorTranscriptID(paths.projects, f.path)
			if _, ok := seen[id]; id == "" || ok {
				continue
			}
			s, ok := cache.read(f, func() (model.AILocalAgentSession, bool) {
				return cursorTranscript(f.path, id, 0)
			})
			if ok {
				add(s)
			}
		}
	}
	for _, f := range collectRecentFiles(paths.chats, 1<<31-1, "store.db") {
		if ctx.Err() != nil {
			return items
		}
		parts := desktopFile(paths.chats, f.path)
		if len(parts) != 3 || parts[2] != "store.db" {
			continue
		}
		_, hasLog := seen[parts[1]]
		if s, ok := cursorChat(ctx, f.path, 0, hasLog); ok {
			add(s)
		}
	}
	if paths.ide != "" && len(desktopFile(filepath.Dir(paths.ide), paths.ide)) == 1 {
		for _, s := range cursorIDE(ctx, paths.ide, "") {
			add(s)
		}
	}
	return items
}

var cursorQuery = regexp.MustCompile(`(?is)<user_query>(.*?)</user_query>`)
var cursorContext = regexp.MustCompile(`(?is)<(user_info|rules|project_layout|agent_skills|agent_transcripts|attached_files|git_status|system_reminder|open_and_recently_viewed_files)\b[^>]*>.*?</[a-z_]+>`)

func cursorMessage(s *model.AILocalAgentSession, role, text string, limit int) {
	if role == "user" {
		if matches := cursorQuery.FindStringSubmatch(text); matches != nil {
			text = matches[1]
		} else {
			text = cursorContext.ReplaceAllString(text, " ")
		}
		text = cleanLocalSnippet(text, maxLocalPreviewRunes)
		if text == "" {
			return
		}
		if s.Title == "" {
			s.Title = cleanLocalSnippet(text, 100)
		}
		s.Turns++
	} else if role != "assistant" {
		return
	}
	if limit > 0 {
		s.PreviewMessages = appendPreviewMsg(s.PreviewMessages, role, cleanLocalSnippet(text, maxLocalPreviewRunes), limit)
	}
}

func cursorTranscript(path, id string, limit int) (model.AILocalAgentSession, bool) {
	s := model.AILocalAgentSession{Client: "cursor-ide", SessionID: id, FilePath: path}
	var usage localUsageTracker
	models := map[string]bool{}
	valid, partial := walkAgentLines(path, func(row map[string]any) {
		msg, ok := row["message"].(map[string]any)
		if !ok {
			msg = row
		}
		role, _ := row["role"].(string)
		if role == "" {
			role, _ = msg["role"].(string)
		}
		if role != "user" && role != "assistant" {
			return
		}
		at := parseAnyTimestampMs(row["timestamp"])
		if at > 0 && (s.StartedAtMs == 0 || at < s.StartedAtMs) {
			s.StartedAtMs = at
		}
		s.UpdatedAtMs = max(at, s.UpdatedAtMs)
		if cwd, _ := row["cwd"].(string); cwd != "" {
			s.ProjectPath, s.ProjectName = cwd, pathBaseName(cwd)
		}
		if name, _ := msg["model"].(string); name != "" {
			s.Model, models[name] = name, true
		}
		before := s.Turns
		cursorMessage(&s, role, extractAnyText(msg["content"]), limit)
		if s.Turns > before {
			usage.user(at, s.Model)
		}
		if role == "assistant" {
			parts, _ := msg["content"].([]any)
			for _, raw := range parts {
				part, _ := raw.(map[string]any)
				if part["type"] == "tool_use" || part["type"] == "tool-call" {
					usage.tool(at, s.Model, part)
				}
			}
			// Most Cursor logs carry no usage. Never derive it from context
			// size, characters or the IDE's tokenCount placeholder.
			if u, ok := msg["usage"].(map[string]any); ok {
				in, out := anyInt64(u["input_tokens"]), anyInt64(u["output_tokens"])
				read, write := anyInt64(u["cache_read_input_tokens"]), anyInt64(u["cache_creation_input_tokens"])
				usage.cacheReported = usage.cacheReported || u["cache_read_input_tokens"] != nil
				usage.record(at, s.Model, localTokenCount{input: in, output: out, cached: read, written: write}, in+read+write)
			}
		}
	})
	if !valid || s.Turns == 0 && len(usage.days) == 0 {
		return s, false
	}
	if s.ProjectName == "" {
		dir := filepath.Dir(path)
		for filepath.Base(dir) != "agent-transcripts" && filepath.Dir(dir) != dir {
			dir = filepath.Dir(dir)
		}
		s.ProjectName = filepath.Base(filepath.Dir(dir))
	}
	if fi, err := os.Stat(path); err == nil {
		s.FileBytes = fi.Size()
		if s.UpdatedAtMs == 0 {
			s.UpdatedAtMs = fi.ModTime().UnixMilli()
		}
	}
	s.Models, s.Partial, s.Turns = sortedKeys(models), partial, 0
	usage.apply(&s)
	return s, true
}
