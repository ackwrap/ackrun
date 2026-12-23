//go:build with_ai

package gateway

import (
	"encoding/json"
	"fmt"
	"io"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestMaskAcrossSSEEvents(t *testing.T) {
	const original = "行一\n\"行二\"\\end"
	for _, tc := range []struct {
		name string
		data string
	}{
		{"chat", `{"choices":[{"index":0,"delta":{"content":%q}}]}`},
		{"reasoning", `{"choices":[{"index":2,"delta":{"reasoning_content":%q}}]}`},
		{"responses", `{"type":"response.output_text.delta","item_id":"item","output_index":1,"delta":%q}`},
		{"messages", `{"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":%q}}`},
		{"gemini", `{"candidates":[{"index":1,"content":{"parts":[{"text":%q}]}}]}`},
	} {
		t.Run(tc.name, func(t *testing.T) {
			m := newMaskRestorer()
			token := m.tokenFor(original)
			w := httptest.NewRecorder()
			rw := newRestoringResponseWriter(w, m)
			rw.Header().Set("Content-Type", "text/event-stream; charset=utf-8")
			rw.Header().Set("Content-Length", "1")
			write := func(v string) {
				t.Helper()
				for i := 0; i < len(v); i++ {
					if _, err := rw.Write([]byte{v[i]}); err != nil {
						t.Fatal(err)
					}
					rw.Flush()
				}
			}
			write("data: " + fmt.Sprintf(tc.data, "start") + "\r\n\r\n")
			if !strings.Contains(w.Body.String(), "start") {
				t.Fatal("normal text was held back")
			}
			for i := range token {
				write("event: chunk\r\nid: 7\r\ndata: " + fmt.Sprintf(tc.data, token[i:i+1]) + "\r\n\r\n")
			}
			if strings.Contains(w.Body.String(), m.prefix) || !strings.Contains(w.Body.String(), jsonEscapeStringContent(original)) {
				t.Fatal("mask was not restored before terminal event")
			}
			write("data: " + fmt.Sprintf(tc.data, "literal[") + "\r\n\r\ndata: [DONE]\r\n\r\n")
			if rw.Finish() != 1 || w.Header().Get("Content-Length") != "" || !strings.Contains(w.Body.String(), "literal[") ||
				strings.Count(w.Body.String(), "event: chunk\r\nid: 7\r\n") != len(token) || !strings.HasSuffix(w.Body.String(), "data: [DONE]\r\n\r\n") {
				t.Fatal("lost event metadata, literal tail or restoration count")
			}
			sc := newSSEReader(w.Body)
			for i := 0; i < len(token)+2; i++ {
				if data, err := sc.next(); err != nil || !json.Valid(data) {
					t.Fatalf("invalid event %d", i)
				}
			}
		})
	}
}

func TestMaskInterleavedChoicesAndToolJSON(t *testing.T) {
	m := newMaskRestorer()
	const text = "a\"b\nc"
	token := m.tokenFor(text)
	w := httptest.NewRecorder()
	rw := newRestoringResponseWriter(w, m)
	rw.Header().Set("Content-Type", "text/event-stream")
	write := func(index int, part string, argument string) {
		t.Helper()
		raw, _ := json.Marshal(map[string]any{
			"choices": []any{map[string]any{
				"index": index,
				"delta": map[string]any{
					"content":    part,
					"tool_calls": []any{map[string]any{"index": 3, "function": map[string]any{"arguments": argument}}},
				},
			}},
		})
		if _, err := fmt.Fprintf(rw, "data: {\"seq\":9007199254740993,\ndata: %s\n\n", raw[1:]); err != nil {
			t.Fatal(err)
		}
	}
	write(0, token[:5], `{"value":"`+token[:4])
	write(1, token[5:], "")
	write(0, token[5:], token[4:]+`"}`)
	_, _ = io.WriteString(rw, "data: [DONE]\n\n")
	if rw.Finish() != 2 || strings.Count(w.Body.String(), "9007199254740993") != 3 {
		t.Fatal("wrong count or lost number precision")
	}
	var content [2]string
	var arguments string
	sc := newSSEReader(w.Body)
	for i := 0; i < 3; i++ {
		data, err := sc.next()
		var chunk chatStreamChunk
		if err != nil || json.Unmarshal(data, &chunk) != nil || len(chunk.Choices) != 1 {
			t.Fatal("invalid chat event")
		}
		c := chunk.Choices[0]
		content[c.Index] += *c.Delta.Content
		arguments += c.Delta.ToolCalls[0].Function.Arguments
	}
	var args map[string]string
	if content[0] != text || content[1] != token[5:] || json.Unmarshal([]byte(arguments), &args) != nil || args["value"] != text {
		t.Fatal("crossed choice boundaries or corrupted tool arguments")
	}
}

func TestMaskStreamPartialTailAndLimits(t *testing.T) {
	m := newMaskRestorer()
	token := m.tokenFor("example")
	w := httptest.NewRecorder()
	rw := newRestoringResponseWriter(w, m)
	rw.Header().Set("Content-Type", "text/event-stream")
	event := fmt.Sprintf(`data: {"type":"response.output_text.delta","delta":%q}`, token[:5])
	_, _ = io.WriteString(rw, event)
	if rw.Finish() != 0 || w.Body.String() != event {
		t.Fatal("lost partial text at EOF")
	}
	if _, err := io.WriteString(rw, strings.Repeat("x", maxTranslateEventBytes+1)); err != errSSEEventTooLarge {
		t.Fatal("unbounded frame")
	}
}
