//go:build with_ai

package gateway

import (
	"bufio"
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"net/http"
)

// SSE frame reading adapted from yetone/magpie internal/gateway/sse.go
// at f1ba51c1bd1151756d1f9b7c79ba2ed0ed2c4335 (MIT, see AI-Gateway-LICENSE.txt).
const maxTranslateEventBytes = 4 << 20

var errSSEEventTooLarge = errors.New("SSE event exceeds size limit")

type sseReader struct {
	r     *bufio.Reader
	data  bytes.Buffer
	event string
}

func newSSEReader(r io.Reader) *sseReader {
	return &sseReader{r: bufio.NewReaderSize(r, 32<<10)}
}

// next returns the data payload of the next non-empty SSE event.
// Returns io.EOF when the stream completes normally or receives [DONE].
func (s *sseReader) next() ([]byte, error) {
	s.data.Reset()
	s.event = ""
	for {
		line, err := s.readLine()
		if err != nil && !errors.Is(err, io.EOF) {
			return nil, err
		}
		trimmed := bytes.TrimSuffix(line, []byte{'\r'})
		if len(trimmed) == 0 {
			if s.data.Len() > 0 {
				out := bytes.TrimSpace(s.data.Bytes())
				if bytes.Equal(out, []byte("[DONE]")) {
					return nil, io.EOF
				}
				return append([]byte(nil), out...), nil
			}
			if errors.Is(err, io.EOF) {
				return nil, io.EOF
			}
			s.event = ""
			continue
		}
		if bytes.HasPrefix(trimmed, []byte("event:")) {
			s.event = string(bytes.TrimSpace(trimmed[len("event:"):]))
		}
		if bytes.HasPrefix(trimmed, []byte("data:")) {
			payload := bytes.TrimPrefix(trimmed[5:], []byte(" "))
			if s.data.Len()+len(payload)+1 > maxTranslateEventBytes {
				return nil, errSSEEventTooLarge
			}
			if s.data.Len() > 0 {
				s.data.WriteByte('\n')
			}
			s.data.Write(payload)
		}
		if errors.Is(err, io.EOF) {
			if s.data.Len() > 0 {
				out := bytes.TrimSpace(s.data.Bytes())
				if bytes.Equal(out, []byte("[DONE]")) {
					return nil, io.EOF
				}
				return append([]byte(nil), out...), nil
			}
			return nil, io.EOF
		}
	}
}

func (s *sseReader) readLine() ([]byte, error) {
	var line []byte
	for {
		frag, isPrefix, err := s.r.ReadLine()
		if len(line)+len(frag) > maxTranslateEventBytes {
			return nil, errSSEEventTooLarge
		}
		line = append(line, frag...)
		if err != nil {
			return line, err
		}
		if !isPrefix {
			return line, nil
		}
	}
}

type chatUsage struct {
	PromptTokens        int64 `json:"prompt_tokens"`
	CompletionTokens    int64 `json:"completion_tokens"`
	TotalTokens         int64 `json:"total_tokens"`
	PromptTokensDetails *struct {
		CachedTokens int64 `json:"cached_tokens"`
	} `json:"prompt_tokens_details,omitempty"`
}

func (u *chatUsage) cachedTokens() int64 {
	if u == nil || u.PromptTokensDetails == nil {
		return 0
	}
	return u.PromptTokensDetails.CachedTokens
}

type chatToolCallFunction struct {
	Name      string `json:"name,omitempty"`
	Arguments string `json:"arguments,omitempty"`
}

type chatToolCall struct {
	Index    *int                 `json:"index,omitempty"`
	ID       string               `json:"id,omitempty"`
	Type     string               `json:"type,omitempty"`
	Function chatToolCallFunction `json:"function"`
}

type chatMessageOut struct {
	Role             string         `json:"role,omitempty"`
	Content          *string        `json:"content,omitempty"`
	ReasoningContent string         `json:"reasoning_content,omitempty"`
	Reasoning        string         `json:"reasoning,omitempty"`
	ToolCalls        []chatToolCall `json:"tool_calls,omitempty"`
}

func (m chatMessageOut) reasoningText() string {
	if m.ReasoningContent != "" {
		return m.ReasoningContent
	}
	return m.Reasoning
}

type chatCompletionResp struct {
	ID      string `json:"id"`
	Model   string `json:"model"`
	Choices []struct {
		Index        int            `json:"index"`
		Message      chatMessageOut `json:"message"`
		FinishReason string         `json:"finish_reason"`
	} `json:"choices"`
	Usage *chatUsage `json:"usage,omitempty"`
}

type chatStreamChunk struct {
	ID      string `json:"id"`
	Model   string `json:"model"`
	Choices []struct {
		Index        int            `json:"index"`
		Delta        chatMessageOut `json:"delta"`
		FinishReason string         `json:"finish_reason"`
	} `json:"choices"`
	Usage *chatUsage `json:"usage,omitempty"`
}

func writeSSEEvent(w http.ResponseWriter, event string, payload any) error {
	raw, err := json.Marshal(payload)
	if err != nil {
		return err
	}
	var buf bytes.Buffer
	if event != "" {
		buf.WriteString("event: ")
		buf.WriteString(event)
		buf.WriteByte('\n')
	}
	buf.WriteString("data: ")
	buf.Write(raw)
	buf.WriteString("\n\n")
	if _, err := w.Write(buf.Bytes()); err != nil {
		return err
	}
	return http.NewResponseController(w).Flush()
}
