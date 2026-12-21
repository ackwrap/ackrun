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
