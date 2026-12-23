//go:build with_ai

package gateway

import (
	"bytes"
	"encoding/json"
)

// Metering is best effort. Forward bytes before sampling, even on large events.
const maxSample = 256 << 10

type usageStats struct {
	input, output, includedCache                              int64
	cacheRead, cacheWrite                                     int64
	reported                                                  bool
	inputKnown, outputKnown, readKnown, writeKnown, compacted bool
}

type meter struct {
	line, data                                                []byte
	skip                                                      bool
	input, output, includedCache                              int64
	cacheRead, cacheWrite                                     int64
	reported                                                  bool
	inputKnown, outputKnown, readKnown, writeKnown, compacted bool
}

// SSE field handling adapted from yetone/magpie internal/gateway/sse.go
// readSSEViews at f1ba51c1bd1151756d1f9b7c79ba2ed0ed2c4335 (MIT,
// see AI-Gateway-LICENSE.txt). Consume chunks without a second reader, limit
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
	if m.skip {
		return
	}
	if !m.compacted && bytes.Contains(m.data, []byte(`"compaction"`)) {
		m.compacted = reportsCompaction(m.data)
	}
	if !bytes.Contains(m.data, []byte(`"usage"`)) && !bytes.Contains(m.data, []byte(`"usageMetadata"`)) {
		return
	}
	type tokenDetails struct {
		CachedTokens     *int64 `json:"cached_tokens"`
		CacheWriteTokens *int64 `json:"cache_write_tokens"`
	}
	type usage struct {
		Input              *int64        `json:"input_tokens"`
		Output             *int64        `json:"output_tokens"`
		Prompt             *int64        `json:"prompt_tokens"`
		Completion         *int64        `json:"completion_tokens"`
		CacheReadInput     *int64        `json:"cache_read_input_tokens"`
		CacheCreationInput *int64        `json:"cache_creation_input_tokens"`
		PromptDetails      *tokenDetails `json:"prompt_tokens_details"`
		InputDetails       *tokenDetails `json:"input_tokens_details"`
	}
	var frame struct {
		Usage    *usage `json:"usage"`
		Response struct {
			Usage *usage `json:"usage"`
		} `json:"response"`
		Message struct {
			Usage *usage `json:"usage"`
		} `json:"message"`
		UsageMetadata *struct {
			Prompt     *int64 `json:"promptTokenCount"`
			Candidates *int64 `json:"candidatesTokenCount"`
			Thoughts   *int64 `json:"thoughtsTokenCount"`
			Cached     *int64 `json:"cachedContentTokenCount"`
		} `json:"usageMetadata"`
	}
	if json.Unmarshal(m.data, &frame) != nil {
		return
	}
	// Multiple events in a single response carry cumulative snapshots.
	for _, u := range []*usage{frame.Usage, frame.Response.Usage, frame.Message.Usage} {
		if u == nil {
			continue
		}
		if u.Input != nil || u.Prompt != nil || u.Output != nil || u.Completion != nil || u.CacheReadInput != nil || u.CacheCreationInput != nil {
			m.reported = true
		}
		m.inputKnown = m.inputKnown || u.Input != nil || u.Prompt != nil
		m.outputKnown = m.outputKnown || u.Output != nil || u.Completion != nil
		m.readKnown = m.readKnown || u.CacheReadInput != nil
		m.writeKnown = m.writeKnown || u.CacheCreationInput != nil
		m.input = max(m.input, tokenCount(u.Input), tokenCount(u.Prompt))
		m.output = max(m.output, tokenCount(u.Output), tokenCount(u.Completion))
		// Anthropic reports cache separately. OpenAI's detail buckets are
		// already included in prompt_tokens / input_tokens.
		m.cacheRead = max(m.cacheRead, tokenCount(u.CacheReadInput))
		m.cacheWrite = max(m.cacheWrite, tokenCount(u.CacheCreationInput))
		for _, d := range []*tokenDetails{u.PromptDetails, u.InputDetails} {
			if d == nil {
				continue
			}
			m.reported = m.reported || d.CachedTokens != nil || d.CacheWriteTokens != nil
			m.readKnown = m.readKnown || d.CachedTokens != nil
			m.writeKnown = m.writeKnown || d.CacheWriteTokens != nil
			m.cacheRead = max(m.cacheRead, tokenCount(d.CachedTokens))
			m.cacheWrite = max(m.cacheWrite, tokenCount(d.CacheWriteTokens))
			m.includedCache = max(m.includedCache, tokenCount(d.CachedTokens)+tokenCount(d.CacheWriteTokens))
		}
	}
	if gm := frame.UsageMetadata; gm != nil && (gm.Prompt != nil || gm.Candidates != nil || gm.Thoughts != nil || gm.Cached != nil) {
		m.reported = true
		m.inputKnown = m.inputKnown || gm.Prompt != nil
		m.outputKnown = m.outputKnown || gm.Candidates != nil
		m.readKnown = m.readKnown || gm.Cached != nil
		m.input = max(m.input, tokenCount(gm.Prompt))
		m.output = max(m.output, tokenCount(gm.Candidates)+tokenCount(gm.Thoughts))
		m.cacheRead = max(m.cacheRead, tokenCount(gm.Cached))
		m.includedCache = max(m.includedCache, tokenCount(gm.Cached))
	}
}

func tokenCount(n *int64) int64 {
	if n == nil {
		return 0
	}
	return max(0, *n)
}

// Tee upstream SSE bytes before translation discards provider-specific details.
func (m *meter) Write(chunk []byte) (int, error) {
	m.feed(chunk, true)
	return len(chunk), nil
}

func (m *meter) stats() usageStats {
	return usageStats{
		inputKnown: m.inputKnown, outputKnown: m.outputKnown, readKnown: m.readKnown, writeKnown: m.writeKnown, compacted: m.compacted,
		input:         m.input,
		includedCache: m.includedCache,
		output:        m.output,
		cacheRead:     m.cacheRead,
		cacheWrite:    m.cacheWrite,
		reported:      m.reported,
	}
}

func (m *meter) finish() {
	if len(m.line) > 0 && !m.skip {
		m.field(m.line)
	}
	m.flush()
}
