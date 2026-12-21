//go:build with_ai

package gateway

import (
	"bytes"
	"encoding/json"
)

// Metering is best effort. Forward bytes before sampling, even on large events.
const maxSample = 256 << 10

type meter struct {
	line, data    []byte
	skip          bool
	input, output int64
	reported      bool
}

// SSE field handling adapted from yetone/magpie internal/gateway/sse.go
// readSSEViews at f1ba51c1bd1151756d1f9b7c79ba2ed0ed2c4335 (MIT,
// see Magpie-LICENSE.txt). Consume chunks without a second reader, limit
// event size and ignore comments and event names.
func (m *meter) feed(chunk []byte, stream bool) {
	if !stream {
		if len(m.data)+len(chunk) > maxSample {
			m.skip = true
		}
		if !m.skip {
			m.data = append(m.data, chunk...)
		}
		return
	}
	for len(chunk) > 0 {
		part, rest, complete := bytes.Cut(chunk, []byte{'\n'})
		if len(m.line)+len(part) > maxSample {
			m.skip = true
		}
		if !m.skip {
			m.line = append(m.line, part...)
		}
		if !complete {
			return
		}
		if m.skip {
			if len(m.line) == 0 && len(bytes.TrimSuffix(part, []byte{'\r'})) == 0 {
				m.flush()
			}
		} else {
			m.field(bytes.TrimSuffix(m.line, []byte{'\r'}))
		}
		m.line = m.line[:0]
		chunk = rest
	}
}

func (m *meter) field(line []byte) {
	switch {
	case len(line) == 0:
		m.flush()
	case bytes.HasPrefix(line, []byte("data:")):
		if len(m.data)+len(line) > maxSample {
			m.skip = true
			return
		}
		if len(m.data) > 0 {
			m.data = append(m.data, '\n')
		}
		m.data = append(m.data, bytes.TrimPrefix(line[5:], []byte(" "))...)
	}
}

func (m *meter) flush() {
	defer func() { m.data = m.data[:0]; m.skip = false }()
	if m.skip || !bytes.Contains(m.data, []byte(`"usage"`)) {
		return
	}
	type usage struct {
		Input      int64 `json:"input_tokens"`
		Output     int64 `json:"output_tokens"`
		Prompt     int64 `json:"prompt_tokens"`
		Completion int64 `json:"completion_tokens"`
	}
	var frame struct {
		Usage    *usage `json:"usage"`
		Response struct {
			Usage *usage `json:"usage"`
		} `json:"response"`
		Message struct {
			Usage *usage `json:"usage"`
		} `json:"message"`
	}
	if json.Unmarshal(m.data, &frame) != nil {
		return
	}
	// Multiple events in a single response carry cumulative snapshots.
	for _, u := range []*usage{frame.Usage, frame.Response.Usage, frame.Message.Usage} {
		if u == nil {
			continue
		}
		m.reported = true
		m.input = max(m.input, u.Input, u.Prompt)
		m.output = max(m.output, u.Output, u.Completion)
	}
}

func (m *meter) finish() {
	if len(m.line) > 0 && !m.skip {
		m.field(m.line)
	}
	m.flush()
}
