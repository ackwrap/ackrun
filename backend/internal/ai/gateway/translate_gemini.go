//go:build with_ai

package gateway

// Google Gemini generateContent / streamGenerateContent translation adapted
// from yetone/magpie internal/gateway/gemini.go at commit
// f1ba51c1bd1151756d1f9b7c79ba2ed0ed2c4335 (MIT, see AI-Gateway-LICENSE.txt).

import (
	"crypto/rand"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"strings"
)

type geminiPart struct {
	Text       string `json:"text,omitempty"`
	Thought    bool   `json:"thought,omitempty"`
	InlineData *struct {
		MimeType string `json:"mimeType"`
		Data     string `json:"data"`
	} `json:"inlineData,omitempty"`
	FileData *struct {
		MimeType string `json:"mimeType"`
		FileURI  string `json:"fileUri"`
	} `json:"fileData,omitempty"`
	FunctionCall *struct {
		ID   string          `json:"id,omitempty"`
		Name string          `json:"name"`
		Args json.RawMessage `json:"args,omitempty"`
	} `json:"functionCall,omitempty"`
	FunctionResponse *struct {
		ID       string          `json:"id,omitempty"`
		Name     string          `json:"name"`
		Response json.RawMessage `json:"response,omitempty"`
	} `json:"functionResponse,omitempty"`
}

type geminiContent struct {
	Role  string       `json:"role,omitempty"`
	Parts []geminiPart `json:"parts"`
}

type geminiRequest struct {
	Contents          []geminiContent `json:"contents"`
	SystemInstruction *geminiContent  `json:"systemInstruction,omitempty"`
	Tools             []struct {
		FunctionDeclarations []struct {
			Name                 string          `json:"name"`
			Description          string          `json:"description,omitempty"`
			Parameters           json.RawMessage `json:"parameters,omitempty"`
			ParametersJSONSchema json.RawMessage `json:"parametersJsonSchema,omitempty"`
		} `json:"functionDeclarations,omitempty"`
	} `json:"tools,omitempty"`
	ToolConfig *struct {
		FunctionCallingConfig *struct {
			Mode                 string   `json:"mode"`
			AllowedFunctionNames []string `json:"allowedFunctionNames,omitempty"`
		} `json:"functionCallingConfig,omitempty"`
	} `json:"toolConfig,omitempty"`
	GenerationConfig *struct {
		MaxOutputTokens int      `json:"maxOutputTokens,omitempty"`
		Temperature     *float64 `json:"temperature,omitempty"`
		TopP            *float64 `json:"topP,omitempty"`
		StopSequences   []string `json:"stopSequences,omitempty"`
	} `json:"generationConfig,omitempty"`
}

type geminiUsageMetadata struct {
	PromptTokenCount        int64 `json:"promptTokenCount"`
	CandidatesTokenCount    int64 `json:"candidatesTokenCount"`
	TotalTokenCount         int64 `json:"totalTokenCount"`
	CachedContentTokenCount int64 `json:"cachedContentTokenCount"`
	ThoughtsTokenCount      int64 `json:"thoughtsTokenCount"`
}

type geminiResponse struct {
	Candidates []struct {
		Content      geminiContent `json:"content"`
		FinishReason string        `json:"finishReason"`
	} `json:"candidates"`
	UsageMetadata *geminiUsageMetadata `json:"usageMetadata,omitempty"`
	ModelVersion  string               `json:"modelVersion,omitempty"`
}

// parseGeminiAction parses /v1beta/models/{model}:{action} paths.
func parseGeminiAction(path string) (modelID, action string, ok bool) {
	rest, found := strings.CutPrefix(path, "/v1beta/models/")
	if !found {
		return "", "", false
	}
	colon := strings.LastIndexByte(rest, ':')
	if colon <= 0 || colon >= len(rest)-1 {
		return "", "", false
	}
	modelID = strings.TrimPrefix(rest[:colon], "models/")
	action = rest[colon+1:]
	if modelID == "" || (action != "generateContent" && action != "streamGenerateContent") {
		return "", "", false
	}
	return modelID, action, true
}

func translateGeminiToChatRequest(raw []byte, pathModel string, stream bool, overrideModel string) ([]byte, bool, string, error) {
	var req geminiRequest
	if err := json.Unmarshal(raw, &req); err != nil {
		return nil, false, "", err
	}
	modelName := strings.TrimSpace(pathModel)
	if overrideModel != "" {
		modelName = overrideModel
	}
	if modelName == "" {
		return nil, false, "", errors.New("missing model")
	}

	var outMsgs []map[string]any
	if req.SystemInstruction != nil {
		var sys []string
		for _, p := range req.SystemInstruction.Parts {
			if p.Text != "" {
				sys = append(sys, p.Text)
			}
		}
		if len(sys) > 0 {
			outMsgs = append(outMsgs, map[string]any{"role": "system", "content": strings.Join(sys, "\n")})
		}
	}

	for _, c := range req.Contents {
		role := c.Role
		if role == "model" {
			role = "assistant"
		} else if role == "" {
			role = "user"
		}
		if role == "assistant" {
			var textParts []string
			var toolCalls []map[string]any
			for _, p := range c.Parts {
				if p.Thought {
					continue
				}
				if p.Text != "" {
					textParts = append(textParts, p.Text)
				}
				if p.FunctionCall != nil {
					callID := p.FunctionCall.ID
					if callID == "" {
						callID = "call_" + rand.Text()
					}
					args := "{}"
					if len(p.FunctionCall.Args) > 0 && string(p.FunctionCall.Args) != "null" {
						args = string(p.FunctionCall.Args)
					}
					toolCalls = append(toolCalls, map[string]any{
						"id":   callID,
						"type": "function",
						"function": map[string]any{
							"name":      p.FunctionCall.Name,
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
			outMsgs = append(outMsgs, entry)
			continue
		}

		// User turn: split functionResponse into OpenAI tool messages first.
		var parts []map[string]any
		var plain []string
		hasImg := false
		for _, p := range c.Parts {
			if p.FunctionResponse != nil {
				callID := p.FunctionResponse.ID
				if callID == "" {
					callID = p.FunctionResponse.Name
				}
				outMsgs = append(outMsgs, map[string]any{
					"role":         "tool",
					"tool_call_id": callID,
					"content":      string(p.FunctionResponse.Response),
				})
				continue
			}
			if p.Text != "" {
				plain = append(plain, p.Text)
				parts = append(parts, map[string]any{"type": "text", "text": p.Text})
			}
			if p.InlineData != nil && p.InlineData.Data != "" {
				hasImg = true
				mime := p.InlineData.MimeType
				if mime == "" {
					mime = "image/png"
				}
				parts = append(parts, map[string]any{
					"type":      "image_url",
					"image_url": map[string]any{"url": "data:" + mime + ";base64," + p.InlineData.Data},
				})
			} else if p.FileData != nil && p.FileData.FileURI != "" {
				hasImg = true
				parts = append(parts, map[string]any{
					"type":      "image_url",
					"image_url": map[string]any{"url": p.FileData.FileURI},
				})
			}
		}
		if len(parts) > 0 {
			if !hasImg {
				outMsgs = append(outMsgs, map[string]any{"role": "user", "content": strings.Join(plain, "\n")})
			} else {
				outMsgs = append(outMsgs, map[string]any{"role": "user", "content": parts})
			}
		}
	}

	payload := map[string]any{
		"model":    modelName,
		"messages": outMsgs,
	}
	if req.GenerationConfig != nil {
		if req.GenerationConfig.MaxOutputTokens > 0 {
			payload["max_tokens"] = req.GenerationConfig.MaxOutputTokens
		}
		if req.GenerationConfig.Temperature != nil {
			payload["temperature"] = *req.GenerationConfig.Temperature
		}
		if req.GenerationConfig.TopP != nil {
			payload["top_p"] = *req.GenerationConfig.TopP
		}
		if len(req.GenerationConfig.StopSequences) > 0 {
			payload["stop"] = req.GenerationConfig.StopSequences
		}
	}
	var tools []map[string]any
	for _, tg := range req.Tools {
		for _, fn := range tg.FunctionDeclarations {
			if strings.TrimSpace(fn.Name) == "" {
				continue
			}
			def := map[string]any{"name": fn.Name}
			if fn.Description != "" {
				def["description"] = fn.Description
			}
			paramsRaw := fn.Parameters
			if len(paramsRaw) == 0 {
				paramsRaw = fn.ParametersJSONSchema
			}
			if len(paramsRaw) > 0 {
				var schema any
				if json.Unmarshal(paramsRaw, &schema) == nil {
					def["parameters"] = schema
				}
			}
			tools = append(tools, map[string]any{"type": "function", "function": def})
		}
	}
	if len(tools) > 0 {
		payload["tools"] = tools
	}
	if req.ToolConfig != nil && req.ToolConfig.FunctionCallingConfig != nil {
		switch strings.ToUpper(req.ToolConfig.FunctionCallingConfig.Mode) {
		case "AUTO":
			payload["tool_choice"] = "auto"
		case "NONE":
			payload["tool_choice"] = "none"
		case "ANY":
			if len(req.ToolConfig.FunctionCallingConfig.AllowedFunctionNames) == 1 {
				payload["tool_choice"] = map[string]any{
					"type":     "function",
					"function": map[string]any{"name": req.ToolConfig.FunctionCallingConfig.AllowedFunctionNames[0]},
				}
			} else {
				payload["tool_choice"] = "required"
			}
		}
	}
	if stream {
		payload["stream"] = true
		payload["stream_options"] = map[string]any{"include_usage": true}
	}

	out, err := json.Marshal(payload)
	return out, stream, modelName, err
}

func translateChatToGeminiRequest(raw []byte, overrideModel string) ([]byte, bool, string, error) {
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

	var sysParts []geminiPart
	var contents []geminiContent
	callNames := make(map[string]string)

	for _, msg := range req.Messages {
		switch msg.Role {
		case "system", "developer":
			if txt := extractOpenAIMsgText(msg.Content); txt != "" {
				sysParts = append(sysParts, geminiPart{Text: txt})
			}
		case "user":
			parts, err := openAIUserContentToGeminiParts(msg.Content)
			if err != nil {
				return nil, false, "", err
			}
			if len(parts) > 0 {
				contents = append(contents, geminiContent{Role: "user", Parts: parts})
			}
		case "assistant":
			var parts []geminiPart
			if txt := extractOpenAIMsgText(msg.Content); txt != "" {
				parts = append(parts, geminiPart{Text: txt})
			}
			for _, tc := range msg.ToolCalls {
				if tc.ID != "" && tc.Function.Name != "" {
					callNames[tc.ID] = tc.Function.Name
				}
				argsRaw, _ := json.Marshal(parseToolJSONInput(tc.Function.Arguments))
				parts = append(parts, geminiPart{
					FunctionCall: &struct {
						ID   string          `json:"id,omitempty"`
						Name string          `json:"name"`
						Args json.RawMessage `json:"args,omitempty"`
					}{
						ID:   tc.ID,
						Name: tc.Function.Name,
						Args: argsRaw,
					},
				})
			}
			if len(parts) > 0 {
				contents = append(contents, geminiContent{Role: "model", Parts: parts})
			}
		case "tool":
			name := callNames[msg.ToolCallID]
			if name == "" {
				name = msg.ToolCallID
			}
			respObj, _ := json.Marshal(map[string]any{"output": extractOpenAIMsgText(msg.Content)})
			part := geminiPart{
				FunctionResponse: &struct {
					ID       string          `json:"id,omitempty"`
					Name     string          `json:"name"`
					Response json.RawMessage `json:"response,omitempty"`
				}{
					ID:       msg.ToolCallID,
					Name:     name,
					Response: respObj,
				},
			}
			if n := len(contents); n > 0 && contents[n-1].Role == "user" {
				contents[n-1].Parts = append(contents[n-1].Parts, part)
			} else {
				contents = append(contents, geminiContent{Role: "user", Parts: []geminiPart{part}})
			}
		}
	}

	payload := map[string]any{"contents": contents}
	if len(sysParts) > 0 {
		payload["systemInstruction"] = map[string]any{"parts": sysParts}
	}
	genCfg := map[string]any{}
	if req.MaxTokens > 0 {
		genCfg["maxOutputTokens"] = req.MaxTokens
	} else if req.MaxCompletionTokens > 0 {
		genCfg["maxOutputTokens"] = req.MaxCompletionTokens
	}
	if req.Temperature != nil {
		genCfg["temperature"] = *req.Temperature
	}
	if req.TopP != nil {
		genCfg["topP"] = *req.TopP
	}
	if stops := extractOpenAIStop(req.Stop); len(stops) > 0 {
		genCfg["stopSequences"] = stops
	}
	if len(genCfg) > 0 {
		payload["generationConfig"] = genCfg
	}
	if len(req.Tools) > 0 {
		var decls []map[string]any
		for _, t := range req.Tools {
			if t.Type != "function" || strings.TrimSpace(t.Function.Name) == "" {
				continue
			}
			d := map[string]any{"name": t.Function.Name}
			if t.Function.Description != "" {
				d["description"] = t.Function.Description
			}
			if len(t.Function.Parameters) > 0 {
				var schema any
				if json.Unmarshal(t.Function.Parameters, &schema) == nil {
					d["parameters"] = schema
				}
			}
			decls = append(decls, d)
		}
		if len(decls) > 0 {
			payload["tools"] = []map[string]any{{"functionDeclarations": decls}}
		}
	}

	out, err := json.Marshal(payload)
	return out, req.Stream, modelName, err
}

func openAIUserContentToGeminiParts(raw json.RawMessage) ([]geminiPart, error) {
	if len(raw) == 0 || string(raw) == "null" {
		return nil, nil
	}
	var plain string
	if json.Unmarshal(raw, &plain) == nil {
		return []geminiPart{{Text: plain}}, nil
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
	var out []geminiPart
	for _, p := range parts {
		switch p.Type {
		case "text":
			if p.Text != "" {
				out = append(out, geminiPart{Text: p.Text})
			}
		case "image_url":
			if p.ImageURL == nil || p.ImageURL.URL == "" {
				continue
			}
			url := p.ImageURL.URL
			if strings.HasPrefix(url, "data:") {
				if comma := strings.IndexByte(url, ','); comma > 5 {
					media := strings.TrimSuffix(url[5:comma], ";base64")
					if media == "" {
						media = "image/png"
					}
					out = append(out, geminiPart{
						InlineData: &struct {
							MimeType string `json:"mimeType"`
							Data     string `json:"data"`
						}{MimeType: media, Data: url[comma+1:]},
					})
					continue
				}
			}
			out = append(out, geminiPart{
				FileData: &struct {
					MimeType string `json:"mimeType"`
					FileURI  string `json:"fileUri"`
				}{MimeType: "image/png", FileURI: url},
			})
		}
	}
	return out, nil
}

func geminiUsageToStats(u *geminiUsageMetadata) usageStats {
	if u == nil {
		return usageStats{}
	}
	outTok := u.CandidatesTokenCount + u.ThoughtsTokenCount
	return usageStats{
		input:     u.PromptTokenCount,
		output:    outTok,
		cacheRead: u.CachedContentTokenCount,
		reported:  true,
	}
}

func mapGeminiFinishToChat(reason string, hasTools bool) string {
	if hasTools {
		return "tool_calls"
	}
	switch strings.ToUpper(reason) {
	case "MAX_TOKENS":
		return "length"
	case "SAFETY", "RECITATION", "BLOCKLIST":
		return "content_filter"
	default:
		return "stop"
	}
}

func translateGeminiToChatResponse(raw []byte, fallbackModel string) ([]byte, usageStats, error) {
	var resp geminiResponse
	if err := json.Unmarshal(raw, &resp); err != nil {
		return nil, usageStats{}, err
	}
	modelName := resp.ModelVersion
	if modelName == "" {
		modelName = fallbackModel
	}
	var textParts, thinkParts []string
	var toolCalls []map[string]any
	finish := "stop"
	if len(resp.Candidates) > 0 {
		cand := resp.Candidates[0]
		for _, p := range cand.Content.Parts {
			if p.FunctionCall != nil {
				callID := p.FunctionCall.ID
				if callID == "" {
					callID = "call_" + rand.Text()
				}
				args := "{}"
				if len(p.FunctionCall.Args) > 0 && string(p.FunctionCall.Args) != "null" {
					args = string(p.FunctionCall.Args)
				}
				toolCalls = append(toolCalls, map[string]any{
					"id":   callID,
					"type": "function",
					"function": map[string]any{
						"name":      p.FunctionCall.Name,
						"arguments": args,
					},
				})
				continue
			}
			if p.Thought && p.Text != "" {
				thinkParts = append(thinkParts, p.Text)
			} else if p.Text != "" {
				textParts = append(textParts, p.Text)
			}
		}
		finish = mapGeminiFinishToChat(cand.FinishReason, len(toolCalls) > 0)
	}
	msg := map[string]any{"role": "assistant"}
	if len(textParts) > 0 {
		msg["content"] = strings.Join(textParts, "")
	} else if len(toolCalls) > 0 {
		msg["content"] = nil
	} else {
		msg["content"] = ""
	}
	if len(thinkParts) > 0 {
		msg["reasoning_content"] = strings.Join(thinkParts, "")
	}
	if len(toolCalls) > 0 {
		msg["tool_calls"] = toolCalls
	}
	stats := geminiUsageToStats(resp.UsageMetadata)
	out, err := json.Marshal(map[string]any{
		"id":     "chatcmpl-" + rand.Text(),
		"object": "chat.completion",
		"model":  modelName,
		"choices": []map[string]any{{
			"index":         0,
			"message":       msg,
			"finish_reason": finish,
		}},
		"usage": map[string]any{
			"prompt_tokens":     stats.input,
			"completion_tokens": stats.output,
			"total_tokens":      stats.input + stats.output,
		},
	})
	return out, stats, err
}

func translateChatToGeminiResponse(raw []byte, fallbackModel string) ([]byte, usageStats, error) {
	var resp chatCompletionResp
	if err := json.Unmarshal(raw, &resp); err != nil {
		return nil, usageStats{}, err
	}
	modelName := resp.Model
	if modelName == "" {
		modelName = fallbackModel
	}
	var parts []geminiPart
	finish := "STOP"
	if len(resp.Choices) > 0 {
		ch := resp.Choices[0]
		if th := ch.Message.reasoningText(); th != "" {
			parts = append(parts, geminiPart{Text: th, Thought: true})
		}
		if ch.Message.Content != nil && *ch.Message.Content != "" {
			parts = append(parts, geminiPart{Text: *ch.Message.Content})
		}
		for _, tc := range ch.Message.ToolCalls {
			argsRaw, _ := json.Marshal(parseToolJSONInput(tc.Function.Arguments))
			parts = append(parts, geminiPart{
				FunctionCall: &struct {
					ID   string          `json:"id,omitempty"`
					Name string          `json:"name"`
					Args json.RawMessage `json:"args,omitempty"`
				}{ID: tc.ID, Name: tc.Function.Name, Args: argsRaw},
			})
		}
		if ch.FinishReason == "length" {
			finish = "MAX_TOKENS"
		}
	}
	var stats usageStats
	if resp.Usage != nil {
		stats = usageStats{
			input:     resp.Usage.PromptTokens,
			output:    resp.Usage.CompletionTokens,
			cacheRead: resp.Usage.cachedTokens(),
			reported:  true,
		}
	}
	out, err := json.Marshal(map[string]any{
		"modelVersion": modelName,
		"candidates": []map[string]any{{
			"content":      map[string]any{"role": "model", "parts": parts},
			"finishReason": finish,
		}},
		"usageMetadata": map[string]any{
			"promptTokenCount":        stats.input,
			"candidatesTokenCount":    stats.output,
			"totalTokenCount":         stats.input + stats.output,
			"cachedContentTokenCount": stats.cacheRead,
		},
	})
	return out, stats, err
}

func streamGeminiToChat(w http.ResponseWriter, body io.Reader, fallbackModel string, onFirstByte func()) (usageStats, error) {
	scanner := newSSEReader(body)
	var (
		started    bool
		chatID     = "chatcmpl-" + rand.Text()
		modelName  = fallbackModel
		stats      usageStats
		finish     string
		toolIndex  int
		hasToolUse bool
	)
	send := func(delta map[string]any, finishReason any, usage any) error {
		if !started {
			started = true
			if onFirstByte != nil {
				onFirstByte()
			}
		}
		chunk := map[string]any{"id": chatID, "object": "chat.completion.chunk", "model": modelName}
		if delta != nil || finishReason != nil {
			if delta == nil {
				delta = map[string]any{}
			}
			chunk["choices"] = []map[string]any{{"index": 0, "delta": delta, "finish_reason": finishReason}}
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
			return stats, err
		}
		var chunk geminiResponse
		if json.Unmarshal(data, &chunk) != nil {
			continue
		}
		if chunk.ModelVersion != "" {
			modelName = chunk.ModelVersion
		}
		if chunk.UsageMetadata != nil {
			s := geminiUsageToStats(chunk.UsageMetadata)
			stats.reported = true
			stats.input = max(stats.input, s.input)
			stats.output = max(stats.output, s.output)
			stats.cacheRead = max(stats.cacheRead, s.cacheRead)
		}
		if len(chunk.Candidates) == 0 {
			continue
		}
		cand := chunk.Candidates[0]
		for _, p := range cand.Content.Parts {
			if p.FunctionCall != nil {
				hasToolUse = true
				callID := p.FunctionCall.ID
				if callID == "" {
					callID = "call_" + rand.Text()
				}
				args := "{}"
				if len(p.FunctionCall.Args) > 0 && string(p.FunctionCall.Args) != "null" {
					args = string(p.FunctionCall.Args)
				}
				if err := send(map[string]any{
					"tool_calls": []map[string]any{{
						"index": toolIndex,
						"id":    callID,
						"type":  "function",
						"function": map[string]any{
							"name":      p.FunctionCall.Name,
							"arguments": args,
						},
					}},
				}, nil, nil); err != nil {
					return stats, err
				}
				toolIndex++
			} else if p.Thought && p.Text != "" {
				if err := send(map[string]any{"reasoning_content": p.Text}, nil, nil); err != nil {
					return stats, err
				}
			} else if p.Text != "" {
				if err := send(map[string]any{"content": p.Text}, nil, nil); err != nil {
					return stats, err
				}
			}
		}
		if cand.FinishReason != "" {
			finish = mapGeminiFinishToChat(cand.FinishReason, hasToolUse)
		}
	}
	if finish == "" {
		finish = mapGeminiFinishToChat("", hasToolUse)
	}
	if err := send(map[string]any{}, finish, nil); err != nil {
		return stats, err
	}
	if stats.reported {
		if err := send(nil, nil, map[string]any{
			"prompt_tokens":     stats.input,
			"completion_tokens": stats.output,
			"total_tokens":      stats.input + stats.output,
		}); err != nil {
			return stats, err
		}
	}
	if _, err := w.Write([]byte("data: [DONE]\n\n")); err != nil {
		return stats, err
	}
	return stats, http.NewResponseController(w).Flush()
}

func streamChatToGemini(w http.ResponseWriter, body io.Reader, fallbackModel string, onFirstByte func()) (usageStats, error) {
	scanner := newSSEReader(body)
	var (
		started   bool
		modelName = fallbackModel
		stats     usageStats
		finish    = "STOP"
	)
	type accTool struct {
		id, name string
		args     strings.Builder
	}
	tools := make(map[int]*accTool)
	emitChunk := func(parts []geminiPart, finishReason string, includeUsage bool) error {
		if !started {
			started = true
			if onFirstByte != nil {
				onFirstByte()
			}
		}
		cand := map[string]any{"content": map[string]any{"role": "model", "parts": parts}}
		if finishReason != "" {
			cand["finishReason"] = finishReason
		}
		payload := map[string]any{
			"modelVersion": modelName,
			"candidates":   []map[string]any{cand},
		}
		if includeUsage && stats.reported {
			payload["usageMetadata"] = map[string]any{
				"promptTokenCount":        stats.input,
				"candidatesTokenCount":    stats.output,
				"totalTokenCount":         stats.input + stats.output,
				"cachedContentTokenCount": stats.cacheRead,
			}
		}
		return writeSSEEvent(w, "", payload)
	}
	for {
		data, err := scanner.next()
		if errors.Is(err, io.EOF) {
			break
		}
		if err != nil {
			return stats, err
		}
		var chunk chatStreamChunk
		if json.Unmarshal(data, &chunk) != nil {
			continue
		}
		if chunk.Model != "" {
			modelName = chunk.Model
		}
		if chunk.Usage != nil {
			stats.reported = true
			stats.input = max(stats.input, chunk.Usage.PromptTokens)
			stats.output = max(stats.output, chunk.Usage.CompletionTokens)
			stats.cacheRead = max(stats.cacheRead, chunk.Usage.cachedTokens())
		}
		if len(chunk.Choices) == 0 {
			continue
		}
		ch := chunk.Choices[0]
		if ch.FinishReason == "length" {
			finish = "MAX_TOKENS"
		}
		var parts []geminiPart
		if th := ch.Delta.reasoningText(); th != "" {
			parts = append(parts, geminiPart{Text: th, Thought: true})
		}
		if ch.Delta.Content != nil && *ch.Delta.Content != "" {
			parts = append(parts, geminiPart{Text: *ch.Delta.Content})
		}
		if len(parts) > 0 {
			if err := emitChunk(parts, "", false); err != nil {
				return stats, err
			}
		}
		for _, tc := range ch.Delta.ToolCalls {
			idx := 0
			if tc.Index != nil {
				idx = *tc.Index
			}
			st := tools[idx]
			if st == nil {
				st = &accTool{}
				tools[idx] = st
			}
			if tc.ID != "" {
				st.id = tc.ID
			}
			if tc.Function.Name != "" {
				st.name = tc.Function.Name
			}
			if tc.Function.Arguments != "" {
				st.args.WriteString(tc.Function.Arguments)
			}
		}
	}
	var finalParts []geminiPart
	for idx := 0; idx < len(tools)+8; idx++ {
		st := tools[idx]
		if st == nil {
			continue
		}
		argsRaw, _ := json.Marshal(parseToolJSONInput(st.args.String()))
		finalParts = append(finalParts, geminiPart{
			FunctionCall: &struct {
				ID   string          `json:"id,omitempty"`
				Name string          `json:"name"`
				Args json.RawMessage `json:"args,omitempty"`
			}{ID: st.id, Name: st.name, Args: argsRaw},
		})
	}
	if err := emitChunk(finalParts, finish, true); err != nil {
		return stats, err
	}
	return stats, nil
}

type pipeSSEWriter struct {
	header http.Header
	pw     *io.PipeWriter
}

func (p *pipeSSEWriter) Header() http.Header         { return p.header }
func (p *pipeSSEWriter) WriteHeader(int)             {}
func (p *pipeSSEWriter) Flush()                      {}
func (p *pipeSSEWriter) Write(b []byte) (int, error) { return p.pw.Write(b) }

func streamMessagesToGemini(w http.ResponseWriter, body io.Reader, fallbackModel string, onFirstByte func()) (usageStats, error) {
	pr, pw := io.Pipe()
	var (
		srcErr error
		done   = make(chan struct{})
	)
	go func() {
		defer close(done)
		_, _, _, srcErr = streamMessagesToChat(&pipeSSEWriter{header: make(http.Header), pw: pw}, body, fallbackModel, nil)
		_ = pw.CloseWithError(srcErr)
	}()
	stats, err := streamChatToGemini(w, pr, fallbackModel, onFirstByte)
	_ = pr.Close()
	<-done
	if err == nil && srcErr != nil {
		err = srcErr
	}
	return stats, err
}

func streamGeminiToResponses(w http.ResponseWriter, body io.Reader, fallbackModel string, onFirstByte func()) (usageStats, error) {
	pr, pw := io.Pipe()
	var (
		srcStats usageStats
		srcErr   error
		done     = make(chan struct{})
	)
	go func() {
		defer close(done)
		srcStats, srcErr = streamGeminiToChat(&pipeSSEWriter{header: make(http.Header), pw: pw}, body, fallbackModel, nil)
		_ = pw.CloseWithError(srcErr)
	}()
	in, out, met, err := streamChatToResponses(w, pr, fallbackModel, onFirstByte)
	_ = pr.Close()
	<-done
	if err == nil && srcErr != nil {
		err = srcErr
	}
	if srcStats.reported {
		return srcStats, err
	}
	return usageStats{input: in, output: out, reported: met}, err
}

func streamGeminiToMessages(w http.ResponseWriter, body io.Reader, fallbackModel string, onFirstByte func()) (usageStats, error) {
	pr, pw := io.Pipe()
	var (
		srcStats usageStats
		srcErr   error
		done     = make(chan struct{})
	)
	go func() {
		defer close(done)
		srcStats, srcErr = streamGeminiToChat(&pipeSSEWriter{header: make(http.Header), pw: pw}, body, fallbackModel, nil)
		_ = pw.CloseWithError(srcErr)
	}()
	in, out, met, err := streamChatToMessages(w, pr, fallbackModel, onFirstByte)
	_ = pr.Close()
	<-done
	if err == nil && srcErr != nil {
		err = srcErr
	}
	if srcStats.reported {
		return srcStats, err
	}
	return usageStats{input: in, output: out, reported: met}, err
}
