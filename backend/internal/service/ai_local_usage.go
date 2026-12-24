//go:build with_ai

package service

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"time"

	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/store"
	"github.com/klauspost/compress/zstd"
)

// WriteLocalAgentReport is a local, one-shot desktop command. No HTTP server,
// database migrations, credentials, or privileged service account are needed.
func WriteLocalAgentReport(w io.Writer, preview io.Reader, cachedOnly bool) error {
	home, err := os.UserHomeDir()
	if err != nil {
		return err
	}
	paths := desktopPaths(home)
	if preview != nil {
		var request struct{ ID, Path string }
		if err := json.NewDecoder(io.LimitReader(preview, 64<<10)).Decode(&request); err != nil {
			return err
		}
		messages, ok := paths.preview(context.Background(), home, request.ID, request.Path)
		if !ok {
			return errors.New("unsupported local session")
		}
		return json.NewEncoder(w).Encode(map[string]any{"local_agents_preview": messages})
	}
	var index store.LocalAgentIndex
	cacheDir, err := os.UserCacheDir()
	path := filepath.Join(cacheDir, "Ackwrap Desktop", "agent-index.sqlite")
	if err == nil && filepath.IsAbs(cacheDir) {
		index, err = store.LoadLocalAgentIndex(path)
	} else {
		path = ""
	}
	if cachedOnly {
		if err != nil || path == "" {
			return errors.New("no local agent index")
		}
		return json.NewEncoder(w).Encode(map[string]any{"sessions": index.Sessions, "saved_at": index.SavedAt})
	}
	cache := &localFileCache{byPath: map[string]model.AILocalAgentSession{}, modified: index.Modified, desktop: paths}
	if cache.modified == nil {
		cache.modified = map[string]int64{}
	}
	for _, s := range index.Sessions {
		if !s.SharedStore {
			cache.byPath[s.FilePath] = s
		}
	}
	sessions := scanIndexedAgents(context.Background(), []string{home}, 1<<31-1, cache)
	for i := range sessions {
		sessions[i].PreviewMessages = nil
	}
	index = store.LocalAgentIndex{Sessions: sessions, Modified: cache.modified}
	saved := path != "" && store.SaveLocalAgentIndex(path, index) == nil
	return json.NewEncoder(w).Encode(map[string]any{"sessions": sessions, "saved": saved})
}

// Stream JSONL without dropping the middle of large sessions. A very large
// individual record (e.g. an inline image) is skipped, not a reason to stop
// accounting the remaining requests.
func walkAgentLines(path string, visit func(map[string]any)) (valid, partial bool) {
	return walkAgentPrefix(path, 0, visit)
}

func walkAgentPrefix(path string, size int64, visit func(map[string]any)) (valid, partial bool) {
	f, err := os.Open(path)
	if err != nil {
		return false, true
	}
	defer f.Close()
	var input io.Reader = f
	if size > 0 {
		// A live rollout may grow while other sessions are being indexed.
		// Keep this read at the recorded boundary and refresh it next time.
		input = io.LimitReader(input, size)
	}
	if strings.EqualFold(filepath.Ext(path), ".zst") {
		decoder, err := zstd.NewReader(input, zstd.WithDecoderConcurrency(1), zstd.WithDecoderMaxMemory(64<<20))
		if err != nil {
			return false, true
		}
		defer decoder.Close()
		input = decoder
	}
	r := bufio.NewReaderSize(input, 64<<10)
	var line []byte
	for {
		part, err := r.ReadSlice('\n')
		if len(line)+len(part) > 16<<20 {
			partial = true
			for errors.Is(err, bufio.ErrBufferFull) {
				_, err = r.ReadSlice('\n')
			}
		} else {
			line = append(line, part...)
			if errors.Is(err, bufio.ErrBufferFull) {
				continue
			}
			if len(bytes.TrimSpace(line)) > 0 {
				var record map[string]any
				if json.Unmarshal(line, &record) == nil && record != nil {
					visit(record)
					valid = true
				} else {
					partial = true
				}
			}
		}
		line = line[:0]
		if err != nil {
			return valid, partial || !errors.Is(err, io.EOF)
		}
	}
}

type localUsageKey struct {
	day   int64
	model string
}

type localUsageTracker struct {
	cacheReported                        bool
	days                                 map[localUsageKey]*model.AILocalUsageSlice
	prev                                 localTokenCount
	window, lastInput, peakInput, peakAt int64
	recent                               []int64
	compactions, repeated, streak        int
	lastTool                             string
}

func (t *localUsageTracker) slice(at int64, name string) *model.AILocalUsageSlice {
	if t.days == nil {
		t.days = make(map[localUsageKey]*model.AILocalUsageSlice)
	}
	var day int64
	if at > 0 {
		v := time.UnixMilli(at)
		day = time.Date(v.Year(), v.Month(), v.Day(), 0, 0, 0, 0, v.Location()).UnixMilli()
	}
	k := localUsageKey{day, name}
	if t.days[k] == nil {
		t.days[k] = &model.AILocalUsageSlice{Model: name}
	}
	s := t.days[k]
	s.AtMs = max(at, s.AtMs)
	return s
}

func (t *localUsageTracker) user(at int64, name string) {
	t.slice(at, name).Turns++
	t.lastTool, t.streak = "", 0
}

func (t *localUsageTracker) tool(at int64, name string, data map[string]any) {
	t.slice(at, name).Tools++
	tool, _ := data["name"].(string)
	args := data["arguments"]
	if args == nil {
		args = data["input"]
	}
	if tool == "" || args == nil {
		t.lastTool, t.streak = "", 0
		return
	}
	raw, _ := json.Marshal(args)
	// Neither tool arguments nor tool output are included in the report.
	key := tool + string(raw)
	if key == t.lastTool {
		t.streak++
	} else {
		t.lastTool, t.streak = key, 1
	}
	t.repeated = max(t.repeated, t.streak)
}

func (t *localUsageTracker) compact() {
	t.compactions++
	t.lastTool, t.streak = "", 0
	t.window, t.lastInput, t.recent = 0, 0, nil
}

type localTokenCount struct{ input, output, cached, written, reasoning int64 }

func (t *localUsageTracker) record(at int64, name string, u localTokenCount, prompt int64) {
	cost, known := estimateLocalCostUSD(name, u.input, u.output, u.cached, u.written)
	t.recordPriced(at, name, u, prompt, cost, known)
}

func (t *localUsageTracker) recordPriced(at int64, name string, u localTokenCount, prompt int64, cost float64, known bool) {
	if u.input+u.output+u.written+u.cached == 0 {
		return
	}
	s := t.slice(at, name)
	s.Calls++
	s.Input += u.input
	s.Output += u.output
	s.Read += u.cached
	s.Write += u.written
	s.Reasoning += u.reasoning
	if known {
		s.Cost += cost
		s.Priced = true
	}
	t.contextSample(at, prompt)
}

func (t *localUsageTracker) contextSample(at, prompt int64) {
	t.lastInput = prompt
	if prompt > t.peakInput {
		t.peakInput, t.peakAt = prompt, at
	}
	if prompt > 0 {
		t.recent = append(t.recent, prompt)
		if len(t.recent) > 5 {
			t.recent = t.recent[1:]
		}
	}
}

func localCodexCount(u map[string]any) localTokenCount {
	return localTokenCount{input: anyInt64(u["input_tokens"]), output: anyInt64(u["output_tokens"]),
		cached: anyInt64(u["cached_input_tokens"]), written: anyInt64(u["cache_write_input_tokens"]),
		reasoning: anyInt64(u["reasoning_output_tokens"])}
}

// Adapted from yetone/magpie 33780df, internal/sessions/codex_usage.go
// (MIT, see ../ai/gateway/AI-Gateway-LICENSE.txt). Only token_count advances
// a checkpoint. Do not count retries of the same snapshot as new usage.
func (t *localUsageTracker) codex(at int64, name string, info map[string]any) {
	total, hasTotal := info["total_token_usage"].(map[string]any)
	last, hasLast := info["last_token_usage"].(map[string]any)
	t.cacheReported = t.cacheReported || last["cached_input_tokens"] != nil || total["cached_input_tokens"] != nil
	if size := anyInt64(info["model_context_window"]); size > 0 {
		t.window = size
	}
	u := localCodexCount(last)
	if hasTotal {
		v := localCodexCount(total)
		old := t.prev
		if v == old || v == (localTokenCount{}) {
			return
		}
		if v.input < old.input || v.output < old.output {
			// A reset may follow a resume or compaction. Replayed older
			// checkpoints cannot establish a new baseline on their own.
			if hasLast && u != v {
				return
			}
			old = localTokenCount{}
		}
		u = localTokenCount{input: v.input - old.input, output: v.output - old.output,
			cached: max(0, v.cached-old.cached), written: max(0, v.written-old.written),
			reasoning: max(0, v.reasoning-old.reasoning)}
		t.prev = v
	} else if hasLast {
		t.prev.input += u.input
		t.prev.output += u.output
		t.prev.cached += u.cached
		t.prev.written += u.written
		t.prev.reasoning += u.reasoning
	}
	// A cumulative baseline alone is not an observation of context occupancy.
	prompt := anyInt64(last["input_tokens"])
	u.cached = min(u.input, u.cached)
	u.written = min(u.input-u.cached, u.written)
	u.input -= u.cached + u.written
	t.record(at, name, u, prompt)
}

func (t *localUsageTracker) apply(s *model.AILocalAgentSession) {
	s.CacheReported = t.cacheReported
	s.PeakInput, s.PeakAt = t.peakInput, t.peakAt
	s.Window, s.LastInput, s.RecentInputs = t.window, t.lastInput, t.recent
	s.Compactions, s.RepeatedTools = t.compactions, t.repeated
	for _, row := range t.days {
		s.Usage = append(s.Usage, *row)
		s.InputTokens += row.Input
		s.OutputTokens += row.Output
		s.CacheReadTokens += row.Read
		s.CacheWriteTokens += row.Write
		s.ReasoningTokens += row.Reasoning
		s.EstimatedCostUSD += row.Cost
		s.CostKnown = s.CostKnown || row.Priced
		s.Turns += row.Turns
		s.ToolCalls += row.Tools
	}
	sort.Slice(s.Usage, func(i, j int) bool {
		if s.Usage[i].AtMs == s.Usage[j].AtMs {
			return s.Usage[i].Model < s.Usage[j].Model
		}
		return s.Usage[i].AtMs < s.Usage[j].AtMs
	})
}
