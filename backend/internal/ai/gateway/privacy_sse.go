//go:build with_ai

package gateway

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"strings"
)

// SSE splits a single model string across independent JSON documents. Keep
// the original events in order while a delta might end in a partial mask.
// A suffix that never becomes a mask stays in its original event.
type maskEventStream struct {
	out      io.Writer
	replacer *maskStreamReplacer
	frame    []byte
	line     int
	queue    []*maskEvent
	buffered int
	pending  map[string]maskTail
}

type maskEvent struct {
	raw   []byte
	doc   map[string]any
	dirty bool
}

type maskTail struct {
	event *maskEvent
	field map[string]any
	value string
}

func (s *maskEventStream) Write(p []byte) (int, error) {
	n := len(p)
	for len(p) != 0 {
		i := bytes.IndexByte(p, '\n')
		end := len(p)
		if i >= 0 {
			end = i + 1
		}
		if len(s.frame)+end > maxTranslateEventBytes {
			s.frame = nil
			return n - len(p), errSSEEventTooLarge
		}
		s.frame = append(s.frame, p[:end]...)
		p = p[end:]
		if i < 0 {
			break
		}
		line := s.frame[s.line : len(s.frame)-1]
		s.line = len(s.frame)
		if len(line) == 0 || bytes.Equal(line, []byte{'\r'}) {
			if err := s.next(); err != nil {
				return n - len(p), err
			}
		}
	}
	return n, nil
}

func (s *maskEventStream) next() error {
	ev := &maskEvent{raw: s.frame}
	s.frame, s.line = nil, 0
	var data []byte
	var event string
	for line := range bytes.Lines(ev.raw) {
		line = bytes.TrimRight(line, "\r\n")
		if v, ok := bytes.CutPrefix(line, []byte("event:")); ok {
			event = string(bytes.TrimSpace(v))
		} else if v, ok := bytes.CutPrefix(line, []byte("data:")); ok {
			if len(data) != 0 {
				data = append(data, '\n')
			}
			data = append(data, v...)
		}
	}
	data = bytes.TrimSpace(data)
	done := bytes.Equal(data, []byte("[DONE]"))
	if len(data) != 0 && !done && data[0] == '{' {
		dec := json.NewDecoder(bytes.NewReader(data))
		dec.UseNumber()
		if dec.Decode(&ev.doc) == nil && dec.InputOffset() == int64(len(data)) {
			if kind, _ := ev.doc["type"].(string); kind != "" {
				event = kind
			}
			s.processDeltas(ev, event)
		}
	}
	switch event {
	case "response.completed", "response.failed", "response.incomplete", "message_stop", "error":
		done = true
	}
	if len(s.pending) == 0 && len(s.queue) == 0 {
		return s.emit(ev)
	}
	s.queue = append(s.queue, ev)
	s.buffered += len(ev.raw)
	// A dangling literal '[' in an idle choice must not stall other choices
	// indefinitely. Bound the backlog even for a stream of tiny heartbeats.
	if done || len(s.pending) == 0 || s.buffered >= maxTranslateEventBytes || len(s.queue) >= 1024 {
		return s.drain()
	}
	return nil
}

func (s *maskEventStream) processDeltas(ev *maskEvent, event string) {
	doc := ev.doc
	part := func(path string, obj map[string]any, field string) {
		value, ok := obj[field].(string)
		if !ok || value == "" {
			return
		}
		key := path + "/" + field
		if prev, ok := s.pending[key]; ok {
			delete(s.pending, key)
			joined := prev.value + value
			if strings.HasPrefix(joined, s.replacer.restorer.prefix) || strings.HasPrefix(s.replacer.restorer.prefix, joined) {
				prev.field[field] = strings.TrimSuffix(prev.field[field].(string), prev.value)
				prev.event.dirty = true
				ev.dirty = true
				value = joined
			}
		}
		if i := s.replacer.holdbackIndex([]byte(value)); i < len(value) {
			if s.pending == nil {
				s.pending = make(map[string]maskTail)
			}
			s.pending[key] = maskTail{event: ev, field: obj, value: value[i:]}
		}
		// Arguments contain an inner JSON document, so quote the original
		// value once for that document before encoding the outer event.
		if field == "arguments" || field == "partial_json" || event == "response.function_call_arguments.delta" {
			if next := string(s.replacer.replaceComplete([]byte(value))); next != value {
				value = next
				ev.dirty = true
			}
		}
		obj[field] = value
	}
	index := func(obj map[string]any, fallback int) any {
		if idx, ok := obj["index"].(json.Number); ok {
			return idx
		}
		return fallback
	}
	choices, _ := doc["choices"].([]any)
	for i, v := range choices {
		choice, _ := v.(map[string]any)
		delta, _ := choice["delta"].(map[string]any)
		path := fmt.Sprintf("chat/%v", index(choice, i))
		for _, field := range []string{"content", "reasoning_content", "reasoning", "refusal"} {
			part(path, delta, field)
		}
		calls, _ := delta["tool_calls"].([]any)
		for j, c := range calls {
			call, _ := c.(map[string]any)
			fn, _ := call["function"].(map[string]any)
			part(fmt.Sprintf("%s/tool/%v", path, index(call, j)), fn, "arguments")
		}
		fn, _ := delta["function_call"].(map[string]any)
		part(path, fn, "arguments")
	}
	if delta, ok := doc["delta"].(map[string]any); ok {
		path := fmt.Sprintf("block/%v", index(doc, 0))
		for _, field := range []string{"text", "thinking", "partial_json"} {
			part(path, delta, field)
		}
	} else if strings.HasSuffix(event, ".delta") {
		path := fmt.Sprintf("%s/%v/%v/%v/%v", event, doc["item_id"], doc["output_index"], doc["content_index"], doc["summary_index"])
		part(path, doc, "delta")
	}
	candidates, _ := doc["candidates"].([]any)
	for i, v := range candidates {
		candidate, _ := v.(map[string]any)
		content, _ := candidate["content"].(map[string]any)
		parts, _ := content["parts"].([]any)
		for j, v := range parts {
			p, _ := v.(map[string]any)
			part(fmt.Sprintf("gemini/%v/%d/%v", index(candidate, i), j, p["thought"] == true), p, "text")
		}
	}
}

func (s *maskEventStream) emit(ev *maskEvent) error {
	if !ev.dirty {
		_, err := s.out.Write(s.replacer.replaceComplete(ev.raw))
		return err
	}
	data, err := json.Marshal(ev.doc)
	if err != nil {
		return err
	}
	var out bytes.Buffer
	for line := range bytes.Lines(ev.raw) {
		if !bytes.HasPrefix(line, []byte("data:")) {
			out.Write(line)
		} else if data != nil {
			out.WriteString("data: ")
			out.Write(s.replacer.replaceComplete(data))
			out.Write(line[len(bytes.TrimRight(line, "\r\n")):])
			data = nil
		}
	}
	_, err = s.out.Write(out.Bytes())
	return err
}

func (s *maskEventStream) drain() error {
	queue := s.queue
	s.queue, s.pending, s.buffered = nil, nil, 0
	for _, ev := range queue {
		if err := s.emit(ev); err != nil {
			return err
		}
	}
	return nil
}

func (s *maskEventStream) finish() error {
	if len(s.frame) > 0 {
		if err := s.next(); err != nil {
			return err
		}
	}
	return s.drain()
}
