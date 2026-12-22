//go:build with_ai

package gateway

import (
	"crypto/rand"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"sort"
	"strings"
)

// IncompatibleTranslationError reports a request feature that cannot be
// translated losslessly across protocols and therefore requires a native
// upstream or omitting the unsupported field.
type IncompatibleTranslationError struct {
	Feature string
	Message string
}

func (e *IncompatibleTranslationError) Error() string {
	if e == nil {
		return ""
	}
	return e.Message
}

type responsesRequest struct {
	Model              string          `json:"model"`
	PreviousResponseID string          `json:"previous_response_id,omitempty"`
	Instructions       string          `json:"instructions,omitempty"`
	Input              json.RawMessage `json:"input"`
	Tools              []responsesTool `json:"tools,omitempty"`
	ToolChoice         json.RawMessage `json:"tool_choice,omitempty"`
	MaxOutputTokens    int             `json:"max_output_tokens,omitempty"`
	Temperature        *float64        `json:"temperature,omitempty"`
	TopP               *float64        `json:"top_p,omitempty"`
	Stream             bool            `json:"stream,omitempty"`
}

type responsesTool struct {
	Type        string          `json:"type"`
	Name        string          `json:"name,omitempty"`
	Description string          `json:"description,omitempty"`
	Parameters  json.RawMessage `json:"parameters,omitempty"`
	Function    *struct {
		Name        string          `json:"name"`
		Description string          `json:"description,omitempty"`
		Parameters  json.RawMessage `json:"parameters,omitempty"`
	} `json:"function,omitempty"`
}

type responsesInputItem struct {
	Type      string          `json:"type,omitempty"`
	Role      string          `json:"role,omitempty"`
	Content   json.RawMessage `json:"content,omitempty"`
	Summary   json.RawMessage `json:"summary,omitempty"`
	CallID    string          `json:"call_id,omitempty"`
	ID        string          `json:"id,omitempty"`
	Name      string          `json:"name,omitempty"`
	Arguments string          `json:"arguments,omitempty"`
	Output    json.RawMessage `json:"output,omitempty"`
}

type responsesContentPart struct {
	Type     string          `json:"type"`
	Text     string          `json:"text,omitempty"`
	ImageURL json.RawMessage `json:"image_url,omitempty"`
}

func translateResponsesToChatRequest(raw []byte, overrideModel string) ([]byte, bool, string, error) {
	var req responsesRequest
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
	if strings.TrimSpace(req.PreviousResponseID) != "" {
		return nil, false, "", &IncompatibleTranslationError{
			Feature: "previous_response_id",
			Message: "previous_response_id cannot be translated across protocols; select a native OpenAI Responses model or omit previous_response_id",
		}
	}
	for _, t := range req.Tools {
		kind := strings.TrimSpace(t.Type)
		if kind != "" && kind != "function" {
			return nil, false, "", &IncompatibleTranslationError{
				Feature: "tool:" + kind,
				Message: "Responses built-in tool '" + kind + "' cannot be translated across protocols; select a native OpenAI Responses model",
			}
		}
	}

	var outMsgs []map[string]any
	if strings.TrimSpace(req.Instructions) != "" {
		outMsgs = append(outMsgs, map[string]any{
			"role":    "system",
			"content": req.Instructions,
		})
	}

	if len(req.Input) > 0 && string(req.Input) != "null" {
		var plain string
		if json.Unmarshal(req.Input, &plain) == nil {
			outMsgs = append(outMsgs, map[string]any{
				"role":    "user",
				"content": plain,
			})
		} else {
			var items []responsesInputItem
			if err := json.Unmarshal(req.Input, &items); err != nil {
				return nil, false, "", err
			}
			for _, item := range items {
				switch item.Type {
				case "reasoning":
					if summary := extractResponsesReasoningSummary(item.Summary); summary != "" {
						outMsgs = append(outMsgs, map[string]any{
							"role":    "assistant",
							"content": summary,
						})
					}
					continue
				case "function_call":
					callID := item.CallID
					if callID == "" {
						callID = item.ID
					}
					if callID == "" {
						callID = "call_" + rand.Text()
					}
					tc := map[string]any{
						"id":   callID,
						"type": "function",
						"function": map[string]any{
							"name":      item.Name,
							"arguments": item.Arguments,
						},
					}
					// Merge consecutive function calls into the preceding assistant turn.
					if n := len(outMsgs); n > 0 && outMsgs[n-1]["role"] == "assistant" {
						existing, _ := outMsgs[n-1]["tool_calls"].([]map[string]any)
						outMsgs[n-1]["tool_calls"] = append(existing, tc)
					} else {
						outMsgs = append(outMsgs, map[string]any{
							"role":       "assistant",
							"content":    nil,
							"tool_calls": []map[string]any{tc},
						})
					}
				case "function_call_output":
					outMsgs = append(outMsgs, map[string]any{
						"role":         "tool",
						"tool_call_id": item.CallID,
						"content":      flattenResponsesOutput(item.Output),
					})
				default:
					msg, ok, err := convertResponsesMessageItem(item)
					if err != nil {
						return nil, false, "", err
					}
					if ok {
						outMsgs = append(outMsgs, msg)
					}
				}
			}
		}
	}

	payload := map[string]any{
		"model":    modelName,
		"messages": outMsgs,
	}
	if req.MaxOutputTokens > 0 {
		payload["max_tokens"] = req.MaxOutputTokens
	}
	if req.Temperature != nil {
		payload["temperature"] = *req.Temperature
	}
	if req.TopP != nil {
		payload["top_p"] = *req.TopP
	}
	if len(req.Tools) > 0 {
		tools := make([]map[string]any, 0, len(req.Tools))
		for _, t := range req.Tools {
			if t.Type != "function" {
				continue
			}
			name := t.Name
			desc := t.Description
			paramsRaw := t.Parameters
			if t.Function != nil {
				if t.Function.Name != "" {
					name = t.Function.Name
				}
				if t.Function.Description != "" {
					desc = t.Function.Description
				}
				if len(t.Function.Parameters) > 0 {
					paramsRaw = t.Function.Parameters
				}
			}
			if strings.TrimSpace(name) == "" {
				continue
			}
			fn := map[string]any{"name": name}
			if desc != "" {
				fn["description"] = desc
			}
			if len(paramsRaw) > 0 {
				var schema any
				if json.Unmarshal(paramsRaw, &schema) == nil {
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
	if tc := convertResponsesToolChoice(req.ToolChoice); tc != nil {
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

func extractResponsesReasoningSummary(raw json.RawMessage) string {
	if len(raw) == 0 || string(raw) == "null" {
		return ""
	}
	var parts []struct {
		Text string `json:"text"`
	}
	if json.Unmarshal(raw, &parts) != nil || len(parts) == 0 {
		return ""
	}
	var out []string
	for _, p := range parts {
		if t := strings.TrimSpace(p.Text); t != "" {
			out = append(out, t)
		}
	}
	return strings.Join(out, "\n")
}

func convertResponsesMessageItem(item responsesInputItem) (map[string]any, bool, error) {
	role := item.Role
	if role == "" {
		return nil, false, nil
	}
	if role == "developer" {
		role = "system"
	}
	var plain string
	if json.Unmarshal(item.Content, &plain) == nil {
		return map[string]any{"role": role, "content": plain}, true, nil
	}
	var parts []responsesContentPart
	if err := json.Unmarshal(item.Content, &parts); err != nil {
		return nil, false, err
	}
	var textParts []string
	var contentParts []map[string]any
	hasImage := false
	for _, p := range parts {
		switch p.Type {
		case "input_text", "output_text", "text":
			textParts = append(textParts, p.Text)
			contentParts = append(contentParts, map[string]any{"type": "text", "text": p.Text})
		case "input_image":
			if url := extractResponsesImageURL(p.ImageURL); url != "" {
				hasImage = true
				contentParts = append(contentParts, map[string]any{
					"type":      "image_url",
					"image_url": map[string]any{"url": url},
				})
			}
		}
	}
	if !hasImage {
		return map[string]any{"role": role, "content": strings.Join(textParts, "\n")}, true, nil
	}
	return map[string]any{"role": role, "content": contentParts}, true, nil
}

func extractResponsesImageURL(raw json.RawMessage) string {
	if len(raw) == 0 || string(raw) == "null" {
		return ""
	}
	var s string
	if json.Unmarshal(raw, &s) == nil {
		return s
	}
	var obj struct {
		URL string `json:"url"`
	}
	if json.Unmarshal(raw, &obj) == nil {
		return obj.URL
	}
	return ""
}

func flattenResponsesOutput(raw json.RawMessage) string {
	if len(raw) == 0 || string(raw) == "null" {
		return ""
	}
	var s string
	if json.Unmarshal(raw, &s) == nil {
		return s
	}
	var parts []responsesContentPart
	if json.Unmarshal(raw, &parts) == nil {
		var text []string
		for _, p := range parts {
			if p.Text != "" {
				text = append(text, p.Text)
			}
		}
		return strings.Join(text, "\n")
	}
	return string(raw)
}

func convertResponsesToolChoice(raw json.RawMessage) any {
	if len(raw) == 0 || string(raw) == "null" {
		return nil
	}
	var mode string
	if json.Unmarshal(raw, &mode) == nil {
		switch mode {
		case "auto", "none", "required":
			return mode
		}
		return nil
	}
	var obj struct {
		Type string `json:"type"`
		Name string `json:"name"`
	}
	if json.Unmarshal(raw, &obj) == nil && obj.Type == "function" && obj.Name != "" {
		return map[string]any{
			"type":     "function",
			"function": map[string]any{"name": obj.Name},
		}
	}
	return nil
}

func responsesStatusFromFinish(finishReason string) (string, any) {
	if finishReason == "length" {
		return "incomplete", map[string]any{"reason": "max_output_tokens"}
	}
	return "completed", nil
}

func translateChatToResponsesResponse(raw []byte, fallbackModel string) ([]byte, int64, int64, bool, error) {
	var resp chatCompletionResp
	if err := json.Unmarshal(raw, &resp); err != nil {
		return nil, 0, 0, false, err
	}
	respID := "resp_" + rand.Text()
	if strings.HasPrefix(resp.ID, "resp_") {
		respID = resp.ID
	}
	modelName := resp.Model
	if modelName == "" {
		modelName = fallbackModel
	}

	var output []map[string]any
	status := "completed"
	var incomplete any
	if len(resp.Choices) > 0 {
		choice := resp.Choices[0]
		status, incomplete = responsesStatusFromFinish(choice.FinishReason)
		if reasoning := choice.Message.reasoningText(); reasoning != "" {
			output = append(output, map[string]any{
				"id":     "rs_" + rand.Text(),
				"type":   "reasoning",
				"status": "completed",
				"summary": []map[string]any{
					{"type": "summary_text", "text": reasoning},
				},
			})
		}
		if choice.Message.Content != nil && *choice.Message.Content != "" {
			output = append(output, map[string]any{
				"id":     "msg_" + rand.Text(),
				"type":   "message",
				"status": "completed",
				"role":   "assistant",
				"content": []map[string]any{
					{"type": "output_text", "text": *choice.Message.Content, "annotations": []any{}},
				},
			})
		}
		for _, tc := range choice.Message.ToolCalls {
			callID := tc.ID
			if callID == "" {
				callID = "call_" + rand.Text()
			}
			output = append(output, map[string]any{
				"id":        "fc_" + rand.Text(),
				"type":      "function_call",
				"status":    "completed",
				"call_id":   callID,
				"name":      tc.Function.Name,
				"arguments": tc.Function.Arguments,
			})
		}
	}
	if output == nil {
		output = []map[string]any{}
	}

	var inTok, outTok int64
	var metered bool
	if resp.Usage != nil {
		inTok = resp.Usage.PromptTokens
		outTok = resp.Usage.CompletionTokens
		metered = true
	}

	body := map[string]any{
		"id":                 respID,
		"object":             "response",
		"status":             status,
		"model":              modelName,
		"output":             output,
		"incomplete_details": incomplete,
		"usage": map[string]any{
			"input_tokens":  inTok,
			"output_tokens": outTok,
			"total_tokens":  inTok + outTok,
		},
	}
	out, err := json.Marshal(body)
	return out, inTok, outTok, metered, err
}

type activeResponseTool struct {
	outputIdx int
	itemID    string
	callID    string
	name      string
	args      strings.Builder
	added     bool
}

func streamChatToResponses(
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
		finishReason string

		nextOutputIdx   int
		reasoningOpened bool
		reasoningIdx    int
		reasoningID     string
		reasoningBuf    strings.Builder

		messageOpened bool
		messageIdx    int
		messageID     string
		messageBuf    strings.Builder

		tools = make(map[int]*activeResponseTool)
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
		var chunk chatStreamChunk
		if json.Unmarshal(data, &chunk) != nil {
			continue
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
			finishReason = choice.FinishReason
		}

		if reasoning := choice.Delta.reasoningText(); reasoning != "" {
			if err := ensureStarted(); err != nil {
				return inTok, outTok, metered, err
			}
			if !reasoningOpened {
				reasoningOpened = true
				reasoningIdx = nextOutputIdx
				nextOutputIdx++
				reasoningID = "rs_" + rand.Text()
				if err := emit("response.output_item.added", map[string]any{
					"output_index": reasoningIdx,
					"item": map[string]any{
						"id":      reasoningID,
						"type":    "reasoning",
						"status":  "in_progress",
						"summary": []any{},
					},
				}); err != nil {
					return inTok, outTok, metered, err
				}
			}
			reasoningBuf.WriteString(reasoning)
			if err := emit("response.reasoning_summary_text.delta", map[string]any{
				"item_id":       reasoningID,
				"output_index":  reasoningIdx,
				"summary_index": 0,
				"delta":         reasoning,
			}); err != nil {
				return inTok, outTok, metered, err
			}
		}

		if choice.Delta.Content != nil && *choice.Delta.Content != "" {
			if err := ensureStarted(); err != nil {
				return inTok, outTok, metered, err
			}
			if !messageOpened {
				messageOpened = true
				messageIdx = nextOutputIdx
				nextOutputIdx++
				messageID = "msg_" + rand.Text()
				if err := emit("response.output_item.added", map[string]any{
					"output_index": messageIdx,
					"item": map[string]any{
						"id":      messageID,
						"type":    "message",
						"status":  "in_progress",
						"role":    "assistant",
						"content": []any{},
					},
				}); err != nil {
					return inTok, outTok, metered, err
				}
				if err := emit("response.content_part.added", map[string]any{
					"item_id":       messageID,
					"output_index":  messageIdx,
					"content_index": 0,
					"part": map[string]any{
						"type":        "output_text",
						"text":        "",
						"annotations": []any{},
					},
				}); err != nil {
					return inTok, outTok, metered, err
				}
			}
			messageBuf.WriteString(*choice.Delta.Content)
			if err := emit("response.output_text.delta", map[string]any{
				"item_id":       messageID,
				"output_index":  messageIdx,
				"content_index": 0,
				"delta":         *choice.Delta.Content,
			}); err != nil {
				return inTok, outTok, metered, err
			}
		}

		for _, tc := range choice.Delta.ToolCalls {
			if err := ensureStarted(); err != nil {
				return inTok, outTok, metered, err
			}
			toolIdx := 0
			if tc.Index != nil {
				toolIdx = *tc.Index
			}
			state := tools[toolIdx]
			if state == nil {
				state = &activeResponseTool{
					outputIdx: nextOutputIdx,
					itemID:    "fc_" + rand.Text(),
				}
				nextOutputIdx++
				tools[toolIdx] = state
			}
			if tc.ID != "" {
				state.callID = tc.ID
			}
			if tc.Function.Name != "" {
				state.name = tc.Function.Name
			}
			if !state.added && state.name != "" {
				if state.callID == "" {
					state.callID = "call_" + rand.Text()
				}
				state.added = true
				if err := emit("response.output_item.added", map[string]any{
					"output_index": state.outputIdx,
					"item": map[string]any{
						"id":        state.itemID,
						"type":      "function_call",
						"status":    "in_progress",
						"call_id":   state.callID,
						"name":      state.name,
						"arguments": "",
					},
				}); err != nil {
					return inTok, outTok, metered, err
				}
				if state.args.Len() > 0 {
					if err := emit("response.function_call_arguments.delta", map[string]any{
						"item_id":      state.itemID,
						"output_index": state.outputIdx,
						"delta":        state.args.String(),
					}); err != nil {
						return inTok, outTok, metered, err
					}
				}
			}
			if tc.Function.Arguments != "" {
				state.args.WriteString(tc.Function.Arguments)
				if state.added {
					if err := emit("response.function_call_arguments.delta", map[string]any{
						"item_id":      state.itemID,
						"output_index": state.outputIdx,
						"delta":        tc.Function.Arguments,
					}); err != nil {
						return inTok, outTok, metered, err
					}
				}
			}
		}
	}

	if err := ensureStarted(); err != nil {
		return inTok, outTok, metered, err
	}

	// Build final output array ordered by output_index and emit done events.
	type orderedItem struct {
		idx  int
		item map[string]any
	}
	var finalItems []orderedItem

	if reasoningOpened {
		full := reasoningBuf.String()
		item := map[string]any{
			"id":     reasoningID,
			"type":   "reasoning",
			"status": "completed",
			"summary": []map[string]any{
				{"type": "summary_text", "text": full},
			},
		}
		if err := emit("response.reasoning_summary_text.done", map[string]any{
			"item_id":       reasoningID,
			"output_index":  reasoningIdx,
			"summary_index": 0,
			"text":          full,
		}); err != nil {
			return inTok, outTok, metered, err
		}
		if err := emit("response.output_item.done", map[string]any{
			"output_index": reasoningIdx,
			"item":         item,
		}); err != nil {
			return inTok, outTok, metered, err
		}
		finalItems = append(finalItems, orderedItem{idx: reasoningIdx, item: item})
	}

	if messageOpened {
		full := messageBuf.String()
		part := map[string]any{
			"type":        "output_text",
			"text":        full,
			"annotations": []any{},
		}
		item := map[string]any{
			"id":      messageID,
			"type":    "message",
			"status":  "completed",
			"role":    "assistant",
			"content": []map[string]any{part},
		}
		if err := emit("response.output_text.done", map[string]any{
			"item_id":       messageID,
			"output_index":  messageIdx,
			"content_index": 0,
			"text":          full,
		}); err != nil {
			return inTok, outTok, metered, err
		}
		if err := emit("response.content_part.done", map[string]any{
			"item_id":       messageID,
			"output_index":  messageIdx,
			"content_index": 0,
			"part":          part,
		}); err != nil {
			return inTok, outTok, metered, err
		}
		if err := emit("response.output_item.done", map[string]any{
			"output_index": messageIdx,
			"item":         item,
		}); err != nil {
			return inTok, outTok, metered, err
		}
		finalItems = append(finalItems, orderedItem{idx: messageIdx, item: item})
	}

	if len(tools) > 0 {
		toolIndices := make([]int, 0, len(tools))
		for k := range tools {
			toolIndices = append(toolIndices, k)
		}
		sort.Ints(toolIndices)
		for _, k := range toolIndices {
			state := tools[k]
			if state.callID == "" {
				state.callID = "call_" + rand.Text()
			}
			fullArgs := state.args.String()
			if !state.added {
				state.added = true
				if err := emit("response.output_item.added", map[string]any{
					"output_index": state.outputIdx,
					"item": map[string]any{
						"id":        state.itemID,
						"type":      "function_call",
						"status":    "in_progress",
						"call_id":   state.callID,
						"name":      state.name,
						"arguments": "",
					},
				}); err != nil {
					return inTok, outTok, metered, err
				}
				if fullArgs != "" {
					if err := emit("response.function_call_arguments.delta", map[string]any{
						"item_id":      state.itemID,
						"output_index": state.outputIdx,
						"delta":        fullArgs,
					}); err != nil {
						return inTok, outTok, metered, err
					}
				}
			}
			item := map[string]any{
				"id":        state.itemID,
				"type":      "function_call",
				"status":    "completed",
				"call_id":   state.callID,
				"name":      state.name,
				"arguments": fullArgs,
			}
			if err := emit("response.function_call_arguments.done", map[string]any{
				"item_id":      state.itemID,
				"output_index": state.outputIdx,
				"arguments":    fullArgs,
			}); err != nil {
				return inTok, outTok, metered, err
			}
			if err := emit("response.output_item.done", map[string]any{
				"output_index": state.outputIdx,
				"item":         item,
			}); err != nil {
				return inTok, outTok, metered, err
			}
			finalItems = append(finalItems, orderedItem{idx: state.outputIdx, item: item})
		}
	}

	sort.Slice(finalItems, func(i, j int) bool { return finalItems[i].idx < finalItems[j].idx })
	output := make([]map[string]any, 0, len(finalItems))
	for _, it := range finalItems {
		output = append(output, it.item)
	}

	status, incomplete := responsesStatusFromFinish(finishReason)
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
			"output":             output,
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
