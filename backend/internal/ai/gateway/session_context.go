//go:build with_ai

package gateway

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"net/http"
	"regexp"
	"strings"

	"github.com/ackwrap/ackrun/internal/model"
)

// A routing affinity fallback (user, shared system prompt, cache key) is not
// evidence that two requests belong to the same conversation.
var conversationUUID = regexp.MustCompile(`(?i)^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$`)

var openCodeID = regexp.MustCompile(`^ses_[0-9a-zA-Z]{8,64}$`)

func validResumeID(client, id string) bool {
	switch client {
	case "codex", "claude-code":
		return conversationUUID.MatchString(id)
	case "opencode":
		return openCodeID.MatchString(id)
	}
	return false
}

func conversationKey(client, keyID, projectID, alias, id string) string {
	encoded, _ := json.Marshal([]string{client, keyID, projectID, alias, id})
	sum := sha256.Sum256(encoded)
	return hex.EncodeToString(sum[:16])
}

func CanResumeConversation(project model.AIProject, r model.AIRequest) bool {
	return project.ID != "" && r.ProjectID == project.ID && project.LaunchModel != "" &&
		normalizeClientID(r.Client) == project.Client &&
		validResumeID(r.Client, r.ResumeID) &&
		r.SessionKey == conversationKey(r.Client, r.KeyID, r.ProjectID, project.LaunchModel, r.ResumeID)
}

// Only known CLI sources can supply a local conversation UUID for resume.
// Generic conversation IDs are useful for grouping only.
func conversationID(header http.Header, body map[string]any, client string) (string, bool) {
	metadata, _ := body["metadata"].(map[string]any)
	// See context_metrics.go for the source of the CLI metadata parsers.
	// Do not fall back to a workspace seed shared across conversations.
	switch client {
	case "opencode":
		if v := validPluginID(header.Get("X-Opencode-Session-Id")); v != "" {
			return v, true
		}
	case "codex":
		turn := parseCodexTurnJSON([]byte(header.Get("X-Codex-Turn-Metadata")))
		if v := firstValidPluginID(header.Get("Session_id"), header.Get("Session-Id"), turn.Session, turn.Thread, header.Get("Thread-Id")); v != "" {
			return v, true
		}
	case "claude-code":
		if v := validPluginID(header.Get("X-Claude-Code-Session-Id")); v != "" {
			return v, true
		}
		if user, ok := metadata["user_id"].(string); ok && len(user) <= 2048 {
			if id := userIDSession(user); id != "" {
				return id, true
			}
		}
	}
	if id := firstValidPluginID(header.Get("X-Session-ID"), header.Get("X-Conversation-ID"), header.Get("Session_id"), header.Get("Session-Id")); id != "" {
		return id, false
	}
	for _, value := range []any{body["session_id"], metadata["session_id"], body["conversation"]} {
		if obj, ok := value.(map[string]any); ok {
			value = obj["id"]
		}
		if id, ok := value.(string); ok && strings.TrimSpace(id) != "" {
			return strings.TrimSpace(id), false
		}
	}
	return "", false
}

func observeContext(log *model.AIRequest, header http.Header, payload []byte, plan *Plan, alias string) {
	// Large multimodal bodies can be many times larger when decoded. Keep their
	// header identity and provider usage, leaving the breakdown unknown.
	var body map[string]any
	if len(payload) <= 2<<20 {
		_ = json.Unmarshal(payload, &body)
	}
	ctx := &model.AIRequestContext{}
	log.Context = ctx
	if alias != "" {
		log.ProjectID = plan.ProjectID
	}
	if id, native := conversationID(header, body, log.Client); validPluginID(id) != "" {
		log.SessionKey = conversationKey(log.Client, log.KeyID, log.ProjectID, alias, id)
		if native && log.ProjectID != "" && plan.ProjectClient == normalizeClientID(log.Client) && validResumeID(log.Client, id) {
			log.ResumeID = id
		}
	}
	if body != nil {
		ctx.Parts = estimateParts(body, ctx)
	}
}

func stringField(m map[string]any, key string) string { v, _ := m[key].(string); return v }

func estimateParts(body map[string]any, ctx *model.AIRequestContext) *model.AIContextParts {
	var parts model.AIContextParts
	var system strings.Builder
	var lastUser []string
	parts.Partial = body["previous_response_id"] != nil || body["conversation"] != nil || body["cachedContent"] != nil
	size := func(v any) int {
		if v == nil {
			return 0
		}
		if s, ok := v.(string); ok {
			return tokensOf(s)
		}
		raw, _ := json.Marshal(v)
		return rawTokens(raw)
	}
	for _, key := range []string{"tools", "functions"} {
		if tools, ok := body[key].([]any); ok && len(tools) > 0 {
			parts.Tools += size(tools)
			ctx.WithTools = true
		}
	}
	var add func(any, *int, int)
	add = func(value any, bucket *int, depth int) {
		if depth > 8 {
			parts.Partial = true
			return
		}
		switch item := value.(type) {
		case string:
			*bucket += tokensOf(item)
			switch bucket {
			case &parts.System:
				if system.Len() <= compactLead {
					system.WriteString(item)
					system.WriteByte('\n')
				}
			case &parts.Prompt:
				lastUser = append(lastUser, item)
			}
		case []any:
			for _, part := range item {
				add(part, bucket, depth+1)
			}
		case map[string]any:
			kind, _ := item["type"].(string)
			switch kind {
			case "compaction_trigger":
				ctx.CompactRequest = true
				return
			case "additional_tools":
				parts.Tools += size(item["tools"])
				ctx.WithTools = true
				return
			case "compaction", "compaction_summary":
				ctx.HasCompaction = true
				parts.Partial = true
				return
			case "tool_result", "function_call_output", "custom_tool_call_output", "computer_call_output":
				bucket = &parts.ToolOutput
			case "function_call", "tool_use", "custom_tool_call":
				parts.History += size(item)
				return
			case "input_image", "image", "image_url":
				parts.Images += imageTokens
				return
			case "reasoning":
				if enc, ok := item["encrypted_content"].(string); ok && len(enc) > 0 {
					parts.History += sealedTokens(len(enc))
					return
				}
				parts.Partial = true
				return
			case "input_file", "input_audio", "thinking":
				parts.Partial = true
				return
			}
			if inline, ok := item["inlineData"].(map[string]any); ok && strings.HasPrefix(stringField(inline, "mimeType"), "image/") {
				parts.Images += imageTokens
				return
			}
			if result := item["functionResponse"]; result != nil {
				parts.ToolOutput += size(result)
				return
			}
			if item["functionCall"] != nil {
				parts.History += size(item["functionCall"])
				return
			}
			if item["tool_calls"] != nil {
				parts.History += size(item["tool_calls"])
			}
			if calls := item["function_call"]; calls != nil {
				parts.History += size(calls)
			}
			for _, key := range []string{"content", "parts", "text", "output"} {
				if v, ok := item[key]; ok {
					if bucket == &parts.ToolOutput {
						if _, ok := v.(map[string]any); ok {
							parts.ToolOutput += size(v)
							return
						}
					}
					add(v, bucket, depth+1)
					return
				}
			}
			if item["tool_calls"] == nil && item["function_call"] == nil {
				parts.Partial = true
			}
		}
	}
	for _, k := range []string{"instructions", "system", "systemInstruction", "system_instruction"} {
		add(body[k], &parts.System, 0)
	}
	for _, k := range []string{"messages", "input", "contents"} {
		switch items := body[k].(type) {
		case string:
			add(items, &parts.Prompt, 0)
		case []any:
			for i, item := range items {
				message, _ := item.(map[string]any)
				role, _ := message["role"].(string)
				bucket := &parts.History
				switch role {
				case "system", "developer":
					bucket = &parts.System
				case "tool", "function":
					bucket = &parts.ToolOutput
				case "user", "":
					if i == len(items)-1 {
						bucket = &parts.Prompt
					}
				}
				add(item, bucket, 0)
			}
		}
	}
	ctx.CompactRequest = ctx.CompactRequest || compacting(system.String(), lastUser)
	if parts.System+parts.Tools+parts.History+parts.ToolOutput+parts.Prompt+parts.Images == 0 {
		return nil
	}
	return &parts
}

// Compaction present in input is historical. Only an explicit provider
// output block counts as a new event, at most once per request across SSE.
func reportsCompaction(data []byte) bool {
	type block struct {
		Type string `json:"type"`
	}
	var frame struct {
		Type         string  `json:"type"`
		Item         block   `json:"item"`
		ContentBlock block   `json:"content_block"`
		Content      []block `json:"content"`
		Output       []block `json:"output"`
		Response     struct {
			Output []block `json:"output"`
		} `json:"response"`
	}
	if json.Unmarshal(data, &frame) != nil {
		return false
	}
	if (frame.Type == "response.output_item.done" && frame.Item.Type == "compaction") ||
		(frame.Type == "content_block_start" && frame.ContentBlock.Type == "compaction") {
		return true
	}
	for _, items := range [][]block{frame.Content, frame.Output, frame.Response.Output} {
		for _, item := range items {
			if item.Type == "compaction" {
				return true
			}
		}
	}
	return false
}
