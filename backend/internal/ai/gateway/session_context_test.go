//go:build with_ai

package gateway

import (
	"encoding/json"
	"net/http"
	"strings"
	"testing"
	"time"

	"github.com/ackwrap/ackrun/internal/model"
)

// Cases from yetone/magpie internal/gateway/claude_user_session_test.go,
// compacting_test.go and prompt_test.go at 757c20deefb6a63d4462174c5f91a192145c65c5.
// Copyright (c) 2026 yetone, MIT. See AI-Gateway-LICENSE.txt.
func TestAISessionIdentity(t *testing.T) {
	for name, c := range map[string]struct{ user, want string }{
		"json with parent":    {`{"device_id":"d","account_uuid":"a","session_id":"child-1","parent_session_id":"parent-1","team":"x"}`, "child-1"},
		"legacy, no account":  {"user_abc_account__session_123", "123"},
		"json, no session":    {`{"device_id":"d","account_uuid":"a"}`, ""},
		"json, empty session": {`{"device_id":"d","session_id":""}`, ""},
		"json, number":        {`{"session_id":42}`, ""},
		"plain id":            {"u_1", ""},
		"no account part":     {"user_abc_session_123", ""},
		"not a user":          {"x_account__session_1", ""},
		"empty":               {"", ""},
		"too long":            {"user_a_account__session_" + strings.Repeat("s", 129), ""},
		"control":             {"user_a_account__session_a\nb", ""},
	} {
		if userIDSession(c.user) != c.want {
			t.Error(name)
		}
	}
	const id = "12345678-2345-6789-aabb-0123456789ab"
	p := model.AIProject{ID: "proj", LaunchModel: "ackwrap-project-sample", Client: "codex"}
	for _, client := range []string{"codex", "claude-code", "opencode"} {
		p.Client = normalizeClientID(client)
		h := make(http.Header)
		switch client {
		case "codex":
			h.Set("Session_id", id)
		case "claude-code":
			h.Set("X-Claude-Code-Session-Id", id)
		case "opencode":
			h.Set("X-Opencode-Session-Id", "ses_0123456789abcdef")
		}
		observe := func(key string) model.AIRequest {
			r := model.AIRequest{Client: client, KeyID: key}
			observeContext(&r, h, []byte(`{"input":"private user content"}`), &Plan{ProjectID: p.ID, ProjectClient: p.Client}, p.LaunchModel)
			return r
		}
		r := observe("a")
		if !CanResumeConversation(p, r) || r.SessionKey == "" || r.SessionKey != observe("a").SessionKey || r.SessionKey == observe("b").SessionKey {
			t.Fatal("invalid grouping or resume for", client)
		}
		raw, _ := json.Marshal(r)
		if strings.Contains(string(raw), r.ResumeID) || strings.Contains(string(raw), "private user content") {
			t.Fatal("raw metadata escaped into ordinary history")
		}
		moved := p
		moved.LaunchModel += "2"
		if CanResumeConversation(moved, r) {
			t.Fatal("rebound project accepted old session")
		}
	}
	var sample model.AIRequest
	observeContext(&sample, nil, []byte(`{"user":"alice","instructions":"shared","prompt_cache_key":"common"}`), nil, "")
	if sample.SessionKey != "" {
		t.Fatal("shared prompt grouped as conversation")
	}
	h := make(http.Header)
	h.Set("X-Session-ID", "customer id")
	observeContext(&sample, h, []byte(`{}`), nil, "")
	if len(sample.SessionKey) != 32 || sample.ResumeID != "" {
		t.Fatal("untrusted ID was resumable or not grouped")
	}
	if id, _ := conversationID(http.Header{"X-Codex-Turn-Metadata": {`{"session_id":"lead","thread_id":"worker"}`}}, nil, "codex"); id != "lead" {
		t.Fatal("expected parent")
	}
}

func TestAIContextPartsAndCompaction(t *testing.T) {
	for _, body := range []string{
		`{"instructions":"sys","tools":[{"type":"function"}],"input":[{"role":"assistant","content":"prior"},{"type":"function_call_output","output":"out"},{"role":"user","content":"中文"}]}`,
		`{"tools":[{}],"messages":[{"role":"developer","content":"sys"},{"role":"assistant","content":"prior"},{"role":"tool","content":"out"},{"role":"user","content":"中文"}]}`,
		`{"tools":[{}],"system":[{"type":"text","text":"sys"}],"messages":[{"role":"assistant","content":"prior"},{"role":"user","content":[{"type":"tool_result","content":"out"},{"type":"text","text":"中文"}]}]}`,
		`{"tools":[{}],"systemInstruction":{"parts":[{"text":"sys"}]},"contents":[{"role":"model","parts":[{"text":"prior"}]},{"role":"user","parts":[{"functionResponse":{"response":{"x":1}}},{"text":"中文"}]}]}`,
	} {
		r := model.AIRequest{}
		observeContext(&r, nil, []byte(body), nil, "")
		p := r.Context.Parts
		if p == nil || p.System != 1 || p.Tools < 1 || p.History != 2 || p.ToolOutput < 1 || p.Prompt != 2 || !r.Context.WithTools {
			t.Fatalf("wrong context buckets %+v", p)
		}
		original := *p
		calibrateParts(p, 100)
		if p.System+p.Tools+p.History+p.ToolOutput+p.Prompt != 100 {
			t.Fatal("calibration drift")
		}
		calibrateParts(&original, 4500)
		if original.Unattributed < 4000 {
			t.Fatal("unseen input incorrectly assigned to prompt")
		}
	}
	for _, text := range []string{"You are performing a CONTEXT CHECKPOINT COMPACTION.", "Your task is to create a detailed summary of the conversation so far"} {
		if !compacting("", []string{text}) || compacting("", []string{strings.Repeat("x", 2049) + text}) {
			t.Fatal("wrong compact lead handling")
		}
	}
	var r model.AIRequest
	observeContext(&r, nil, []byte(`{"input":[{"type":"compaction","encrypted_content":"opaque"},{"role":"user","content":"continue"}]}`), nil, "")
	if !r.Context.HasCompaction || r.Context.Compacted || r.Context.CompactRequest {
		t.Fatal("carried compaction miscounted")
	}
	observeContext(&r, nil, []byte(`{"system":"You are a context summarization agent.","messages":[{"role":"user","content":"continue"}]}`), nil, "")
	if !r.Context.CompactRequest || r.Context.Compacted {
		t.Fatal("distinguish compaction request and output")
	}
	observeContext(&r, nil, []byte(`{"messages":[{"role":"user","content":"You are performing a CONTEXT CHECKPOINT COMPACTION."},{"role":"assistant","content":"done"},{"role":"user","content":"thanks"}]}`), nil, "")
	if r.Context.CompactRequest {
		t.Fatal("historical prompt misclassified")
	}
}

func TestAIContextUsageStreaming(t *testing.T) {
	var met meter
	stream := "data: " + `{"type":"response.output_item.done","item":{"type":"compaction"}}` + "\n\n" +
		"data: " + `{"type":"response.completed","response":{"output":[{"type":"compaction"}],"usage":{"input_tokens":105,"output_tokens":0,"input_tokens_details":{"cached_tokens":80}}}}` + "\n\n"
	for _, b := range []byte(stream) {
		met.feed([]byte{b}, true)
	}
	met.finish()
	r := model.AIRequest{Context: &model.AIRequestContext{}}
	s := &Server{}
	s.recordUsage(Entry{}, nil, met.stats(), time.Now(), &r)
	if !r.Context.Compacted || !r.Context.InputKnown || !r.Context.OutputKnown || !r.Context.ReadKnown || r.Context.WriteKnown || r.Input != 25 || r.CacheRead != 80 {
		t.Fatal("cache/compaction accounting mismatch")
	}
	for _, raw := range []string{`{"usage":{"prompt_tokens":4,"prompt_tokens_details":{"cached_tokens":0}}}`, `{"usageMetadata":{"promptTokenCount":4,"cachedContentTokenCount":0}}`, `{"usage":{"input_tokens":4,"cache_read_input_tokens":0}}`} {
		m := meter{}
		m.feed([]byte(raw), false)
		m.finish()
		if !m.stats().readKnown || m.stats().writeKnown || m.stats().outputKnown {
			t.Fatal("zero vs missing measurement")
		}
	}
	var partial meter
	partial.feed([]byte(`{"usage":{"input_tokens_details":{"cached_tokens":27}}}`), false)
	partial.finish()
	cached := model.AIRequest{Context: &model.AIRequestContext{}}
	s.recordUsage(Entry{}, nil, partial.stats(), time.Now(), &cached)
	if !cached.Metered || cached.Context.InputKnown || !cached.Context.ReadKnown || cached.CacheRead != 27 {
		t.Fatal("partial cache measurement lost or treated as a complete input")
	}
	if !reportsCompaction([]byte(`{"type":"content_block_start","content_block":{"type":"compaction"}}`)) || reportsCompaction([]byte(`{"content":[{"type":"text","text":"compaction"}]}`)) {
		t.Fatal("invalid compaction observation")
	}
}
