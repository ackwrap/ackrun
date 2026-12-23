//go:build with_ai

package gateway

// Selected functions from yetone/magpie @ 757c20deefb6a63d4462174c5f91a192145c65c5
// Copyright (c) 2026 yetone. MIT, see AI-Gateway-LICENSE.txt.
// Only the stateless metadata functions are used. No transcript reader,
// provider registry, command execution or persistent prompt pieces.
import (
	"encoding/json"
	"strings"
	"unicode/utf8"

	"github.com/ackwrap/ackrun/internal/model"
)

// internal/gateway/plugin_session.go and claude_user_session.go
func validPluginID(raw string) string {
	v := strings.TrimSpace(raw)
	if v == "" || len(v) > 128 {
		return ""
	}
	for i := 0; i < len(v); i++ {
		if v[i] < 0x20 || v[i] == 0x7f {
			return ""
		}
	}
	return v
}

func firstValidPluginID(candidates ...string) string {
	for _, c := range candidates {
		if v := validPluginID(c); v != "" {
			return v
		}
	}
	return ""
}

type codexTurnIdentity struct {
	Session      string `json:"session_id"`
	Thread       string `json:"thread_id"`
	Parent       string `json:"parent_thread_id"`
	Source       string `json:"thread_source"`
	SubagentKind string `json:"subagent_kind"`
}

func parseCodexTurnJSON(raw []byte) (id codexTurnIdentity) {
	if len(raw) == 0 {
		return id
	}
	var text string
	if json.Unmarshal(raw, &text) == nil {
		raw = []byte(text)
	}
	_ = json.Unmarshal(raw, &id)
	return id
}

// userIDSession is the session user, a metadata.user_id, names: the JSON
// form's session_id, else the older form's part after _session_.
func userIDSession(user string) string {
	user = strings.TrimSpace(user)
	if strings.HasPrefix(user, "{") {
		var v struct {
			Session json.RawMessage `json:"session_id"`
		}
		if json.Unmarshal([]byte(user), &v) == nil {
			var s string
			if json.Unmarshal(v.Session, &s) == nil {
				if id := validPluginID(s); id != "" {
					return id
				}
			}
		}
	}
	if !strings.HasPrefix(user, "user_") {
		return ""
	}
	i := strings.LastIndex(user, "_session_")
	if i < 0 || !strings.Contains(user[:i], "_account_") {
		return ""
	}
	return validPluginID(user[i+len("_session_"):])
}

// internal/gateway/prompt.go
// tokensOf estimates the tokens of a text: about four characters a token
// for ASCII, a token a character for the rest (CJK, mostly).
func tokensOf(s string) int {
	ascii, other := 0, 0
	i, n := 0, len(s)
	for i+8 <= n {
		w := uint64(s[i]) | uint64(s[i+1])<<8 | uint64(s[i+2])<<16 | uint64(s[i+3])<<24 |
			uint64(s[i+4])<<32 | uint64(s[i+5])<<40 | uint64(s[i+6])<<48 | uint64(s[i+7])<<56
		if w&0x8080808080808080 != 0 {
			break
		}
		ascii += 8
		i += 8
	}
	for i < n {
		if s[i] < utf8.RuneSelf {
			ascii++
			i++
			continue
		}
		_, sz := utf8.DecodeRuneInString(s[i:])
		other++
		i += sz
	}
	return (ascii+3)/4 + other
}

func rawTokens(b json.RawMessage) int { return (len(b) + 3) / 4 }

// imageTokens is what an image is taken to cost: about what Anthropic
// counts for a 1092×1092 one.
const imageTokens = 1600

func sealedTokens(n int) int {
	const envelope, perToken = 3200, 13
	if n <= envelope {
		return 0
	}
	return (n - envelope + perToken - 1) / perToken
}

const (
	upstreamRatio = 2.0
	upstreamMin   = 1024
)

// Adapt Prompt.calibrate, addedUpstream and scale to Ackwrap's fixed fields.
// Never scale partial observations, such as a previous_response_id without
// the matching history, to the entire context window.
func calibrateParts(p *model.AIContextParts, counted int64) {
	if p == nil || p.Partial || counted <= 0 || counted > 1<<30 {
		return
	}
	parts := []*int{&p.System, &p.Tools, &p.History, &p.ToolOutput, &p.Prompt, &p.Images}
	total := 0
	for _, n := range parts {
		total += *n
	}
	if total == 0 {
		return
	}
	if float64(counted) >= upstreamRatio*float64(total) && int(counted)-total >= upstreamMin {
		p.Unattributed = int(counted) - total
		return
	}
	scale := float64(counted) / float64(total)
	sum := 0
	for _, n := range parts {
		*n = int(float64(*n)*scale + .5)
		sum += *n
	}
	// Rounding normally needs one adjustment. Very small counts can require
	// taking a token from more than one non-empty part.
	for sum != int(counted) {
		big := parts[0]
		for _, n := range parts[1:] {
			if *n > *big {
				big = n
			}
		}
		diff := max(-*big, int(counted)-sum)
		*big += diff
		sum += diff
	}
}

// internal/gateway/compacting.go. Keep signatures for the supported clients.
// compactLead is how far into the system prompt, or into a text part of the
// last user message, an agent's compaction prompt may begin. Each agent puts
// its prompt first or behind a short lead of its own (Claude Code's billing
// header and identity line; its "CRITICAL: Respond with TEXT ONLY" preamble,
// about 420 bytes, before the ask). Further in, it is something quoting the
// prompt: a memory or a note an agent puts in the system prompt behind its
// own, every turn (#1635, jueda12: a Minis memory holding Minis's compaction
// line sent every request of that conversation to the compaction rule's
// model), or a user writing about it.
const compactLead = 2048

// compactSystems open (or are) the system prompt of a compaction request.
var compactSystems = []string{
	// Claude Code 2.1, and OpenCode's before its own agent
	"You are a helpful AI assistant tasked with summarizing conversations.",
	// OpenCode's compaction agent (agent/prompt/compaction.txt)
	"You are a context summarization agent.",
	// Pi
	"You are a context summarization assistant.",
	// Gemini CLI
	"You are a specialized system component responsible for distilling chat history into a structured XML <state_snapshot>",
}

// compactAsk is said in a text part of the last user message of a
// compaction request: within compactLead of the part's start, or, for an
// agent that sends the conversation ahead of it in the same part, anywhere
// in a part that opens with that agent's own first line (opens).
type compactAsk struct {
	ask, opens string
}

// compactAsks are in the last user message of a compaction request.
var compactAsks = []compactAsk{
	// Claude Code's /compact and auto-compact
	{ask: "Your task is to create a detailed summary of the conversation so far"},
	// Codex checkpoint summaries and compaction_trigger requests.
	{ask: "You are performing a CONTEXT CHECKPOINT COMPACTION."},
}

// leads reports whether p begins within compactLead bytes of text's start.
func leads(text, p string) bool {
	i := strings.Index(text, p)
	return i >= 0 && i <= compactLead
}

// Match system and last-user text parts only. A matched prompt is an
// observed compaction request, not proof that a summary was generated.
func compacting(system string, lastUser []string) bool {
	for _, p := range compactSystems {
		if leads(system, p) {
			return true
		}
	}
	for _, text := range lastUser {
		for _, a := range compactAsks {
			if a.opens == "" && leads(text, a.ask) ||
				a.opens != "" && strings.HasPrefix(strings.TrimSpace(text), a.opens) && strings.Contains(text, a.ask) {
				return true
			}
		}
	}
	return false
}
