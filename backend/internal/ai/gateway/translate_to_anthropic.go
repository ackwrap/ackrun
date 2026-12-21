//go:build with_ai

package gateway

import (
	"crypto/rand"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"strings"
)

const defaultAnthropicMaxTokens = 4096

type openAIChatRequest struct {
	Model               string            `json:"model"`
	Messages            []openAIChatMsg   `json:"messages"`
	Tools               []openAIChatTool  `json:"tools,omitempty"`
	ToolChoice          json.RawMessage   `json:"tool_choice,omitempty"`
	MaxTokens           int               `json:"max_tokens,omitempty"`
	MaxCompletionTokens int               `json:"max_completion_tokens,omitempty"`
	Temperature         *float64          `json:"temperature,omitempty"`
	TopP                *float64          `json:"top_p,omitempty"`
	Stop                json.RawMessage   `json:"stop,omitempty"`
	Stream              bool              `json:"stream,omitempty"`
}

type openAIChatMsg struct {
	Role       string          `json:"role"`
	Content    json.RawMessage `json:"content"`
	ToolCallID string          `json:"tool_call_id,omitempty"`
	ToolCalls  []chatToolCall  `json:"tool_calls,omitempty"`
}

type openAIChatTool struct {
	Type     string `json:"type"`
	Function struct {
		Name        string          `json:"name"`
		Description string          `json:"description,omitempty"`
		Parameters  json.RawMessage `json:"parameters,omitempty"`
	} `json:"function"`
}

type anthropicUsage struct {
	InputTokens              int64 `json:"input_tokens"`
	OutputTokens             int64 `json:"output_tokens"`
	CacheReadInputTokens     int64 `json:"cache_read_input_tokens,omitempty"`
	CacheCreationInputTokens int64 `json:"cache_creation_input_tokens,omitempty"`
}

type anthropicMessageResp struct {
	ID         string           `json:"id"`
	Type       string           `json:"type"`
	Role       string           `json:"role"`
	Model      string           `json:"model"`
	Content    []anthropicBlock `json:"content"`
	StopReason string           `json:"stop_reason"`
	Usage      *anthropicUsage  `json:"usage,omitempty"`
}

func translateChatToMessagesRequest(raw []byte, overrideModel string) ([]byte, bool, string, error) {
	var req openAIChatRequest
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

	var systemParts []string
	var messages []map[string]any
	appendBlocks := func(role string, blocks []map[string]any) {
		if len(blocks) == 0 {
			return
		}
		// Anthropic requires alternating user/assistant turns; merge consecutive
		// same-role turns (such as multiple tool_result blocks followed by user text).
		if n := len(messages); n > 0 && messages[n-1]["role"] == role {
			existing := messages[n-1]["content"].([]map[string]any)
			messages[n-1]["content"] = append(existing, blocks...)
			return
		}
		messages = append(messages, map[string]any{
			"role":    role,
			"content": blocks,
		})
	}

	for _, msg := range req.Messages {
		switch msg.Role {
		case "system", "developer":
			if txt := extractOpenAIMsgText(msg.Content); txt != "" {
				systemParts = append(systemParts, txt)
			}
		case "tool":
			callID := msg.ToolCallID
			if callID == "" {
				callID = "toolu_" + rand.Text()
			}
			appendBlocks("user", []map[string]any{{
				"type":        "tool_result",
				"tool_use_id": callID,
				"content":     extractOpenAIMsgText(msg.Content),
			}})
		case "user":
			blocks, err := convertOpenAIUserContent(msg.Content)
			if err != nil {
				return nil, false, "", err
			}
			appendBlocks("user", blocks)
		case "assistant":
			var blocks []map[string]any
			if txt := extractOpenAIMsgText(msg.Content); txt != "" {
				blocks = append(blocks, map[string]any{
					"type": "text",
					"text": txt,
				})
			}
			for _, tc := range msg.ToolCalls {
				callID := tc.ID
				if callID == "" {
					callID = "toolu_" + rand.Text()
				}
				blocks = append(blocks, map[string]any{
					"type":  "tool_use",
					"id":    callID,
					"name":  tc.Function.Name,
					"input": parseToolJSONInput(tc.Function.Arguments),
				})
			}
			appendBlocks("assistant", blocks)
		}
	}

	maxTokens := req.MaxTokens
	if maxTokens <= 0 {
		maxTokens = req.MaxCompletionTokens
	}
	if maxTokens <= 0 {
		maxTokens = defaultAnthropicMaxTokens
	}

	payload := map[string]any{
		"model":      modelName,
		"max_tokens": maxTokens,
		"messages":   messages,
	}
	if len(systemParts) > 0 {
		payload["system"] = strings.Join(systemParts, "\n")
	}
	if req.Temperature != nil {
		payload["temperature"] = *req.Temperature
	}
	if req.TopP != nil {
		payload["top_p"] = *req.TopP
	}
	if stops := extractOpenAIStop(req.Stop); len(stops) > 0 {
		payload["stop_sequences"] = stops
	}
	if len(req.Tools) > 0 {
		tools := make([]map[string]any, 0, len(req.Tools))
		for _, t := range req.Tools {
			if t.Type != "function" || strings.TrimSpace(t.Function.Name) == "" {
				continue
			}
			schema := any(map[string]any{"type": "object", "properties": map[string]any{}})
			if len(t.Function.Parameters) > 0 {
				var parsed any
				if json.Unmarshal(t.Function.Parameters, &parsed) == nil && parsed != nil {
					schema = parsed
				}
			}
			entry := map[string]any{
				"name":         t.Function.Name,
				"input_schema": schema,
			}
			if t.Function.Description != "" {
				entry["description"] = t.Function.Description
			}
			tools = append(tools, entry)
		}
		if len(tools) > 0 {
			payload["tools"] = tools
		}
	}
	if tc := convertOpenAIToolChoiceToAnthropic(req.ToolChoice); tc != nil {
		payload["tool_choice"] = tc
	}
	if req.Stream {
		payload["stream"] = true
	}

	out, err := json.Marshal(payload)
	if err != nil {
		return nil, false, "", err
	}
	return out, req.Stream, modelName, nil
}

func translateResponsesToMessagesRequest(raw []byte, overrideModel string) ([]byte, bool, string, error) {
	chatBody, _, _, err := translateResponsesToChatRequest(raw, overrideModel)
	if err != nil {
		return nil, false, "", err
	}
	return translateChatToMessagesRequest(chatBody, overrideModel)
}

func extractOpenAIMsgText(raw json.RawMessage) string {
	if len(raw) == 0 || string(raw) == "null" {
		return ""
	}
	var s string
	if json.Unmarshal(raw, &s) == nil {
		return s
	}
	var parts []struct {
		Type string `json:"type"`
		Text string `json:"text"`
	}
	if json.Unmarshal(raw, &parts) == nil {
		var out []string
		for _, p := range parts {
			if p.Text != "" {
				out = append(out, p.Text)
			}
		}
		return strings.Join(out, "\n")
	}
	return ""
}

func convertOpenAIUserContent(raw json.RawMessage) ([]map[string]any, error) {
	if len(raw) == 0 || string(raw) == "null" {
		return nil, nil
	}
	var plain string
	if json.Unmarshal(raw, &plain) == nil {
		return []map[string]any{{"type": "text", "text": plain}}, nil
	}
	var parts []struct {
		Type     string `json:"type"`
		Text     string `json:"text"`
		ImageURL *struct {
			URL string `json:"url"`
		} `json:"image_url"`
	}
	if err := json.Unmarshal(raw, &parts); err != nil {
		return nil, err
	}
	var blocks []map[string]any
	for _, p := range parts {
		switch p.Type {
		case "text":
			blocks = append(blocks, map[string]any{"type": "text", "text": p.Text})
		case "image_url":
			if p.ImageURL == nil || p.ImageURL.URL == "" {
				continue
			}
			url := p.ImageURL.URL
			if strings.HasPrefix(url, "data:") {
				if comma := strings.IndexByte(url, ','); comma > 5 {
					meta := url[5:comma]
					data := url[comma+1:]
					media := strings.TrimSuffix(meta, ";base64")
					if media == "" {
						media = "image/png"
					}
					blocks = append(blocks, map[string]any{
						"type": "image",
						"source": map[string]any{
							"type":       "base64",
							"media_type": media,
							"data":       data,
						},
					})
					continue
				}
			}
			blocks = append(blocks, map[string]any{
				"type": "image",
				"source": map[string]any{
					"type": "url",
					"url":  url,
				},
			})
		}
	}
	return blocks, nil
}

func extractOpenAIStop(raw json.RawMessage) []string {
	if len(raw) == 0 || string(raw) == "null" {
		return nil
	}
	var single string
	if json.Unmarshal(raw, &single) == nil && single != "" {
		return []string{single}
	}
	var list []string
	if json.Unmarshal(raw, &list) == nil {
		return list
	}
	return nil
}

func convertOpenAIToolChoiceToAnthropic(raw json.RawMessage) any {
	if len(raw) == 0 || string(raw) == "null" {
		return nil
	}
	var mode string
	if json.Unmarshal(raw, &mode) == nil {
		switch mode {
		case "auto":
			return map[string]any{"type": "auto"}
		case "required":
			return map[string]any{"type": "any"}
		case "none":
			return map[string]any{"type": "none"}
		}
		return nil
	}
	var obj struct {
		Type     string `json:"type"`
		Function struct {
			Name string `json:"name"`
		} `json:"function"`
	}
	if json.Unmarshal(raw, &obj) == nil && obj.Type == "function" && obj.Function.Name != "" {
		return map[string]any{"type": "tool", "name": obj.Function.Name}
	}
	return nil
}

func mapAnthropicStopToChat(reason string) string {
	switch reason {
	case "tool_use":
		return "tool_calls"
	case "max_tokens":
		return "length"
	default:
		return "stop"
	}
}

func translateMessagesToChatResponse(raw []byte, fallbackModel string) ([]byte, int64, int64, bool, error) {
	var resp anthropicMessageResp
	if err := json.Unmarshal(raw, &resp); err != nil {
		return nil, 0, 0, false, err
	}
	id := resp.ID
	if id == "" {
		id = "chatcmpl-" + rand.Text()
	}
	modelName := resp.Model
	if modelName == "" {
		modelName = fallbackModel
	}

	var textParts []string
	var thinkingParts []string
	var toolCalls []map[string]any
	for _, b := range resp.Content {
		switch b.Type {
		case "thinking":
			if b.Thinking != "" {
				thinkingParts = append(thinkingParts, b.Thinking)
			}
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

	message := map[string]any{"role": "assistant"}
	if len(textParts) > 0 {
		message["content"] = strings.Join(textParts, "")
	} else if len(toolCalls) > 0 {
		message["content"] = nil
	} else {
		message["content"] = ""
	}
	if len(thinkingParts) > 0 {
		message["reasoning_content"] = strings.Join(thinkingParts, "")
	}
	if len(toolCalls) > 0 {
		message["tool_calls"] = toolCalls
	}

	finishReason := mapAnthropicStopToChat(resp.StopReason)
	if len(toolCalls) > 0 && resp.StopReason == "" {
		finishReason = "tool_calls"
	}

	var inTok, outTok int64
	var metered bool
	if resp.Usage != nil {
		inTok = resp.Usage.InputTokens
		outTok = resp.Usage.OutputTokens
		metered = true
	}

	body := map[string]any{
		"id":     id,
		"object": "chat.completion",
		"model":  modelName,
		"choices": []map[string]any{{
			"index":         0,
			"message":       message,
			"finish_reason": finishReason,
		}},
		"usage": map[string]any{
			"prompt_tokens":     inTok,
			"completion_tokens": outTok,
			"total_tokens":      inTok + outTok,
		},
	}
	out, err := json.Marshal(body)
	return out, inTok, outTok, metered, err
}

func translateMessagesToResponsesResponse(raw []byte, fallbackModel string) ([]byte, int64, int64, bool, error) {
	var resp anthropicMessageResp
	if err := json.Unmarshal(raw, &resp); err != nil {
		return nil, 0, 0, false, err
	}
	respID := "resp_" + rand.Text()
	modelName := resp.Model
	if modelName == "" {
		modelName = fallbackModel
	}

	var output []map[string]any
	var textParts []string
	var thinkingParts []string
	for _, b := range resp.Content {
		switch b.Type {
		case "thinking":
			if b.Thinking != "" {
				thinkingParts = append(thinkingParts, b.Thinking)
			}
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
			output = append(output, map[string]any{
				"id":        "fc_" + rand.Text(),
				"type":      "function_call",
				"status":    "completed",
				"call_id":   callID,
				"name":      b.Name,
				"arguments": args,
			})
		}
	}
	var ordered []map[string]any
	if len(thinkingParts) > 0 {
		ordered = append(ordered, map[string]any{
			"id":     "rs_" + rand.Text(),
			"type":   "reasoning",
			"status": "completed",
			"summary": []map[string]any{
				{"type": "summary_text", "text": strings.Join(thinkingParts, "")},
			},
		})
	}
	if len(textParts) > 0 {
		ordered = append(ordered, map[string]any{
			"id":     "msg_" + rand.Text(),
			"type":   "message",
			"status": "completed",
			"role":   "assistant",
			"content": []map[string]any{
				{"type": "output_text", "text": strings.Join(textParts, ""), "annotations": []any{}},
			},
		})
	}
	ordered = append(ordered, output...)
	if ordered == nil {
		ordered = []map[string]any{}
	}

	status, incomplete := responsesStatusFromFinish(mapAnthropicStopToChat(resp.StopReason))
	var inTok, outTok int64
	var metered bool
	if resp.Usage != nil {
		inTok = resp.Usage.InputTokens
		outTok = resp.Usage.OutputTokens
		metered = true
	}

	out, err := json.Marshal(map[string]any{
		"id":                 respID,
		"object":             "response",
		"status":             status,
		"model":              modelName,
		"output":             ordered,
		"incomplete_details": incomplete,
		"usage": map[string]any{
			"input_tokens":  inTok,
			"output_tokens": outTok,
			"total_tokens":  inTok + outTok,
		},
	})
	return out, inTok, outTok, metered, err
}

type anthropicStreamEvent struct {
	Type    string `json:"type"`
	Index   int    `json:"index"`
	Message *struct {
		ID    string          `json:"id"`
		Model string          `json:"model"`
		Usage *anthropicUsage `json:"usage"`
	} `json:"message"`
	ContentBlock *struct {
		Type string `json:"type"`
		ID   string `json:"id"`
		Name string `json:"name"`
	} `json:"content_block"`
	Delta *struct {
		Type        string `json:"type"`
		Text        string `json:"text"`
		Thinking    string `json:"thinking"`
		PartialJSON string `json:"partial_json"`
		StopReason  string `json:"stop_reason"`
	} `json:"delta"`
	Usage *anthropicUsage `json:"usage"`
}

func streamMessagesToChat(
	w http.ResponseWriter,
	body io.Reader,
	fallbackModel string,
	onFirstByte func(),
) (int64, int64, bool, error) {
	scanner := newSSEReader(body)
	var (
		started    bool
		chatID     = "chatcmpl-" + rand.Text()
		modelName  = fallbackModel
		inTok      int64
		outTok     int64
		metered    bool
		stopReason string
		sawStop    bool

		nextToolIdx = 0
		blockToTool = make(map[int]int)
	)

	sendChunk := func(delta map[string]any, finish any, usage any) error {
		if !started {
			started = true
			if onFirstByte != nil {
				onFirstByte()
			}
		}
		chunk := map[string]any{
			"id":     chatID,
			"object": "chat.completion.chunk",
			"model":  modelName,
		}
		if delta != nil || finish != nil {
			choice := map[string]any{"index": 0, "delta": delta}
			if delta == nil {
				choice["delta"] = map[string]any{}
			}
			choice["finish_reason"] = finish
			chunk["choices"] = []map[string]any{choice}
		} else {
			chunk["choices"] = []any{}
		}
		if usage != nil {
			chunk["usage"] = usage
		}
		return writeSSEEvent(w, "", chunk)
	}

	for {
		data, err := scanner.next()
		if errors.Is(err, io.EOF) {
			break
		}
		if err != nil {
			return inTok, outTok, metered, err
		}
		var ev anthropicStreamEvent
		if json.Unmarshal(data, &ev) != nil {
			continue
		}
		switch ev.Type {
		case "message_start":
			if ev.Message != nil {
				if ev.Message.ID != "" {
					chatID = ev.Message.ID
				}
				if ev.Message.Model != "" {
					modelName = ev.Message.Model
				}
				if ev.Message.Usage != nil {
					inTok = max(inTok, ev.Message.Usage.InputTokens)
					outTok = max(outTok, ev.Message.Usage.OutputTokens)
					metered = true
				}
			}
			if err := sendChunk(map[string]any{"role": "assistant"}, nil, nil); err != nil {
				return inTok, outTok, metered, err
			}
		case "content_block_start":
			if ev.ContentBlock != nil && ev.ContentBlock.Type == "tool_use" {
				toolIdx := nextToolIdx
				nextToolIdx++
				blockToTool[ev.Index] = toolIdx
				callID := ev.ContentBlock.ID
				if callID == "" {
					callID = "call_" + rand.Text()
				}
				if err := sendChunk(map[string]any{
					"tool_calls": []map[string]any{{
						"index": toolIdx,
						"id":    callID,
						"type":  "function",
						"function": map[string]any{
							"name":      ev.ContentBlock.Name,
							"arguments": "",
						},
					}},
				}, nil, nil); err != nil {
					return inTok, outTok, metered, err
				}
			}
		case "content_block_delta":
			if ev.Delta == nil {
				continue
			}
			switch ev.Delta.Type {
			case "thinking_delta":
				if ev.Delta.Thinking != "" {
					if err := sendChunk(map[string]any{"reasoning_content": ev.Delta.Thinking}, nil, nil); err != nil {
						return inTok, outTok, metered, err
					}
				}
			case "text_delta":
				if ev.Delta.Text != "" {
					if err := sendChunk(map[string]any{"content": ev.Delta.Text}, nil, nil); err != nil {
						return inTok, outTok, metered, err
					}
				}
			case "input_json_delta":
				if toolIdx, ok := blockToTool[ev.Index]; ok && ev.Delta.PartialJSON != "" {
					if err := sendChunk(map[string]any{
						"tool_calls": []map[string]any{{
							"index": toolIdx,
							"function": map[string]any{
								"arguments": ev.Delta.PartialJSON,
							},
						}},
					}, nil, nil); err != nil {
						return inTok, outTok, metered, err
					}
				}
			}
		case "message_delta":
			if ev.Delta != nil && ev.Delta.StopReason != "" {
				stopReason = mapAnthropicStopToChat(ev.Delta.StopReason)
			}
			if ev.Usage != nil {
				inTok = max(inTok, ev.Usage.InputTokens)
				outTok = max(outTok, ev.Usage.OutputTokens)
				metered = true
			}
		case "message_stop":
			sawStop = true
		}
	}

	if !sawStop && !started {
		return inTok, outTok, metered, errors.New("empty anthropic stream")
	}
	if stopReason == "" {
		if nextToolIdx > 0 {
			stopReason = "tool_calls"
		} else {
			stopReason = "stop"
		}
	}
	if err := sendChunk(map[string]any{}, stopReason, nil); err != nil {
		return inTok, outTok, metered, err
	}
	if metered {
		if err := sendChunk(nil, nil, map[string]any{
			"prompt_tokens":     inTok,
			"completion_tokens": outTok,
			"total_tokens":      inTok + outTok,
		}); err != nil {
			return inTok, outTok, metered, err
		}
	}
	if _, err := w.Write([]byte("data: [DONE]\n\n")); err != nil {
		return inTok, outTok, metered, err
	}
	if err := http.NewResponseController(w).Flush(); err != nil {
		return inTok, outTok, metered, err
	}
	return inTok, outTok, metered, nil
}

func streamMessagesToResponses(
	w http.ResponseWriter,
	body io.Reader,
	fallbackModel string,
	onFirstByte func(),
) (int64, int64, bool, error) {
	scanner := newSSEReader(body)
	var (
		started      bool
		respID       = "resp_" + rand.Text()
		modelName    = fallbackModel
		seq          int
		inTok        int64
		outTok       int64
		metered      bool
		stopReason   string
		nextOutIdx   int
		finalOutputs []map[string]any

		blockKind = make(map[int]string)
		blockIdx  = make(map[int]int)
		blockID   = make(map[int]string)
		blockCall = make(map[int]string)
		blockName = make(map[int]string)
		blockBuf  = make(map[int]*strings.Builder)
	)

	emit := func(event string, payload map[string]any) error {
		payload["type"] = event
		payload["sequence_number"] = seq
		seq++
		return writeSSEEvent(w, event, payload)
	}

	ensureStarted := func() error {
		if started {
			return nil
		}
		started = true
		if onFirstByte != nil {
			onFirstByte()
		}
		base := map[string]any{
			"id":     respID,
			"object": "response",
			"status": "in_progress",
			"model":  modelName,
			"output": []any{},
		}
		if err := emit("response.created", map[string]any{"response": base}); err != nil {
			return err
		}
		return emit("response.in_progress", map[string]any{"response": base})
	}

	for {
		data, err := scanner.next()
		if errors.Is(err, io.EOF) {
			break
		}
		if err != nil {
			return inTok, outTok, metered, err
		}
		var ev anthropicStreamEvent
		if json.Unmarshal(data, &ev) != nil {
			continue
		}
		switch ev.Type {
		case "message_start":
			if ev.Message != nil {
				if ev.Message.Model != "" {
					modelName = ev.Message.Model
				}
				if ev.Message.Usage != nil {
					inTok = max(inTok, ev.Message.Usage.InputTokens)
					outTok = max(outTok, ev.Message.Usage.OutputTokens)
					metered = true
				}
			}
			if err := ensureStarted(); err != nil {
				return inTok, outTok, metered, err
			}
		case "content_block_start":
			if ev.ContentBlock == nil {
				continue
			}
			if err := ensureStarted(); err != nil {
				return inTok, outTok, metered, err
			}
			outIdx := nextOutIdx
			nextOutIdx++
			blockKind[ev.Index] = ev.ContentBlock.Type
			blockIdx[ev.Index] = outIdx
			blockBuf[ev.Index] = &strings.Builder{}
			switch ev.ContentBlock.Type {
			case "thinking":
				id := "rs_" + rand.Text()
				blockID[ev.Index] = id
				if err := emit("response.output_item.added", map[string]any{
					"output_index": outIdx,
					"item": map[string]any{
						"id":      id,
						"type":    "reasoning",
						"status":  "in_progress",
						"summary": []any{},
					},
				}); err != nil {
					return inTok, outTok, metered, err
				}
			case "text":
				id := "msg_" + rand.Text()
				blockID[ev.Index] = id
				if err := emit("response.output_item.added", map[string]any{
					"output_index": outIdx,
					"item": map[string]any{
						"id":      id,
						"type":    "message",
						"status":  "in_progress",
						"role":    "assistant",
						"content": []any{},
					},
				}); err != nil {
					return inTok, outTok, metered, err
				}
				if err := emit("response.content_part.added", map[string]any{
					"item_id":       id,
					"output_index":  outIdx,
					"content_index": 0,
					"part": map[string]any{
						"type":        "output_text",
						"text":        "",
						"annotations": []any{},
					},
				}); err != nil {
					return inTok, outTok, metered, err
				}
			case "tool_use":
				id := "fc_" + rand.Text()
				callID := ev.ContentBlock.ID
				if callID == "" {
					callID = "call_" + rand.Text()
				}
				blockID[ev.Index] = id
				blockCall[ev.Index] = callID
				blockName[ev.Index] = ev.ContentBlock.Name
				if err := emit("response.output_item.added", map[string]any{
					"output_index": outIdx,
					"item": map[string]any{
						"id":        id,
						"type":      "function_call",
						"status":    "in_progress",
						"call_id":   callID,
						"name":      ev.ContentBlock.Name,
						"arguments": "",
					},
				}); err != nil {
					return inTok, outTok, metered, err
				}
			}
		case "content_block_delta":
			if ev.Delta == nil {
				continue
			}
			id := blockID[ev.Index]
			outIdx := blockIdx[ev.Index]
			buf := blockBuf[ev.Index]
			switch ev.Delta.Type {
			case "thinking_delta":
				if ev.Delta.Thinking != "" {
					if buf != nil {
						buf.WriteString(ev.Delta.Thinking)
					}
					if err := emit("response.reasoning_summary_text.delta", map[string]any{
						"item_id":       id,
						"output_index":  outIdx,
						"summary_index": 0,
						"delta":         ev.Delta.Thinking,
					}); err != nil {
						return inTok, outTok, metered, err
					}
				}
			case "text_delta":
				if ev.Delta.Text != "" {
					if buf != nil {
						buf.WriteString(ev.Delta.Text)
					}
					if err := emit("response.output_text.delta", map[string]any{
						"item_id":       id,
						"output_index":  outIdx,
						"content_index": 0,
						"delta":         ev.Delta.Text,
					}); err != nil {
						return inTok, outTok, metered, err
					}
				}
			case "input_json_delta":
				if ev.Delta.PartialJSON != "" {
					if buf != nil {
						buf.WriteString(ev.Delta.PartialJSON)
					}
					if err := emit("response.function_call_arguments.delta", map[string]any{
						"item_id":      id,
						"output_index": outIdx,
						"delta":        ev.Delta.PartialJSON,
					}); err != nil {
						return inTok, outTok, metered, err
					}
				}
			}
		case "content_block_stop":
			kind := blockKind[ev.Index]
			id := blockID[ev.Index]
			outIdx := blockIdx[ev.Index]
			full := ""
			if buf := blockBuf[ev.Index]; buf != nil {
				full = buf.String()
			}
			switch kind {
			case "thinking":
				item := map[string]any{
					"id":     id,
					"type":   "reasoning",
					"status": "completed",
					"summary": []map[string]any{
						{"type": "summary_text", "text": full},
					},
				}
				if err := emit("response.reasoning_summary_text.done", map[string]any{
					"item_id":       id,
					"output_index":  outIdx,
					"summary_index": 0,
					"text":          full,
				}); err != nil {
					return inTok, outTok, metered, err
				}
				if err := emit("response.output_item.done", map[string]any{
					"output_index": outIdx,
					"item":         item,
				}); err != nil {
					return inTok, outTok, metered, err
				}
				finalOutputs = append(finalOutputs, item)
			case "text":
				part := map[string]any{"type": "output_text", "text": full, "annotations": []any{}}
				item := map[string]any{
					"id":      id,
					"type":    "message",
					"status":  "completed",
					"role":    "assistant",
					"content": []map[string]any{part},
				}
				if err := emit("response.output_text.done", map[string]any{
					"item_id":       id,
					"output_index":  outIdx,
					"content_index": 0,
					"text":          full,
				}); err != nil {
					return inTok, outTok, metered, err
				}
				if err := emit("response.content_part.done", map[string]any{
					"item_id":       id,
					"output_index":  outIdx,
					"content_index": 0,
					"part":          part,
				}); err != nil {
					return inTok, outTok, metered, err
				}
				if err := emit("response.output_item.done", map[string]any{
					"output_index": outIdx,
					"item":         item,
				}); err != nil {
					return inTok, outTok, metered, err
				}
				finalOutputs = append(finalOutputs, item)
			case "tool_use":
				if full == "" {
					full = "{}"
				}
				item := map[string]any{
					"id":        id,
					"type":      "function_call",
					"status":    "completed",
					"call_id":   blockCall[ev.Index],
					"name":      blockName[ev.Index],
					"arguments": full,
				}
				if err := emit("response.function_call_arguments.done", map[string]any{
					"item_id":      id,
					"output_index": outIdx,
					"arguments":    full,
				}); err != nil {
					return inTok, outTok, metered, err
				}
				if err := emit("response.output_item.done", map[string]any{
					"output_index": outIdx,
					"item":         item,
				}); err != nil {
					return inTok, outTok, metered, err
				}
				finalOutputs = append(finalOutputs, item)
			}
		case "message_delta":
			if ev.Delta != nil && ev.Delta.StopReason != "" {
				stopReason = mapAnthropicStopToChat(ev.Delta.StopReason)
			}
			if ev.Usage != nil {
				inTok = max(inTok, ev.Usage.InputTokens)
				outTok = max(outTok, ev.Usage.OutputTokens)
				metered = true
			}
		}
	}

	if err := ensureStarted(); err != nil {
		return inTok, outTok, metered, err
	}
	if finalOutputs == nil {
		finalOutputs = []map[string]any{}
	}
	status, incomplete := responsesStatusFromFinish(stopReason)
	finalEvent := "response.completed"
	if status == "incomplete" {
		finalEvent = "response.incomplete"
	}
	if err := emit(finalEvent, map[string]any{
		"response": map[string]any{
			"id":                 respID,
			"object":             "response",
			"status":             status,
			"model":              modelName,
			"output":             finalOutputs,
			"incomplete_details": incomplete,
			"usage": map[string]any{
				"input_tokens":  inTok,
				"output_tokens": outTok,
				"total_tokens":  inTok + outTok,
			},
		},
	}); err != nil {
		return inTok, outTok, metered, err
	}
	return inTok, outTok, metered, nil
}
