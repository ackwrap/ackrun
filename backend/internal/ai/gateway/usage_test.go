//go:build with_ai

package gateway

import (
	"strings"
	"testing"
)

func TestMeter(t *testing.T) {
	for _, tc := range []struct {
		body    string
		stream  bool
		in, out int64
	}{
		{`{"usage":{"prompt_tokens":12,"completion_tokens":8}}`, false, 12, 8},
		{"event: message_start\r\ndata: {\"message\":\r\ndata: {\"usage\":{\"input_tokens\":3}}}\r\n\r\n: keepalive\n\ndata: {\"usage\":{\"output_tokens\":4}}\n\ndata: {\"usage\":{\"output_tokens\":7}}", true, 3, 7},
		{"data: " + strings.Repeat("x", maxSample+1) + "\n\ndata: {\"response\":{\"usage\":{\"input_tokens\":5,\"output_tokens\":9}}}\n\ndata: [DONE]\n", true, 5, 9},
	} {
		var m meter
		for i := 0; i < len(tc.body); i += 7 {
			m.feed([]byte(tc.body[i:min(i+7, len(tc.body))]), tc.stream)
		}
		m.finish()
		if !m.reported || m.input != tc.in || m.output != tc.out {
			t.Fatalf("got %d/%d want %d/%d", m.input, m.output, tc.in, tc.out)
		}
	}
}
