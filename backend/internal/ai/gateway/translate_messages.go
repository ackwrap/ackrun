//go:build with_ai

package gateway

import (
	"crypto/rand"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"sort"
	"strings"
)

type anthropicRequest struct {
	Model         string            `json:"model"`
	System        json.RawMessage   `json:"system,omitempty"`
	Messages      []anthropicMsg    `json:"messages"`
	Tools         []anthropicTool   `json:"tools,omitempty"`
	ToolChoice    json.RawMessage   `json:"tool_choice,omitempty"`
	MaxTokens     int               `json:"max_tokens,omitempty"`
	Temperature   *float64          `json:"temperature,omitempty"`
	TopP          *float64          `json:"top_p,omitempty"`
	StopSequences []string          `json:"stop_sequences,omitempty"`
	Stream        bool              `json:"stream,omitempty"`
}

type anthropicMsg struct {
	Role    string          `json:"role"`
	Content json.RawMessage `json:"content"`
}

type anthropicBlock struct {
	Type      string          `json:"type"`
	Text      string          `json:"text,omitempty"`
	Thinking  string          `json:"thinking,omitempty"`
	ID        string          `json:"id,omitempty"`
	Name      string          `json:"name,omitempty"`
	Input     json.RawMessage `json:"input,omitempty"`
	ToolUseID string          `json:"tool_use_id,omitempty"`
	Content   json.RawMessage `json:"content,omitempty"`
	IsError   bool            `json:"is_error,omitempty"`
	Source    *struct {
		Type      string `json:"type"`
		MediaType string `json:"media_type"`
		Data      string `json:"data"`
		URL       string `json:"url"`
	} `json:"source,omitempty"`
}

type anthropicTool struct {
	Name        string          `json:"name"`
	Description string          `json:"description,omitempty"`
	InputSchema json.RawMessage `json:"input_schema,omitempty"`
}

func translateMessagesToChatRequest(raw []byte, overrideModel string) ([]byte, bool, string, error) {
	var req anthropicRequest
	if err := json.Unmarshal(raw, &req); err != nil {
		return nil, false, "", err
	}
	modelName := strings.TrimSpace(req.Model)
	if overrideModel != "" {
		modelName = overrideModel
	}
	if modelName == "" {
		return nil, false, "", errors.New("missing model")
	}

	var outMsgs []map[string]any
	if sys := extractAnthropicSystem(req.System); sys != "" {
		outMsgs = append(outMsgs, map[string]any{
			"role":    "system",
			"content": sys,
		})
	}

	for _, msg := range req.Messages {
		converted, err := convertAnthropicMessage(msg)
		if err != nil {
			return nil, false, "", err
		}
		outMsgs = append(outMsgs, converted...)
	}

	payload := map[string]any{
		"model":    modelName,
		"messages": outMsgs,
	}
	if req.MaxTokens > 0 {
		payload["max_tokens"] = req.MaxTokens
	}
	if req.Temperature != nil {
		payload["temperature"] = *req.Temperature
	}
	if req.TopP != nil {
		payload["top_p"] = *req.TopP
	}
	if len(req.StopSequences) > 0 {
		payload["stop"] = req.StopSequences
	}
	if len(req.Tools) > 0 {
		tools := make([]map[string]any, 0, len(req.Tools))
		for _, t := range req.Tools {
			if strings.TrimSpace(t.Name) == "" {
				continue
			}
			fn := map[string]any{"name": t.Name}
			if t.Description != "" {
				fn["description"] = t.Description
			}
			if len(t.InputSchema) > 0 {
				var schema any
				if json.Unmarshal(t.InputSchema, &schema) == nil {
					fn["parameters"] = schema
				}
			}
			tools = append(tools, map[string]any{
				"type":     "function",
				"function": fn,
			})
		}
		if len(tools) > 0 {
			payload["tools"] = tools
		}
	}
	if tc := convertAnthropicToolChoice(req.ToolChoice); tc != nil {
		payload["tool_choice"] = tc
	}
	if req.Stream {
		payload["stream"] = true
		payload["stream_options"] = map[string]any{"include_usage": true}
	}

	body, err := json.Marshal(payload)
	if err != nil {
		return nil, false, "", err
	}
	return body, req.Stream, modelName, nil
}

func extractAnthropicSystem(raw json.RawMessage) string {
	if len(raw) == 0 {
		return ""
	}
	var s string
	if json.Unmarshal(raw, &s) == nil {
		return s
	}
	var blocks []anthropicBlock
	if json.Unmarshal(raw, &blocks) == nil {
		var parts []string
		for _, b := range blocks {
			if b.Text != "" {
				parts = append(parts, b.Text)
			}
		}
		return strings.Join(parts, "\n")
	}
	return ""
}

func convertAnthropicMessage(msg anthropicMsg) ([]map[string]any, error) {
	role := msg.Role
	if role != "user" && role != "assistant" {
		return nil, fmt.Errorf("unsupported role %q", role)
	}
	var plain string
	if json.Unmarshal(msg.Content, &plain) == nil {
		return []map[string]any{{"role": role, "content": plain}}, nil
	}
	var blocks []anthropicBlock
	if err := json.Unmarshal(msg.Content, &blocks); err != nil {
		return nil, err
	}

	if role == "assistant" {
		var textParts []string
		var toolCalls []map[string]any
		for _, b := range blocks {
			switch b.Type {
			case "text":
				if b.Text != "" {
					textParts = append(textParts, b.Text)
				}
			case "tool_use":
				args := "{}"
				if len(b.Input) > 0 && string(b.Input) != "null" {
					args = string(b.Input)
				}
				callID := b.ID
				if callID == "" {
					callID = "call_" + rand.Text()
				}
				toolCalls = append(toolCalls, map[string]any{
					"id":   callID,
					"type": "function",
					"function": map[string]any{
						"name":      b.Name,
						"arguments": args,
					},
				})
			}
		}
		entry := map[string]any{"role": "assistant"}
		if len(textParts) > 0 {
			entry["content"] = strings.Join(textParts, "")
		} else if len(toolCalls) > 0 {
			entry["content"] = nil
		} else {
			entry["content"] = ""
		}
		if len(toolCalls) > 0 {
			entry["tool_calls"] = toolCalls
		}
		return []map[string]any{entry}, nil
	}

	// User role: emit tool_result blocks as OpenAI tool messages first, then
	// any remaining text/image parts as a user message.
	var result []map[string]any
	var parts []map[string]any
	hasImage := false
	var plainParts []string
	for _, b := range blocks {
		switch b.Type {
		case "tool_result":
			content := flattenToolResultContent(b.Content)
			if b.IsError && content != "" && !strings.HasPrefix(content, "Error:") {
				content = "Error: " + content
			}
			result = append(result, map[string]any{
				"role":         "tool",
				"tool_call_id": b.ToolUseID,
				"content":      content,
			})
		case "text":
			plainParts = append(plainParts, b.Text)
			parts = append(parts, map[string]any{"type": "text", "text": b.Text})
		case "image":
			if url := anthropicImageURL(b); url != "" {
				hasImage = true
				parts = append(parts, map[string]any{
					"type":      "image_url",
					"image_url": map[string]any{"url": url},
				})
			}
		}
	}
	if len(parts) > 0 {
		if !hasImage {
			result = append(result, map[string]any{
				"role":    "user",
				"content": strings.Join(plainParts, "\n"),
			})
		} else {
			result = append(result, map[string]any{
				"role":    "user",
				"content": parts,
			})
		}
	}
	return result, nil
}

func flattenToolResultContent(raw json.RawMessage) string {
	if len(raw) == 0 || string(raw) == "null" {
		return ""
	}
	var s string
	if json.Unmarshal(raw, &s) == nil {
		return s
	}
	var blocks []anthropicBlock
	if json.Unmarshal(raw, &blocks) == nil {
		var parts []string
		for _, b := range blocks {
			if b.Text != "" {
				parts = append(parts, b.Text)
			}
		}
		return strings.Join(parts, "\n")
	}
	return string(raw)
}

func anthropicImageURL(b anthropicBlock) string {
	if b.Source == nil {
		return ""
	}
	if b.Source.Type == "url" && b.Source.URL != "" {
		return b.Source.URL
	}
	if b.Source.Type == "base64" && b.Source.Data != "" {
		media := b.Source.MediaType
		if media == "" {
			media = "image/png"
		}
		return "data:" + media + ";base64," + b.Source.Data
	}
	return ""
}

func convertAnthropicToolChoice(raw json.RawMessage) any {
	if len(raw) == 0 || string(raw) == "null" {
		return nil
	}
	var obj struct {
		Type string `json:"type"`
		Name string `json:"name"`
	}
	if json.Unmarshal(raw, &obj) != nil {
		return nil
	}
	switch obj.Type {
	case "auto":
		return "auto"
	case "any":
		return "required"
	case "none":
		return "none"
	case "tool":
		if obj.Name != "" {
			return map[string]any{
				"type":     "function",
				"function": map[string]any{"name": obj.Name},
			}
		}
	}
	return nil
}

func mapChatFinishToAnthropic(reason string) string {
	switch reason {
	case "tool_calls", "function_call":
		return "tool_use"
	case "length":
		return "max_tokens"
	case "stop", "content_filter":
		return "end_turn"
	default:
		if reason == "" {
			return "end_turn"
		}
		return "end_turn"
	}
}

func parseToolJSONInput(arguments string) any {
	trimmed := strings.TrimSpace(arguments)
	if trimmed == "" {
		return map[string]any{}
	}
	var v any
	if json.Unmarshal([]byte(trimmed), &v) == nil {
		if m, ok := v.(map[string]any); ok {
			return m
		}
	}
	return map[string]any{"raw": arguments}
}

func translateChatToMessagesResponse(raw []byte, fallbackModel string) ([]byte, int64, int64, bool, error) {
	var resp chatCompletionResp
	if err := json.Unmarshal(raw, &resp); err != nil {
		return nil, 0, 0, false, err
	}
	id := resp.ID
	if id == "" {
		id = "msg_" + rand.Text()
	}
	modelName := resp.Model
	if modelName == "" {
		modelName = fallbackModel
	}

	var content []map[string]any
	stopReason := "end_turn"
	if len(resp.Choices) > 0 {
		choice := resp.Choices[0]
		stopReason = mapChatFinishToAnthropic(choice.FinishReason)
		if thinking := choice.Message.reasoningText(); thinking != "" {
			content = append(content, map[string]any{
				"type":     "thinking",
				"thinking": thinking,
			})
		}
		if choice.Message.Content != nil && *choice.Message.Content != "" {
			content = append(content, map[string]any{
				"type": "text",
				"text": *choice.Message.Content,
			})
		}
		for _, tc := range choice.Message.ToolCalls {
			callID := tc.ID
			if callID == "" {
				callID = "toolu_" + rand.Text()
			}
			content = append(content, map[string]any{
				"type":  "tool_use",
				"id":    callID,
				"name":  tc.Function.Name,
				"input": parseToolJSONInput(tc.Function.Arguments),
			})
		}
		if len(choice.Message.ToolCalls) > 0 && choice.FinishReason == "" {
			stopReason = "tool_use"
		}
	}
	if content == nil {
		content = []map[string]any{}
	}

	var inTok, outTok int64
	var metered bool
	if resp.Usage != nil {
		inTok = resp.Usage.PromptTokens
		outTok = resp.Usage.CompletionTokens
		metered = true
	}

	out, err := json.Marshal(map[string]any{
		"id":            id,
		"type":          "message",
		"role":          "assistant",
		"model":         modelName,
		"content":       content,
		"stop_reason":   stopReason,
		"stop_sequence": nil,
		"usage": map[string]any{
			"input_tokens":  inTok,
			"output_tokens": outTok,
		},
	})
	return out, inTok, outTok, metered, err
}

type pendingAnthropicTool struct {
	id, name string
	args     strings.Builder
	started  bool
	closed   bool
	blockIdx int
}

func streamChatToMessages(
	w http.ResponseWriter,
	body io.Reader,
	fallbackModel string,
	onFirstByte func(),
) (int64, int64, bool, error) {
	scanner := newSSEReader(body)
	var (
		started    bool
		msgID      string
		modelName  = fallbackModel
		inTok      int64
		outTok     int64
		metered    bool
		stopReason string

		nextBlock   int
		activeKind  string // "", "thinking", "text", "tool"
		activeBlock = -1
		activeTool  = -1
		tools       = make(map[int]*pendingAnthropicTool)
	)

	ensureStarted := func() error {
		if started {
			return nil
		}
		started = true
		if onFirstByte != nil {
			onFirstByte()
		}
		if msgID == "" {
			msgID = "msg_" + rand.Text()
		}
		return writeSSEEvent(w, "message_start", map[string]any{
			"type": "message_start",
			"message": map[string]any{
				"id":            msgID,
				"type":          "message",
				"role":          "assistant",
				"model":         modelName,
				"content":       []any{},
				"stop_reason":   nil,
				"stop_sequence": nil,
				"usage": map[string]any{
					"input_tokens":  inTok,
					"output_tokens": 0,
				},
			},
		})
	}

	closeActiveBlock := func() error {
		if activeKind == "" {
			return nil
		}
		if activeKind == "tool" {
			if t := tools[activeTool]; t != nil {
				t.closed = true
			}
		}
		err := writeSSEEvent(w, "content_block_stop", map[string]any{
			"type":  "content_block_stop",
			"index": activeBlock,
		})
		activeKind = ""
		activeBlock = -1
		activeTool = -1
		return err
	}

	openBlock := func(kind string, block map[string]any) (int, error) {
		if err := ensureStarted(); err != nil {
			return -1, err
		}
		if err := closeActiveBlock(); err != nil {
			return -1, err
		}
		idx := nextBlock
		nextBlock++
		activeKind = kind
		activeBlock = idx
		if err := writeSSEEvent(w, "content_block_start", map[string]any{
			"type":          "content_block_start",
			"index":         idx,
			"content_block": block,
		}); err != nil {
			return -1, err
		}
		return idx, nil
	}

	for {
		data, err := scanner.next()
		if errors.Is(err, io.EOF) {
			break
		}
		if err != nil {
			return inTok, outTok, metered, err
		}
		var chunk chatStreamChunk
		if json.Unmarshal(data, &chunk) != nil {
			continue
		}
		if chunk.ID != "" && msgID == "" {
			msgID = chunk.ID
		}
		if chunk.Model != "" {
			modelName = chunk.Model
		}
		if chunk.Usage != nil {
			inTok = max(inTok, chunk.Usage.PromptTokens)
			outTok = max(outTok, chunk.Usage.CompletionTokens)
			metered = true
		}
		if len(chunk.Choices) == 0 {
			continue
		}
		choice := chunk.Choices[0]
		if choice.FinishReason != "" {
			stopReason = mapChatFinishToAnthropic(choice.FinishReason)
		}

		if thinking := choice.Delta.reasoningText(); thinking != "" {
			if activeKind != "thinking" {
				if _, err := openBlock("thinking", map[string]any{"type": "thinking", "thinking": ""}); err != nil {
					return inTok, outTok, metered, err
				}
			}
			if err := writeSSEEvent(w, "content_block_delta", map[string]any{
				"type":  "content_block_delta",
				"index": activeBlock,
				"delta": map[string]any{
					"type":     "thinking_delta",
					"thinking": thinking,
				},
			}); err != nil {
				return inTok, outTok, metered, err
			}
		}

		if choice.Delta.Content != nil && *choice.Delta.Content != "" {
			if activeKind != "text" {
				if _, err := openBlock("text", map[string]any{"type": "text", "text": ""}); err != nil {
					return inTok, outTok, metered, err
				}
			}
			if err := writeSSEEvent(w, "content_block_delta", map[string]any{
				"type":  "content_block_delta",
				"index": activeBlock,
				"delta": map[string]any{
					"type": "text_delta",
					"text": *choice.Delta.Content,
				},
			}); err != nil {
				return inTok, outTok, metered, err
			}
		}

		for _, tc := range choice.Delta.ToolCalls {
			toolIdx := 0
			if tc.Index != nil {
				toolIdx = *tc.Index
			}
			state := tools[toolIdx]
			if state == nil {
				state = &pendingAnthropicTool{}
				tools[toolIdx] = state
			}
			if tc.ID != "" {
				state.id = tc.ID
			}
			if tc.Function.Name != "" {
				state.name = tc.Function.Name
			}

			// If this tool is currently active, stream its argument delta live.
			// If another tool is currently active (interleaved parallel tool deltas),
			// buffer until the current tool completes so block indices stay valid.
			if activeKind == "tool" && activeTool == toolIdx {
				if tc.Function.Arguments != "" {
					if err := writeSSEEvent(w, "content_block_delta", map[string]any{
						"type":  "content_block_delta",
						"index": state.blockIdx,
						"delta": map[string]any{
							"type":         "input_json_delta",
							"partial_json": tc.Function.Arguments,
						},
					}); err != nil {
						return inTok, outTok, metered, err
					}
				}
				continue
			}

			if !state.started && state.name != "" && activeKind != "tool" {
				callID := state.id
				if callID == "" {
					callID = "toolu_" + rand.Text()
					state.id = callID
				}
				idx, err := openBlock("tool", map[string]any{
					"type":  "tool_use",
					"id":    callID,
					"name":  state.name,
					"input": map[string]any{},
				})
				if err != nil {
					return inTok, outTok, metered, err
				}
				state.started = true
				state.blockIdx = idx
				activeTool = toolIdx
				if state.args.Len() > 0 {
					buffered := state.args.String()
					state.args.Reset()
					if err := writeSSEEvent(w, "content_block_delta", map[string]any{
						"type":  "content_block_delta",
						"index": idx,
						"delta": map[string]any{
							"type":         "input_json_delta",
							"partial_json": buffered,
						},
					}); err != nil {
						return inTok, outTok, metered, err
					}
				}
				if tc.Function.Arguments != "" {
					if err := writeSSEEvent(w, "content_block_delta", map[string]any{
						"type":  "content_block_delta",
						"index": idx,
						"delta": map[string]any{
							"type":         "input_json_delta",
							"partial_json": tc.Function.Arguments,
						},
					}); err != nil {
						return inTok, outTok, metered, err
					}
				}
			} else if tc.Function.Arguments != "" {
				state.args.WriteString(tc.Function.Arguments)
			}
		}
	}

	if err := ensureStarted(); err != nil {
		return inTok, outTok, metered, err
	}
	if err := closeActiveBlock(); err != nil {
		return inTok, outTok, metered, err
	}

	// Flush any buffered parallel tool calls in deterministic index order.
	if len(tools) > 0 {
		indices := make([]int, 0, len(tools))
		for idx := range tools {
			indices = append(indices, idx)
		}
		sort.Ints(indices)
		for _, toolIdx := range indices {
			state := tools[toolIdx]
			if state.started && state.closed && state.args.Len() == 0 {
				continue
			}
			if !state.started {
				callID := state.id
				if callID == "" {
					callID = "toolu_" + rand.Text()
				}
				idx, err := openBlock("tool", map[string]any{
					"type":  "tool_use",
					"id":    callID,
					"name":  state.name,
					"input": map[string]any{},
				})
				if err != nil {
					return inTok, outTok, metered, err
				}
				state.started = true
				state.blockIdx = idx
				activeTool = toolIdx
				if state.args.Len() > 0 {
					if err := writeSSEEvent(w, "content_block_delta", map[string]any{
						"type":  "content_block_delta",
						"index": idx,
						"delta": map[string]any{
							"type":         "input_json_delta",
							"partial_json": state.args.String(),
						},
					}); err != nil {
						return inTok, outTok, metered, err
					}
				}
				if err := closeActiveBlock(); err != nil {
					return inTok, outTok, metered, err
				}
			}
		}
	}

	if stopReason == "" {
		if len(tools) > 0 {
			stopReason = "tool_use"
		} else {
			stopReason = "end_turn"
		}
	}
	if err := writeSSEEvent(w, "message_delta", map[string]any{
		"type": "message_delta",
		"delta": map[string]any{
			"stop_reason":   stopReason,
			"stop_sequence": nil,
		},
		"usage": map[string]any{
			"input_tokens":  inTok,
			"output_tokens": outTok,
		},
	}); err != nil {
		return inTok, outTok, metered, err
	}
	if err := writeSSEEvent(w, "message_stop", map[string]any{
		"type": "message_stop",
	}); err != nil {
		return inTok, outTok, metered, err
	}
	return inTok, outTok, metered, nil
}
