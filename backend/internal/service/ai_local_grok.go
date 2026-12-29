//go:build with_ai

package service

// Session layout and accounting adapted from yetone/magpie 2fbf85d,
// internal/sessions/{grok,calls_grok}.go (MIT, © 2026 yetone,
// see ../ai/gateway/AI-Gateway-LICENSE.txt).
import (
	"context"
	"encoding/json"
	"hash/fnv"
	"net/url"
	"path/filepath"
	"strings"

	"github.com/ackwrap/ackrun/internal/model"
)

// The title and the fork boundary may change without a single new log line.
// Fold the small sidecar into the existing per-file index version.
func grokSummary(root, path string) (map[string]any, int64) {
	sidecar := filepath.Join(filepath.Dir(path), "summary.json")
	if len(desktopFile(root, sidecar)) != 3 {
		return nil, 0
	}
	raw := readBoundedFile(sidecar, 1<<20, false)
	var m map[string]any
	if json.Unmarshal([]byte(raw), &m) != nil {
		return nil, 0
	}
	h := fnv.New64a()
	_, _ = h.Write([]byte(raw))
	return m, int64(h.Sum64())
}

func scanGrok(ctx context.Context, cache *localFileCache) []model.AILocalAgentSession {
	root := cache.desktop.grok
	var items []model.AILocalAgentSession
	for _, f := range collectRecentFiles(root, 1<<31-1, "updates.jsonl") {
		if ctx.Err() != nil {
			break
		}
		if parts := desktopFile(root, f.path); len(parts) != 3 || parts[2] != "updates.jsonl" {
			continue
		}
		m, version := grokSummary(root, f.path)
		s, ok := cache.readVersion(f, f.modNS^version, func() (model.AILocalAgentSession, bool) {
			s, ok := grokTranscript(f.path, m, 0)
			if s.UpdatedAtMs == 0 {
				s.UpdatedAtMs = f.modMs
			}
			return s, ok
		})
		if ok {
			items = append(items, s)
		}
	}
	return items
}

func grokTranscript(path string, summary map[string]any, limit int) (model.AILocalAgentSession, bool) {
	dir := filepath.Dir(path)
	s := model.AILocalAgentSession{Client: "grok", FilePath: path}
	info, _ := summary["info"].(map[string]any)
	s.SessionID, _ = info["id"].(string)
	if s.SessionID == "" {
		s.SessionID = filepath.Base(dir)
	}
	s.ProjectPath, _ = info["cwd"].(string)
	if s.ProjectPath == "" {
		s.ProjectPath, _ = url.PathUnescape(filepath.Base(filepath.Dir(dir)))
	}
	s.ProjectName = pathBaseName(s.ProjectPath)
	s.Model, _ = summary["current_model_id"].(string)
	s.Title = cleanLocalSnippet(summary["generated_title"], 100)
	if s.Title == "" {
		s.Title = cleanLocalSnippet(summary["session_summary"], 100)
	}
	s.StartedAtMs = parseAnyTimestampMs(summary["created_at"])
	var since int64
	if parent, _ := summary["parent_session_id"].(string); parent != "" {
		since = s.StartedAtMs / 1000 * 1000
	}
	var tracker localUsageTracker
	models := map[string]bool{}
	var role string
	var chunk strings.Builder
	var at int64
	flush := func() {
		text := cleanLocalSnippet(chunk.String(), maxLocalPreviewRunes)
		if role == "user" && text != "" {
			tracker.user(at, s.Model)
			if s.Title == "" {
				s.Title = cleanLocalSnippet(text, 100)
			}
		}
		if limit > 0 && text != "" {
			s.PreviewMessages = appendPreviewMsg(s.PreviewMessages, role, text, limit)
		}
		role = ""
		chunk.Reset()
	}
	valid, partial := walkAgentLines(path, func(row map[string]any) {
		t := parseAnyTimestampMs(row["timestamp"])
		params, _ := row["params"].(map[string]any)
		u, _ := params["update"].(map[string]any)
		kind, _ := u["sessionUpdate"].(string)
		if t < since || kind == "" || kind == "hook_execution" {
			return
		}
		if t > 0 && (s.StartedAtMs == 0 || t < s.StartedAtMs) {
			s.StartedAtMs = t
		}
		s.UpdatedAtMs = max(s.UpdatedAtMs, t)
		meta, _ := u["_meta"].(map[string]any)
		next := ""
		if kind == "user_message_chunk" && meta["hostTurn"] != true {
			next = "user"
		} else if kind == "agent_message_chunk" {
			next = "assistant"
		}
		if role != "" && role != next {
			flush()
		}
		at = t
		if next != "" {
			if name, _ := meta["modelId"].(string); name != "" && next == "user" {
				if s.Model != "" && name != s.Model {
					tracker.window, tracker.lastInput, tracker.recent = 0, 0, nil
				}
				s.Model = name
			}
			content, _ := u["content"].(map[string]any)
			if content["type"] == "text" && chunk.Len() < maxLocalPreviewRunes*4 {
				role = next
				text, _ := content["text"].(string)
				chunk.WriteString(text[:min(len(text), maxLocalPreviewRunes*4)])
			}
			return
		}
		switch kind {
		case "tool_call":
			tool, _ := meta["x.ai/tool"].(map[string]any)
			tracker.tool(t, s.Model, tool)
		case "usage_update":
			// Only an explicit ACP sample measures the current context.
			if size, used := anyInt64(u["size"]), anyInt64(u["used"]); size > 0 && used >= 0 && u["used"] != nil {
				if size != tracker.window || used == 0 {
					tracker.recent = nil
				}
				tracker.window = size
				tracker.contextSample(t, used)
			}
		case "turn_completed":
			usage, _ := u["usage"].(map[string]any)
			byModel, _ := usage["modelUsage"].(map[string]any)
			if len(byModel) == 0 && usage != nil {
				byModel = map[string]any{s.Model: usage}
			}
			for name, value := range byModel {
				count, ok := value.(map[string]any)
				if !ok {
					continue
				}
				if name == "" {
					name = "grok"
				}
				models[name] = true
				if len(byModel) == 1 {
					s.Model = name
				}
				read, write := anyInt64(count["cachedReadTokens"]), anyInt64(count["cacheCreationTokens"])
				tracker.cacheReported = tracker.cacheReported || count["cachedReadTokens"] != nil || count["cacheCreationTokens"] != nil
				tokens := localTokenCount{input: max(0, anyInt64(count["inputTokens"])-read-write),
					output: anyInt64(count["outputTokens"]), cached: read, written: write}
				// The sum can cover many requests. Preserve the last real sample.
				last := tracker.lastInput
				tracker.record(t, name, tokens, 0)
				tracker.lastInput = last
			}
		}
	})
	flush()
	tracker.apply(&s)
	if s.Model != "" {
		models[s.Model] = true
	}
	s.Models = sortedKeys(models)
	s.Partial = partial
	return s, valid && (s.Turns > 0 || s.ToolCalls > 0 || len(s.Usage) > 0 || len(s.PreviewMessages) > 0)
}
