//go:build with_ai

package service

import (
	"context"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"

	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/store"
	"google.golang.org/protobuf/encoding/protowire"
)

// Cursor CLI layout and archive traversal adapted from yetone/magpie
// internal/sessions/cursor.go (MIT, see ../ai/gateway/AI-Gateway-LICENSE.txt).
// Read only the messages referenced by the live root, in conversation order.
func cursorChat(ctx context.Context, path string, limit int, metadataOnly bool) (model.AILocalAgentSession, bool) {
	dir := filepath.Dir(path)
	s := model.AILocalAgentSession{Client: "cursor", SessionID: filepath.Base(dir), FilePath: path, SharedStore: true}
	db, err := store.OpenReadOnlySQLite(path)
	if err != nil {
		return s, false
	}
	defer db.Close()
	var raw []byte
	if db.QueryRowContext(ctx, "SELECT value FROM meta WHERE key='0' AND length(value)<=1048576").Scan(&raw) != nil {
		return s, false
	}
	if v := strings.TrimSpace(string(raw)); !strings.HasPrefix(v, "{") {
		raw, _ = hex.DecodeString(v)
	}
	var meta struct {
		AgentID, Name, LastUsedModel, LatestRootBlobID string
		CreatedAt                                      int64
	}
	if json.Unmarshal(raw, &meta) != nil || meta.AgentID != "" && meta.AgentID != s.SessionID {
		return s, false
	}
	var info struct {
		Title, Cwd               string
		CreatedAtMs, UpdatedAtMs int64
	}
	if len(desktopFile(dir, filepath.Join(dir, "meta.json"))) == 1 {
		_ = json.Unmarshal([]byte(readBoundedFile(filepath.Join(dir, "meta.json"), 1<<20, false)), &info)
	}
	s.ProjectPath, s.ProjectName = info.Cwd, pathBaseName(info.Cwd)
	s.StartedAtMs = normalizeEpochMs(info.CreatedAtMs, meta.CreatedAt)
	s.UpdatedAtMs = info.UpdatedAtMs
	if s.UpdatedAtMs == 0 {
		if fi, err := os.Stat(path); err == nil {
			s.UpdatedAtMs = fi.ModTime().UnixMilli()
		}
	}
	s.Model = meta.LastUsedModel
	if s.Model != "" {
		s.Models = []string{s.Model}
	}
	for _, title := range []string{info.Title, meta.Name} {
		if title != "New Agent" && title != "New Chat" {
			if s.Title = cleanLocalSnippet(title, 100); s.Title != "" {
				break
			}
		}
	}
	if metadataOnly || meta.LatestRootBlobID == "" {
		return s, metadataOnly || s.Title != ""
	}
	blob := func(id string) []byte {
		var data []byte
		if db.QueryRowContext(ctx, "SELECT data FROM blobs WHERE id=? AND length(data)<=16777216", id).Scan(&data) != nil {
			s.Partial = true
		}
		return data
	}
	// Root field 13 refers to conversation archives. Field 1 of each
	// archive and of the root is an ordered list of message blob ids.
	root := blob(meta.LatestRootBlobID)
	read := func(data []byte) {
		for _, id := range cursorRefs(data, 1) {
			if ctx.Err() != nil {
				return
			}
			var msg struct {
				Role    string
				Content any
			}
			if json.Unmarshal(blob(id), &msg) != nil {
				s.Partial = true
				continue
			}
			cursorMessage(&s, msg.Role, extractAnyText(msg.Content), limit)
			if blocks, ok := msg.Content.([]any); ok && msg.Role == "assistant" {
				for _, b := range blocks {
					if m, ok := b.(map[string]any); ok && m["type"] == "tool-call" {
						s.ToolCalls++
					}
				}
			}
		}
	}
	for _, archive := range cursorRefs(root, 13) {
		read(blob(archive))
		s.Compactions++
	}
	read(root)
	return s, s.Title != "" || s.Turns > 0
}

func cursorRefs(data []byte, field protowire.Number) []string {
	var ids []string
	for len(data) > 0 {
		num, kind, n := protowire.ConsumeTag(data)
		if n < 0 {
			break
		}
		data = data[n:]
		n = protowire.ConsumeFieldValue(num, kind, data)
		if n < 0 {
			break
		}
		if num == field && kind == protowire.BytesType {
			if ref, _ := protowire.ConsumeBytes(data); len(ref) == 32 {
				ids = append(ids, hex.EncodeToString(ref))
			}
		}
		data = data[n:]
	}
	return ids
}

type cursorBubble struct {
	Type           int
	BubbleID, Text string
}

// IDE Composer stores either inline messages or ordered bubble references.
// A scan reads headers only where available. Resolve text on demand for
// previews and unnamed conversations, never enumerate unrelated IDE keys.
func cursorIDE(ctx context.Context, path, previewID string) []model.AILocalAgentSession {
	db, err := store.OpenReadOnlySQLite(path)
	if err != nil {
		return nil
	}
	defer db.Close()
	query := "SELECT key,value FROM cursorDiskKV WHERE length(value)<=16777216 AND "
	var args []any
	if previewID == "" {
		query += "key GLOB 'composerData:*'"
	} else {
		query += "key=?"
		args = append(args, "composerData:"+previewID)
	}
	rows, err := db.QueryContext(ctx, query, args...)
	if err != nil {
		return nil
	}
	defer rows.Close()
	var out []model.AILocalAgentSession
	for rows.Next() {
		var key string
		var raw []byte
		var c struct {
			Name                        string
			CreatedAt, LastUpdatedAt    int64
			ModelConfig                 struct{ ModelName string }
			FullConversationHeadersOnly []cursorBubble
			ConversationHeaders         []cursorBubble
			FullConversation            []cursorBubble
			Conversation                []cursorBubble
		}
		if rows.Scan(&key, &raw) != nil || json.Unmarshal(raw, &c) != nil {
			continue
		}
		id := strings.TrimPrefix(key, "composerData:")
		s := model.AILocalAgentSession{
			Client: "cursor-ide", SessionID: id, FilePath: path, SharedStore: true,
			Title: cleanLocalSnippet(c.Name, 100), Model: c.ModelConfig.ModelName,
			StartedAtMs: c.CreatedAt, UpdatedAtMs: max(c.LastUpdatedAt, c.CreatedAt),
		}
		if s.Model != "" {
			s.Models = []string{s.Model}
		}
		for _, messages := range [][]cursorBubble{c.FullConversationHeadersOnly, c.ConversationHeaders, c.FullConversation, c.Conversation} {
			if len(messages) > 0 {
				readCursorBubbles(ctx, db, &s, messages, previewID != "")
				break
			}
		}
		if id != "" && s.Turns > 0 {
			out = append(out, s)
		}
	}
	return out
}

func readCursorBubbles(ctx context.Context, db *sql.DB, s *model.AILocalAgentSession, messages []cursorBubble, preview bool) {
	limit := 0
	if preview {
		limit = maxLocalPreviewCount
	}
	for _, m := range messages {
		if !preview && s.Title != "" && m.Type != 0 {
			if m.Type == 1 {
				s.Turns++
			}
			continue
		}
		if m.Text == "" && m.BubbleID != "" && (preview || m.Type != 2) {
			var raw []byte
			key := "bubbleId:" + s.SessionID + ":" + m.BubbleID
			if db.QueryRowContext(ctx, "SELECT value FROM cursorDiskKV WHERE key=? AND length(value)<=16777216", key).Scan(&raw) != nil ||
				json.Unmarshal(raw, &m) != nil {
				s.Partial = true
				continue
			}
		}
		switch m.Type {
		case 1:
			cursorMessage(s, "user", m.Text, limit)
		case 2:
			cursorMessage(s, "assistant", m.Text, limit)
		}
	}
}
