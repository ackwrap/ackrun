//go:build with_ai

package gateway

import (
	"crypto/rand"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"strings"
	"time"
)

// translateChatToResponsesRequest converts an OpenAI Chat Completions request
// into an OpenAI Responses API request when a model explicitly selects
// api_format="responses".
func translateChatToResponsesRequest(raw []byte, overrideModel string) ([]byte, bool, string, error) {
	var req struct {
		Model    string `json:"model"`
		Messages []struct {
			Role       string          `json:"role"`
			Content    json.RawMessage `json:"content"`
			ToolCallID string          `json:"tool_call_id,omitempty"`
			ToolCalls  []struct {
				ID       string `json:"id"`
				Type     string `json:"type"`
				Function struct {
					Name      string `json:"name"`
					Arguments string `json:"arguments"`
				} `json:"function"`
			} `json:"tool_calls,omitempty"`
		} `json:"messages"`
		Tools []struct {
			Type     string `json:"type"`
			Function *struct {
				Name        string          `json:"name"`
				Description string          `json:"description,omitempty"`
				Parameters  json.RawMessage `json:"parameters,omitempty"`
			} `json:"function,omitempty"`
		} `json:"tools,omitempty"`
		ToolChoice          json.RawMessage `json:"tool_choice,omitempty"`
		MaxTokens           int             `json:"max_tokens,omitempty"`
		MaxCompletionTokens int             `json:"max_completion_tokens,omitempty"`
		Temperature         *float64        `json:"temperature,omitempty"`
		TopP                *float64        `json:"top_p,omitempty"`
		Stream              bool            `json:"stream,omitempty"`
		ReasoningEffort     string          `json:"reasoning_effort,omitempty"`
	}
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

	var sysParts []string
	var input []any
	for _, m := range req.Messages {
		switch m.Role {
		case "system", "developer":
			if txt := extractOpenAIMsgText(m.Content); txt != "" {
				sysParts = append(sysParts, txt)
			}
		case "tool":
			callID := strings.TrimSpace(m.ToolCallID)
			if callID == "" {
				callID = "call_" + rand.Text()
			}
			input = append(input, map[string]any{
				"type":    "function_call_output",
				"call_id": callID,
				"output":  extractOpenAIMsgText(m.Content),
			})
		case "assistant":
			if txt := extractOpenAIMsgText(m.Content); txt != "" {
				input = append(input, map[string]any{
					"type": "message",
					"role": "assistant",
					"content": []map[string]any{
						{"type": "output_text", "text": txt},
					},
				})
			}
			for _, tc := range m.ToolCalls {
				callID := strings.TrimSpace(tc.ID)
				if callID == "" {
					callID = "call_" + rand.Text()
				}
				input = append(input, map[string]any{
					"type":      "function_call",
					"call_id":   callID,
					"name":      tc.Function.Name,
					"arguments": tc.Function.Arguments,
				})
			}
		default: // user
			content := convertChatContentToResponsesInput(m.Content)
			input = append(input, map[string]any{
				"type":    "message",
				"role":    "user",
				"content": content,
			})
		}
	}

	payload := map[string]any{
		"model": modelName,
		"input": input,
	}
	if len(sysParts) > 0 {
		payload["instructions"] = strings.Join(sysParts, "\n\n")
	}
	maxOut := req.MaxCompletionTokens
	if maxOut <= 0 {
		maxOut = req.MaxTokens
	}
	if maxOut > 0 {
		payload["max_output_tokens"] = maxOut
	}
	if req.Temperature != nil {
		payload["temperature"] = *req.Temperature
	}
	if req.TopP != nil {
		payload["top_p"] = *req.TopP
	}
	if strings.TrimSpace(req.ReasoningEffort) != "" {
		payload["reasoning"] = map[string]any{"effort": strings.TrimSpace(req.ReasoningEffort)}
	}
	if len(req.Tools) > 0 {
		var tools []map[string]any
		for _, t := range req.Tools {
			if t.Function == nil || strings.TrimSpace(t.Function.Name) == "" {
				continue
			}
			item := map[string]any{
				"type": "function",
				"name": t.Function.Name,
			}
			if t.Function.Description != "" {
				item["description"] = t.Function.Description
			}
			if len(t.Function.Parameters) > 0 {
				var schema any
				if json.Unmarshal(t.Function.Parameters, &schema) == nil {
					item["parameters"] = schema
				}
			}
			tools = append(tools, item)
		}
		if len(tools) > 0 {
			payload["tools"] = tools
		}
	}
	if len(req.ToolChoice) > 0 && string(req.ToolChoice) != "null" {
		var tc any
		if json.Unmarshal(req.ToolChoice, &tc) == nil {
			payload["tool_choice"] = tc
		}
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

func convertChatContentToResponsesInput(raw json.RawMessage) any {
	if len(raw) == 0 || string(raw) == "null" {
		return ""
	}
	var plain string
	if json.Unmarshal(raw, &plain) == nil {
		return plain
	}
	var parts []struct {
		Type     string `json:"type"`
		Text     string `json:"text,omitempty"`
		ImageURL *struct {
			URL string `json:"url"`
		} `json:"image_url,omitempty"`
	}
	if json.Unmarshal(raw, &parts) != nil {
		return extractOpenAIMsgText(raw)
	}
	out := make([]map[string]any, 0, len(parts))
	for _, p := range parts {
		switch p.Type {
		case "text":
			out = append(out, map[string]any{"type": "input_text", "text": p.Text})
		case "image_url":
			if p.ImageURL != nil && p.ImageURL.URL != "" {
				out = append(out, map[string]any{"type": "input_image", "image_url": p.ImageURL.URL})
			}
		}
	}
	return out
}

func translateResponsesToChatResponse(raw []byte, fallbackModel string) ([]byte, error) {
	var resp struct {
		ID     string `json:"id"`
		Model  string `json:"model"`
		Status string `json:"status"`
		Output []struct {
			Type      string `json:"type"`
			Role      string `json:"role,omitempty"`
			CallID    string `json:"call_id,omitempty"`
			ID        string `json:"id,omitempty"`
			Name      string `json:"name,omitempty"`
			Arguments string `json:"arguments,omitempty"`
			Content   []struct {
				Type string `json:"type"`
				Text string `json:"text,omitempty"`
			} `json:"content,omitempty"`
		} `json:"output"`
		Usage *struct {
			InputTokens  int64 `json:"input_tokens"`
			OutputTokens int64 `json:"output_tokens"`
			TotalTokens  int64 `json:"total_tokens"`
		} `json:"usage,omitempty"`
	}
	if err := json.Unmarshal(raw, &resp); err != nil {
		return nil, err
	}
	modelName := resp.Model
	if modelName == "" {
		modelName = fallbackModel
	}
	id := resp.ID
	if id == "" {
		id = "chatcmpl-" + rand.Text()
	}

	var textParts []string
	var toolCalls []map[string]any
	for _, item := range resp.Output {
		switch item.Type {
		case "message":
			for _, c := range item.Content {
				if c.Type == "output_text" || c.Type == "text" {
					textParts = append(textParts, c.Text)
				}
			}
		case "function_call":
			callID := item.CallID
			if callID == "" {
				callID = item.ID
			}
			toolCalls = append(toolCalls, map[string]any{
				"id":   callID,
				"type": "function",
				"function": map[string]any{
					"name":      item.Name,
					"arguments": item.Arguments,
				},
			})
		}
	}
	finishReason := "stop"
	if len(toolCalls) > 0 {
		finishReason = "tool_calls"
	} else if resp.Status == "incomplete" {
		finishReason = "length"
	}
	msg := map[string]any{
		"role":    "assistant",
		"content": strings.Join(textParts, ""),
	}
	if len(toolCalls) > 0 {
		if msg["content"] == "" {
			msg["content"] = nil
		}
		msg["tool_calls"] = toolCalls
	}
	out := map[string]any{
		"id":      id,
		"object":  "chat.completion",
		"created": time.Now().Unix(),
		"model":   modelName,
		"choices": []map[string]any{
			{
				"index":         0,
				"message":       msg,
				"finish_reason": finishReason,
			},
		},
	}
	if resp.Usage != nil {
		total := resp.Usage.TotalTokens
		if total == 0 {
			total = resp.Usage.InputTokens + resp.Usage.OutputTokens
		}
		out["usage"] = map[string]any{
			"prompt_tokens":     resp.Usage.InputTokens,
			"completion_tokens": resp.Usage.OutputTokens,
			"total_tokens":      total,
		}
	}
	return json.Marshal(out)
}

func streamResponsesToChat(w http.ResponseWriter, body io.Reader, fallbackModel string, onFirst func()) error {
	ctrl := http.NewResponseController(w)
	sc := newSSEReader(body)

	chatID := "chatcmpl-" + rand.Text()
	modelName := fallbackModel
	created := time.Now().Unix()
	firstSent := false
	roleSent := false
	sawTool := false
	finishReason := "stop"
	toolIdxByItem := map[string]int{}
	nextToolIdx := 0

	writeChunk := func(payload map[string]any) error {
		if !firstSent {
			firstSent = true
			if onFirst != nil {
				onFirst()
			}
		}
		b, err := json.Marshal(payload)
		if err != nil {
			return err
		}
		if _, err := fmt.Fprintf(w, "data: %s\n\n", b); err != nil {
			return err
		}
		return ctrl.Flush()
	}

	terminal := false
	processEvent := func(raw []byte, evType string) error {
		var ev map[string]any
		if json.Unmarshal(raw, &ev) != nil || ev == nil {
			return errors.New("invalid Responses stream event")
		}
		response, _ := ev["response"].(map[string]any)
		if evType == "error" || evType == "response.failed" || evType == "response.cancelled" ||
			ev["error"] != nil || response["error"] != nil || response["status"] == "failed" || response["status"] == "cancelled" {
			return errors.New("upstream Responses stream failed")
		}
		if t, _ := ev["type"].(string); t != "" {
			evType = t
		}
		switch evType {
		case "error", "response.failed", "response.cancelled":
			return errors.New("upstream Responses stream failed")
		case "response.created":
			if r, ok := ev["response"].(map[string]any); ok {
				if id, _ := r["id"].(string); id != "" {
					chatID = id
				}
				if m, _ := r["model"].(string); m != "" {
					modelName = m
				}
			}
		case "response.output_text.delta":
			deltaText, _ := ev["delta"].(string)
			delta := map[string]any{"content": deltaText}
			if !roleSent {
				delta["role"] = "assistant"
				roleSent = true
			}
			return writeChunk(map[string]any{
				"id": chatID, "object": "chat.completion.chunk", "created": created, "model": modelName,
				"choices": []map[string]any{{"index": 0, "delta": delta, "finish_reason": nil}},
			})
		case "response.output_item.added":
			item, _ := ev["item"].(map[string]any)
			if item != nil && item["type"] == "function_call" {
				sawTool = true
				itemID, _ := item["id"].(string)
				callID, _ := item["call_id"].(string)
				if callID == "" {
					callID = itemID
				}
				name, _ := item["name"].(string)
				idx := nextToolIdx
				nextToolIdx++
				if itemID != "" {
					toolIdxByItem[itemID] = idx
				}
				delta := map[string]any{
					"tool_calls": []map[string]any{
						{
							"index": idx,
							"id":    callID,
							"type":  "function",
							"function": map[string]any{
								"name":      name,
								"arguments": "",
							},
						},
					},
				}
				if !roleSent {
					delta["role"] = "assistant"
					roleSent = true
				}
				return writeChunk(map[string]any{
					"id": chatID, "object": "chat.completion.chunk", "created": created, "model": modelName,
					"choices": []map[string]any{{"index": 0, "delta": delta, "finish_reason": nil}},
				})
			}
		case "response.function_call_arguments.delta":
			itemID, _ := ev["item_id"].(string)
			deltaArgs, _ := ev["delta"].(string)
			idx, ok := toolIdxByItem[itemID]
			if !ok {
				idx = nextToolIdx
				nextToolIdx++
				if itemID != "" {
					toolIdxByItem[itemID] = idx
				}
			}
			sawTool = true
			return writeChunk(map[string]any{
				"id": chatID, "object": "chat.completion.chunk", "created": created, "model": modelName,
				"choices": []map[string]any{
					{
						"index": 0,
						"delta": map[string]any{
							"tool_calls": []map[string]any{
								{"index": idx, "function": map[string]any{"arguments": deltaArgs}},
							},
						},
						"finish_reason": nil,
					},
				},
			})
		case "response.completed", "response.incomplete":
			terminal = true
			if evType == "response.incomplete" || response["status"] == "incomplete" {
				finishReason = "length"
				if details, _ := response["incomplete_details"].(map[string]any); details["reason"] == "content_filter" {
					finishReason = "content_filter"
				}
			} else if sawTool {
				finishReason = "tool_calls"
			}
			chunk := map[string]any{
				"id": chatID, "object": "chat.completion.chunk", "created": created, "model": modelName,
				"choices": []map[string]any{{"index": 0, "delta": map[string]any{}, "finish_reason": finishReason}},
			}
			if r, ok := ev["response"].(map[string]any); ok {
				if u, ok := r["usage"].(map[string]any); ok {
					chunk["usage"] = map[string]any{
						"prompt_tokens":     u["input_tokens"],
						"completion_tokens": u["output_tokens"],
						"total_tokens":      u["total_tokens"],
					}
				}
			}
			return writeChunk(chunk)
		}
		return nil
	}

	for !terminal {
		raw, err := sc.next()
		if errors.Is(err, io.EOF) {
			return io.ErrUnexpectedEOF
		}
		if err != nil {
			return err
		}
		if err := processEvent(raw, sc.event); err != nil {
			return err
		}
	}
	if _, err := io.WriteString(w, "data: [DONE]\n\n"); err != nil {
		return err
	}
	return ctrl.Flush()
}

// The producer owns the upstream reader (and its usage meter) until it exits.
// A downstream disconnect must interrupt both a blocked pipe write and a
// pending upstream read, including when the consumer panics.
func viaResponsesChat(source io.Reader, closeSource func(), model string, consume func(io.Reader) error) (err error) {
	pr, pw := io.Pipe()
	done := make(chan error, 1)
	go func() {
		producerErr := streamResponsesToChat(&pipeSSEWriter{header: make(http.Header), pw: pw}, source, model, nil)
		_ = pw.CloseWithError(producerErr)
		done <- producerErr
	}()
	defer func() {
		_ = pr.Close()
		closeSource()
		if producerErr := <-done; err == nil {
			err = producerErr
		}
	}()
	return consume(pr)
}
