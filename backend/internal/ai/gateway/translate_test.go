//go:build with_ai

package gateway

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/ackwrap/ackrun/internal/model"
)

type errReader struct {
	prefix []byte
	sent   bool
}

func (e *errReader) Read(p []byte) (int, error) {
	if !e.sent {
		e.sent = true
		n := copy(p, e.prefix)
		return n, nil
	}
	return 0, errors.New("simulated upstream disconnect")
}

func TestTranslateMessagesToChatRequest(t *testing.T) {
	reqJSON := `{
		"model": "claude-sonnet-4-5",
		"system": [{"type":"text","text":"Be concise."},{"type":"text","text":"Follow rules."}],
		"max_tokens": 512,
		"temperature": 0.2,
		"stop_sequences": ["END"],
		"stream": true,
		"tools": [{
			"name": "get_weather",
			"description": "Lookup weather",
			"input_schema": {"type":"object","properties":{"city":{"type":"string"}}}
		}],
		"tool_choice": {"type": "any"},
		"messages": [
			{
				"role": "user",
				"content": [
					{"type": "text", "text": "Inspect this image"},
					{"type": "image", "source": {"type": "base64", "media_type": "image/png", "data": "iVBORw=="}}
				]
			},
			{
				"role": "assistant",
				"content": [
					{"type": "thinking", "thinking": "hidden"},
					{"type": "text", "text": "Checking weather"},
					{"type": "tool_use", "id": "toolu_1", "name": "get_weather", "input": {"city": "Tokyo"}},
					{"type": "tool_use", "id": "toolu_2", "name": "get_weather", "input": {"city": "Paris"}}
				]
			},
			{
				"role": "user",
				"content": [
					{"type": "tool_result", "tool_use_id": "toolu_1", "content": "Sunny 22C"},
					{"type": "tool_result", "tool_use_id": "toolu_2", "is_error": true, "content": [{"type":"text","text":"timeout"}]},
					{"type": "text", "text": "Summarize both"}
				]
			}
		]
	}`

	body, stream, modelName, err := translateMessagesToChatRequest([]byte(reqJSON), "gpt-override")
	if err != nil {
		t.Fatal(err)
	}
	if !stream || modelName != "gpt-override" {
		t.Fatalf("stream=%v model=%q", stream, modelName)
	}

	var out map[string]any
	if err := json.Unmarshal(body, &out); err != nil {
		t.Fatal(err)
	}
	if out["model"] != "gpt-override" || out["tool_choice"] != "required" {
		t.Fatalf("unexpected top-level fields: %v", out)
	}
	msgs := out["messages"].([]any)
	// system + user(image) + assistant(2 tool_calls) + tool(1) + tool(2) + user(text) = 6
	if len(msgs) != 6 {
		t.Fatalf("got %d messages want 6: %s", len(msgs), body)
	}
	sys := msgs[0].(map[string]any)
	if sys["role"] != "system" || !strings.Contains(sys["content"].(string), "Follow rules.") {
		t.Fatalf("unexpected system: %v", sys)
	}
	userImg := msgs[1].(map[string]any)["content"].([]any)
	imgPart := userImg[1].(map[string]any)["image_url"].(map[string]any)
	if imgPart["url"] != "data:image/png;base64,iVBORw==" {
		t.Fatalf("unexpected image_url: %v", imgPart)
	}
	asst := msgs[2].(map[string]any)
	tcs := asst["tool_calls"].([]any)
	if len(tcs) != 2 || tcs[0].(map[string]any)["id"] != "toolu_1" || tcs[1].(map[string]any)["id"] != "toolu_2" {
		t.Fatalf("unexpected tool_calls: %v", tcs)
	}
	tool2 := msgs[4].(map[string]any)
	if tool2["role"] != "tool" || tool2["tool_call_id"] != "toolu_2" || !strings.HasPrefix(tool2["content"].(string), "Error:") {
		t.Fatalf("unexpected error tool_result: %v", tool2)
	}
}

func TestStreamChatToMessagesParallelAndThinking(t *testing.T) {
	// Interleaved parallel tool deltas + reasoning + text + usage.
	sse := strings.Join([]string{
		`data: {"id":"chatcmpl-1","model":"gpt-5","choices":[{"index":0,"delta":{"reasoning_content":"step 1"}}]}`,
		``,
		`data: {"id":"chatcmpl-1","model":"gpt-5","choices":[{"index":0,"delta":{"content":"hello "}}]}`,
		``,
		`data: {"id":"chatcmpl-1","model":"gpt-5","choices":[{"index":0,"delta":{"content":"world"}}]}`,
		``,
		`data: {"id":"chatcmpl-1","model":"gpt-5","choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"call_a","type":"function","function":{"name":"read","arguments":"{\"p\":"}}]}}]}`,
		``,
		`data: {"id":"chatcmpl-1","model":"gpt-5","choices":[{"index":0,"delta":{"tool_calls":[{"index":1,"id":"call_b","type":"function","function":{"name":"stat","arguments":"{\"f\":\"x\"}"}}]}}]}`,
		``,
		`data: {"id":"chatcmpl-1","model":"gpt-5","choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"function":{"arguments":"\"a\"}"}}]}}]}`,
		``,
		`data: {"id":"chatcmpl-1","model":"gpt-5","choices":[{"index":0,"delta":{},"finish_reason":"tool_calls"}],"usage":{"prompt_tokens":15,"completion_tokens":23}}`,
		``,
		`data: [DONE]`,
		``,
	}, "\n")

	rec := httptest.NewRecorder()
	firstCalled := false
	inTok, outTok, metered, err := streamChatToMessages(rec, strings.NewReader(sse), "fallback", func() { firstCalled = true })
	if err != nil {
		t.Fatal(err)
	}
	if !firstCalled || !metered || inTok != 15 || outTok != 23 {
		t.Fatalf("usage mismatch: first=%v metered=%v in=%d out=%d", firstCalled, metered, inTok, outTok)
	}
	out := rec.Body.String()
	for _, want := range []string{
		"event: message_start",
		`"type":"thinking_delta"`,
		`"thinking":"step 1"`,
		`"type":"text_delta"`,
		`"text":"hello "`,
		`"id":"call_a"`,
		`"name":"read"`,
		`"partial_json":"{\"p\":"`,
		`"partial_json":"\"a\"}"`,
		`"id":"call_b"`,
		`"name":"stat"`,
		`"partial_json":"{\"f\":\"x\"}"`,
		`"stop_reason":"tool_use"`,
		"event: message_stop",
	} {
		if !strings.Contains(out, want) {
			t.Fatalf("missing %q in output:\n%s", want, out)
		}
	}
}

func TestTranslateResponsesToChatRequestAndStream(t *testing.T) {
	reqJSON := `{
		"model": "gpt-5-codex",
		"instructions": "System guide",
		"max_output_tokens": 256,
		"stream": true,
		"tools": [{"type":"function","name":"run_cmd","description":"Run shell","parameters":{"type":"object"}}],
		"tool_choice": {"type":"function","name":"run_cmd"},
		"input": [
			{"type":"message","role":"user","content":[{"type":"input_text","text":"See screenshot"},{"type":"input_image","image_url":"https://img.invalid/1.png"}]},
			{"type":"function_call","call_id":"call_9","name":"run_cmd","arguments":"{\"cmd\":\"ls\"}"},
			{"type":"function_call_output","call_id":"call_9","output":"README.md"}
		]
	}`

	body, stream, modelName, err := translateResponsesToChatRequest([]byte(reqJSON), "")
	if err != nil {
		t.Fatal(err)
	}
	if !stream || modelName != "gpt-5-codex" {
		t.Fatalf("stream=%v model=%q", stream, modelName)
	}
	var chatReq map[string]any
	if err := json.Unmarshal(body, &chatReq); err != nil {
		t.Fatal(err)
	}
	msgs := chatReq["messages"].([]any)
	if len(msgs) != 4 {
		t.Fatalf("want 4 messages got %d: %s", len(msgs), body)
	}
	if msgs[0].(map[string]any)["role"] != "system" || msgs[2].(map[string]any)["role"] != "assistant" || msgs[3].(map[string]any)["role"] != "tool" {
		t.Fatalf("unexpected roles: %s", body)
	}

	sse := strings.Join([]string{
		`data: {"id":"chatcmpl-2","model":"gpt-5-codex","choices":[{"index":0,"delta":{"reasoning":"plan"}}]}`,
		``,
		`data: {"id":"chatcmpl-2","model":"gpt-5-codex","choices":[{"index":0,"delta":{"content":"done"}}]}`,
		``,
		`data: {"id":"chatcmpl-2","model":"gpt-5-codex","choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"call_1","type":"function","function":{"name":"a","arguments":"{\"k\":"}}]}}]}`,
		``,
		`data: {"id":"chatcmpl-2","model":"gpt-5-codex","choices":[{"index":0,"delta":{"tool_calls":[{"index":1,"id":"call_2","type":"function","function":{"name":"b","arguments":"{}"}}]}}]}`,
		``,
		`data: {"id":"chatcmpl-2","model":"gpt-5-codex","choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"function":{"arguments":"1}"}}]}}]}`,
		``,
		`data: {"id":"chatcmpl-2","model":"gpt-5-codex","choices":[{"index":0,"delta":{},"finish_reason":"length"}],"usage":{"prompt_tokens":30,"completion_tokens":12}}`,
		``,
		`data: [DONE]`,
		``,
	}, "\n")

	rec := httptest.NewRecorder()
	inTok, outTok, metered, err := streamChatToResponses(rec, strings.NewReader(sse), "gpt-5-codex", nil)
	if err != nil {
		t.Fatal(err)
	}
	if !metered || inTok != 30 || outTok != 12 {
		t.Fatalf("usage mismatch: %v %d %d", metered, inTok, outTok)
	}
	out := rec.Body.String()
	for _, want := range []string{
		"event: response.created",
		"event: response.reasoning_summary_text.delta",
		"event: response.output_text.delta",
		"event: response.function_call_arguments.delta",
		`"call_id":"call_1"`,
		`"call_id":"call_2"`,
		`"arguments":"{\"k\":1}"`,
		"event: response.incomplete",
		`"reason":"max_output_tokens"`,
	} {
		if !strings.Contains(out, want) {
			t.Fatalf("missing %q in responses SSE:\n%s", want, out)
		}
	}
}

func TestStreamInterruptDoesNotEmitStopEvent(t *testing.T) {
	chunk := []byte("data: {\"id\":\"c1\",\"model\":\"m\",\"choices\":[{\"index\":0,\"delta\":{\"content\":\"partial\"}}]}\n\n")
	recMsg := httptest.NewRecorder()
	if _, _, _, err := streamChatToMessages(recMsg, &errReader{prefix: chunk}, "m", nil); err == nil {
		t.Fatal("expected stream error for messages")
	}
	if strings.Contains(recMsg.Body.String(), "event: message_stop") {
		t.Fatal("must not emit message_stop on interrupted stream")
	}

	recResp := httptest.NewRecorder()
	if _, _, _, err := streamChatToResponses(recResp, &errReader{prefix: chunk}, "m", nil); err == nil {
		t.Fatal("expected stream error for responses")
	}
	if strings.Contains(recResp.Body.String(), "event: response.completed") {
		t.Fatal("must not emit response.completed on interrupted stream")
	}
}

func TestForwardCrossProtocolMessagesAndResponsesFallback(t *testing.T) {
	var paths []string
	var records []model.AIRequest
	s := &Server{
		lifetime: context.Background(),
		record:   func(r model.AIRequest) { records = append(records, r) },
	}
	s.client.Transport = scriptedTransport(func(r *http.Request) (*http.Response, error) {
		paths = append(paths, r.URL.Path)
		defer r.Body.Close()
		if r.URL.Path == "/v1/responses" {
			return &http.Response{
				StatusCode: 404,
				Header:     make(http.Header),
				Body:       io.NopCloser(strings.NewReader("not implemented")),
			}, nil
		}
		if r.URL.Path == "/v1/chat/completions" {
			h := make(http.Header)
			h.Set("Content-Type", "application/json")
			respBody := `{"id":"chat-99","model":"m1","choices":[{"index":0,"message":{"role":"assistant","content":"ok","tool_calls":[{"id":"call_x","type":"function","function":{"name":"ping","arguments":"{\"n\":1}"}}]},"finish_reason":"tool_calls"}],"usage":{"prompt_tokens":10,"completion_tokens":4}}`
			return &http.Response{
				StatusCode: 200,
				Header:     h,
				Body:       io.NopCloser(bytes.NewBufferString(respBody)),
			}, nil
		}
		t.Fatalf("unexpected path %s", r.URL.Path)
		return nil, nil
	})
	plan := &Plan{Entries: []Entry{{
		Provider: model.AIProvider{Name: "OpenAI-Compat", Protocol: "openai", BaseURL: "https://compat.invalid/v1", InputPrice: 1, OutputPrice: 2},
		Key:      "k",
	}}}

	// 1. Messages -> Chat on OpenAI provider.
	w1 := httptest.NewRecorder()
	s.forward(w1, httptest.NewRequest("POST", "/v1/messages", strings.NewReader(`{"model":"m1","messages":[{"role":"user","content":"hi"}]}`)), plan, false)
	if w1.Code != 200 {
		t.Fatalf("messages got %d: %s", w1.Code, w1.Body.String())
	}
	var msgResp map[string]any
	if err := json.Unmarshal(w1.Body.Bytes(), &msgResp); err != nil {
		t.Fatal(err)
	}
	if msgResp["type"] != "message" || msgResp["stop_reason"] != "tool_use" {
		t.Fatalf("unexpected anthropic response: %s", w1.Body.String())
	}

	// 2. Responses -> Chat fallback when /v1/responses returns 404.
	w2 := httptest.NewRecorder()
	s.forward(w2, httptest.NewRequest("POST", "/v1/responses", strings.NewReader(`{"model":"m1","input":"hi"}`)), plan, false)
	if w2.Code != 200 {
		t.Fatalf("responses fallback got %d: %s", w2.Code, w2.Body.String())
	}
	var rResp map[string]any
	if err := json.Unmarshal(w2.Body.Bytes(), &rResp); err != nil {
		t.Fatal(err)
	}
	if rResp["object"] != "response" || rResp["status"] != "completed" {
		t.Fatalf("unexpected responses payload: %s", w2.Body.String())
	}
	if len(paths) != 3 || paths[0] != "/v1/chat/completions" || paths[1] != "/v1/responses" || paths[2] != "/v1/chat/completions" {
		t.Fatalf("unexpected upstream paths: %v", paths)
	}
	if len(records) != 2 || !records[0].Metered || !records[1].Metered || records[0].Input != 10 || records[1].Output != 4 {
		t.Fatalf("unexpected usage records: %+v", records)
	}
}

func TestTranslateChatAndResponsesToMessagesRequest(t *testing.T) {
	chatReq := `{
		"model": "claude-sonnet-4-5",
		"stream": true,
		"stop": ["HALT"],
		"tools": [{"type":"function","function":{"name":"lookup","description":"find","parameters":{"type":"object"}}}],
		"tool_choice": {"type":"function","function":{"name":"lookup"}},
		"messages": [
			{"role": "system", "content": "Rule A"},
			{"role": "user", "content": [
				{"type":"text","text":"Check pic"},
				{"type":"image_url","image_url":{"url":"data:image/jpeg;base64,AAAA"}}
			]},
			{"role": "assistant", "content": null, "tool_calls": [
				{"id":"call_1","type":"function","function":{"name":"lookup","arguments":"{\"q\":\"a\"}"}},
				{"id":"call_2","type":"function","function":{"name":"lookup","arguments":"{\"q\":\"b\"}"}}
			]},
			{"role": "tool", "tool_call_id": "call_1", "content": "res1"},
			{"role": "tool", "tool_call_id": "call_2", "content": "res2"},
			{"role": "user", "content": "next"}
		]
	}`
	body, stream, modelName, err := translateChatToMessagesRequest([]byte(chatReq), "")
	if err != nil {
		t.Fatal(err)
	}
	if !stream || modelName != "claude-sonnet-4-5" {
		t.Fatalf("stream=%v model=%q", stream, modelName)
	}
	var out map[string]any
	if err := json.Unmarshal(body, &out); err != nil {
		t.Fatal(err)
	}
	if out["system"] != "Rule A" || int(out["max_tokens"].(float64)) != defaultAnthropicMaxTokens {
		t.Fatalf("unexpected system/max_tokens: %s", body)
	}
	msgs := out["messages"].([]any)
	// user(img) + assistant(2 tool_use) + merged user(2 tool_result + text) = 3 turns.
	if len(msgs) != 3 {
		t.Fatalf("want 3 alternating turns got %d: %s", len(msgs), body)
	}
	mergedUserBlocks := msgs[2].(map[string]any)["content"].([]any)
	if len(mergedUserBlocks) != 3 || mergedUserBlocks[0].(map[string]any)["type"] != "tool_result" || mergedUserBlocks[2].(map[string]any)["type"] != "text" {
		t.Fatalf("unexpected merged user blocks: %v", mergedUserBlocks)
	}

	// Responses -> Messages path reuses instructions, function_call and output.
	respReq := `{"model":"claude-sonnet-4-5","instructions":"Sys","input":[{"type":"message","role":"user","content":"hi"}]}`
	rBody, rStream, _, err := translateResponsesToMessagesRequest([]byte(respReq), "claude-override")
	if err != nil || rStream || !strings.Contains(string(rBody), `"claude-override"`) || !strings.Contains(string(rBody), `"system":"Sys"`) {
		t.Fatalf("responses->messages failed: err=%v body=%s", err, rBody)
	}
}

func TestStreamMessagesToChatAndResponses(t *testing.T) {
	anthropicSSE := strings.Join([]string{
		`event: message_start`,
		`data: {"type":"message_start","message":{"id":"msg_1","model":"claude-sonnet-4-5","usage":{"input_tokens":18,"output_tokens":0}}}`,
		``,
		`event: content_block_start`,
		`data: {"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":""}}`,
		``,
		`event: content_block_delta`,
		`data: {"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"analyze"}}`,
		``,
		`event: content_block_stop`,
		`data: {"type":"content_block_stop","index":0}`,
		``,
		`event: content_block_start`,
		`data: {"type":"content_block_start","index":1,"content_block":{"type":"text","text":""}}`,
		``,
		`event: content_block_delta`,
		`data: {"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"result"}}`,
		``,
		`event: content_block_stop`,
		`data: {"type":"content_block_stop","index":1}`,
		``,
		`event: content_block_start`,
		`data: {"type":"content_block_start","index":2,"content_block":{"type":"tool_use","id":"toolu_9","name":"run","input":{}}}`,
		``,
		`event: content_block_delta`,
		`data: {"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":"{\"a\":1}"}}`,
		``,
		`event: content_block_stop`,
		`data: {"type":"content_block_stop","index":2}`,
		``,
		`event: message_delta`,
		`data: {"type":"message_delta","delta":{"stop_reason":"tool_use"},"usage":{"output_tokens":9}}`,
		``,
		`event: message_stop`,
		`data: {"type":"message_stop"}`,
		``,
	}, "\n")

	// 1. Messages SSE -> OpenAI Chat SSE.
	recChat := httptest.NewRecorder()
	inTok, outTok, metered, err := streamMessagesToChat(recChat, strings.NewReader(anthropicSSE), "fallback", nil)
	if err != nil || !metered || inTok != 18 || outTok != 9 {
		t.Fatalf("messages->chat stream failed: err=%v metered=%v in=%d out=%d", err, metered, inTok, outTok)
	}
	chatOut := recChat.Body.String()
	for _, want := range []string{
		`"reasoning_content":"analyze"`,
		`"content":"result"`,
		`"id":"toolu_9"`,
		`"name":"run"`,
		`"arguments":"{\"a\":1}"`,
		`"finish_reason":"tool_calls"`,
		"data: [DONE]",
	} {
		if !strings.Contains(chatOut, want) {
			t.Fatalf("missing %q in chat SSE:\n%s", want, chatOut)
		}
	}

	// 2. Messages SSE -> OpenAI Responses SSE.
	recResp := httptest.NewRecorder()
	inTok, outTok, metered, err = streamMessagesToResponses(recResp, strings.NewReader(anthropicSSE), "fallback", nil)
	if err != nil || !metered || inTok != 18 || outTok != 9 {
		t.Fatalf("messages->responses stream failed: err=%v metered=%v in=%d out=%d", err, metered, inTok, outTok)
	}
	respOut := recResp.Body.String()
	for _, want := range []string{
		"event: response.created",
		"event: response.reasoning_summary_text.delta",
		"event: response.output_text.delta",
		"event: response.function_call_arguments.delta",
		`"call_id":"toolu_9"`,
		`"arguments":"{\"a\":1}"`,
		"event: response.completed",
	} {
		if !strings.Contains(respOut, want) {
			t.Fatalf("missing %q in responses SSE:\n%s", want, respOut)
		}
	}

	// 3. Interrupted Anthropic stream must not emit [DONE] or response.completed.
	partial := []byte("event: message_start\ndata: {\"type\":\"message_start\",\"message\":{\"id\":\"m1\",\"model\":\"c\"}}\n\n")
	recInt1 := httptest.NewRecorder()
	if _, _, _, err := streamMessagesToChat(recInt1, &errReader{prefix: partial}, "c", nil); err == nil {
		t.Fatal("expected error on interrupted messages->chat")
	}
	if strings.Contains(recInt1.Body.String(), "data: [DONE]") {
		t.Fatal("must not emit [DONE] on interrupted stream")
	}
	recInt2 := httptest.NewRecorder()
	if _, _, _, err := streamMessagesToResponses(recInt2, &errReader{prefix: partial}, "c", nil); err == nil {
		t.Fatal("expected error on interrupted messages->responses")
	}
	if strings.Contains(recInt2.Body.String(), "event: response.completed") {
		t.Fatal("must not emit response.completed on interrupted stream")
	}
}

func TestForwardReverseCrossProtocolToAnthropic(t *testing.T) {
	var paths []string
	var records []model.AIRequest
	s := &Server{
		lifetime: context.Background(),
		record:   func(r model.AIRequest) { records = append(records, r) },
	}
	s.client.Transport = scriptedTransport(func(r *http.Request) (*http.Response, error) {
		paths = append(paths, r.URL.Path)
		defer r.Body.Close()
		if r.URL.Path != "/v1/messages" || r.Header.Get("X-Api-Key") != "ak" {
			t.Fatalf("unexpected anthropic request %s auth=%q", r.URL.Path, r.Header.Get("X-Api-Key"))
		}
		h := make(http.Header)
		h.Set("Content-Type", "application/json")
		resp := `{"id":"msg_9","type":"message","role":"assistant","model":"claude-sonnet-4-5","content":[{"type":"thinking","thinking":"hmm"},{"type":"text","text":"ok"},{"type":"tool_use","id":"toolu_1","name":"ping","input":{"x":1}}],"stop_reason":"tool_use","usage":{"input_tokens":11,"output_tokens":6}}`
		return &http.Response{StatusCode: 200, Header: h, Body: io.NopCloser(strings.NewReader(resp))}, nil
	})
	plan := &Plan{Entries: []Entry{{
		Provider: model.AIProvider{Name: "Claude", Protocol: "anthropic", BaseURL: "https://anthropic.invalid/v1"},
		Key:      "ak",
	}}}

	wChat := httptest.NewRecorder()
	s.forward(wChat, httptest.NewRequest("POST", "/v1/chat/completions", strings.NewReader(`{"model":"claude-sonnet-4-5","messages":[{"role":"user","content":"hi"}]}`)), plan, false)
	if wChat.Code != 200 || !strings.Contains(wChat.Body.String(), `"chat.completion"`) || !strings.Contains(wChat.Body.String(), `"tool_calls"`) {
		t.Fatalf("chat->messages got %d: %s", wChat.Code, wChat.Body.String())
	}

	wResp := httptest.NewRecorder()
	s.forward(wResp, httptest.NewRequest("POST", "/v1/responses", strings.NewReader(`{"model":"claude-sonnet-4-5","input":"hi"}`)), plan, false)
	if wResp.Code != 200 || !strings.Contains(wResp.Body.String(), `"object":"response"`) || !strings.Contains(wResp.Body.String(), `"function_call"`) {
		t.Fatalf("responses->messages got %d: %s", wResp.Code, wResp.Body.String())
	}
	if len(paths) != 2 || len(records) != 2 || records[0].Input != 11 || records[1].Output != 6 {
		t.Fatalf("unexpected paths=%v records=%+v", paths, records)
	}
}
