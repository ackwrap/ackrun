//go:build with_ai

package gateway

import (
	"bytes"
	"encoding/json"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode/utf8"

	"github.com/ackwrap/ackrun/internal/model"
)

type compiledCondition struct {
	rule model.AIConditionRule
	plan *Plan
}

type compiledPrivacyRule struct {
	name string
	re   *regexp.Regexp
}

type privacyEngine struct {
	mu       sync.Mutex
	enabled  bool
	action   string // "redact" or "block"
	rules    []compiledPrivacyRule
	scanned  int64
	redacted int64
	blocked  int64
	hits     map[string]int64
}

var (
	reBuiltinAPIKeys     = regexp.MustCompile(`\b(?:sk-[A-Za-z0-9_\-]{16,}|ghp_[A-Za-z0-9]{20,}|AIza[0-9A-Za-z_\-]{25,}|AKIA[0-9A-Z]{16})\b`)
	reBuiltinPrivateKeys = regexp.MustCompile(`-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z0-9 ]*PRIVATE KEY-----`)
	reBuiltinEmailPhone  = regexp.MustCompile(`\b[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}\b|\b1[3-9]\d{9}\b`)
)

func (s *Server) SetConditionPlans(items []struct {
	Rule model.AIConditionRule
	Plan *Plan
}) {
	compiled := make([]compiledCondition, 0, len(items))
	for _, it := range items {
		if !it.Rule.Enabled || it.Plan == nil || !it.Plan.valid(s.port) {
			continue
		}
		compiled = append(compiled, compiledCondition{rule: it.Rule, plan: it.Plan})
	}
	s.conditionPlans.Store(&compiled)
}

func (s *Server) SetPrivacyConfig(cfg model.AIPrivacyConfig) {
	action := strings.ToLower(strings.TrimSpace(cfg.Action))
	if action != "block" {
		action = "redact"
	}
	var rules []compiledPrivacyRule
	if cfg.BuiltinAPIKeys {
		rules = append(rules, compiledPrivacyRule{name: "api_key", re: reBuiltinAPIKeys})
	}
	if cfg.BuiltinPrivateKeys {
		rules = append(rules, compiledPrivacyRule{name: "private_key", re: reBuiltinPrivateKeys})
	}
	if cfg.BuiltinEmailPhone {
		rules = append(rules, compiledPrivacyRule{name: "email_phone", re: reBuiltinEmailPhone})
	}
	for _, cr := range cfg.CustomRules {
		if !cr.Enabled || strings.TrimSpace(cr.Pattern) == "" || len(cr.Pattern) > 256 {
			continue
		}
		if re, err := regexp.Compile(cr.Pattern); err == nil {
			name := strings.TrimSpace(cr.Name)
			if name == "" {
				name = cr.ID
			}
			rules = append(rules, compiledPrivacyRule{name: name, re: re})
		}
	}
	s.privacy.mu.Lock()
	s.privacy.enabled = cfg.Enabled
	s.privacy.action = action
	s.privacy.rules = rules
	if s.privacy.hits == nil {
		s.privacy.hits = make(map[string]int64)
	}
	s.privacy.mu.Unlock()
}

func (s *Server) privacyStatsSnapshot() *model.AIPrivacyStats {
	s.privacy.mu.Lock()
	defer s.privacy.mu.Unlock()
	if !s.privacy.enabled && s.privacy.scanned == 0 && s.privacy.redacted == 0 && s.privacy.blocked == 0 {
		return nil
	}
	hits := make(map[string]int64, len(s.privacy.hits))
	for k, v := range s.privacy.hits {
		hits[k] = v
	}
	return &model.AIPrivacyStats{
		Scanned:    s.privacy.scanned,
		Redacted:   s.privacy.redacted,
		Blocked:    s.privacy.blocked,
		HitsByRule: hits,
	}
}

func payloadHasImage(payload []byte) bool {
	if len(payload) == 0 {
		return false
	}
	return bytes.Contains(payload, []byte(`"image_url"`)) ||
		bytes.Contains(payload, []byte(`"input_image"`)) ||
		bytes.Contains(payload, []byte(`"inline_data"`)) ||
		bytes.Contains(payload, []byte(`"inlineData"`)) ||
		bytes.Contains(payload, []byte(`"type":"image"`)) ||
		bytes.Contains(payload, []byte(`"type": "image"`))
}

func payloadHasReasoning(payload []byte) bool {
	if len(payload) == 0 {
		return false
	}
	return bytes.Contains(payload, []byte(`"reasoning_effort"`)) ||
		bytes.Contains(payload, []byte(`"reasoning"`)) ||
		bytes.Contains(payload, []byte(`"thinking"`))
}

func ValidTimeWindow(window string) bool {
	if window == "" {
		return true
	}
	parts := strings.Split(window, "-")
	if len(parts) != 2 {
		return false
	}
	for _, v := range parts {
		if _, err := time.Parse("15:04", v); err != nil {
			return false
		}
	}
	return true
}

func inTimeWindow(window string, now time.Time) bool {
	window = strings.TrimSpace(window)
	if window == "" {
		return true
	}
	parts := strings.Split(window, "-")
	if len(parts) != 2 {
		return false
	}
	parseMin := func(s string) (int, bool) {
		hm := strings.Split(strings.TrimSpace(s), ":")
		if len(hm) != 2 {
			return 0, false
		}
		h, err1 := strconv.Atoi(hm[0])
		m, err2 := strconv.Atoi(hm[1])
		if err1 != nil || err2 != nil || h < 0 || h > 23 || m < 0 || m > 59 {
			return 0, false
		}
		return h*60 + m, true
	}
	start, ok1 := parseMin(parts[0])
	end, ok2 := parseMin(parts[1])
	if !ok1 || !ok2 {
		return false
	}
	cur := now.Hour()*60 + now.Minute()
	if start <= end {
		return cur >= start && cur <= end
	}
	// Overnight window e.g. 22:00-06:00.
	return cur >= start || cur <= end
}

func (s *Server) matchConditionPlan(clientID string, payload []byte) (*Plan, string) {
	return s.matchConditionPlanContext(clientID, payload, "", "")
}

func (s *Server) matchConditionPlanContext(clientID string, payload []byte, project, intent string) (*Plan, string) {
	listPtr := s.conditionPlans.Load()
	if listPtr == nil || len(*listPtr) == 0 {
		return nil, ""
	}
	in := ConditionInput{
		Client:       clientID,
		HasImage:     payloadHasImage(payload),
		HasReasoning: payloadHasReasoning(payload),
		ContextChars: utf8.RuneCount(payload),
		Project:      project,
		Intent:       intent,
		Now:          s.currentTime(),
	}
	for _, item := range *listPtr {
		if !MatchesConditionContext(item.rule, in) {
			continue
		}
		return item.plan, item.rule.Name
	}
	return nil, ""
}

func MatchesCondition(r model.AIConditionRule, clientID string, image, reasoning bool, chars int, now time.Time) bool {
	return MatchesConditionContext(r, ConditionInput{
		Client:       clientID,
		HasImage:     image,
		HasReasoning: reasoning,
		ContextChars: chars,
		Now:          now,
	})
}

// Preview uses an isolated engine. It cannot modify the live configuration,
// increment real counters or contact a provider.
func PreviewPrivacy(cfg model.AIPrivacyConfig, sample string) map[string]any {
	var preview Server
	preview.SetPrivacyConfig(cfg)
	data, _ := json.Marshal(sample)
	out, blocked, hits := preview.applyPrivacy(data)
	var value string
	if !blocked {
		_ = json.Unmarshal(out, &value)
	}
	return map[string]any{"blocked": blocked, "hits": hits, "value": value}
}

// applyPrivacy inspects JSON string values in payload (preserving JSON validity)
// and either blocks or redacts sensitive content according to active rules.
func (s *Server) applyPrivacy(payload []byte) (next []byte, blocked bool, matched []string) {
	if len(payload) == 0 {
		return payload, false, nil
	}
	s.privacy.mu.Lock()
	enabled := s.privacy.enabled
	action := s.privacy.action
	rules := make([]compiledPrivacyRule, len(s.privacy.rules))
	copy(rules, s.privacy.rules)
	if enabled {
		s.privacy.scanned++
	}
	s.privacy.mu.Unlock()

	if !enabled || len(rules) == 0 {
		return payload, false, nil
	}

	var doc any
	if err := json.Unmarshal(payload, &doc); err != nil {
		return payload, false, nil
	}

	hitSet := map[string]bool{}
	var walk func(v any) any
	walk = func(v any) any {
		switch x := v.(type) {
		case string:
			cur := x
			for _, rule := range rules {
				if rule.re.MatchString(cur) {
					hitSet[rule.name] = true
					if action == "redact" {
						cur = rule.re.ReplaceAllLiteralString(cur, "[REDACTED:"+rule.name+"]")
					}
				}
			}
			return cur
		case []any:
			for i := range x {
				x[i] = walk(x[i])
			}
			return x
		case map[string]any:
			for k, val := range x {
				// Never touch model/role/type metadata keys.
				if k == "model" || k == "role" || k == "type" {
					continue
				}
				x[k] = walk(val)
			}
			return x
		default:
			return v
		}
	}

	transformed := walk(doc)
	if len(hitSet) == 0 {
		return payload, false, nil
	}
	matched = make([]string, 0, len(hitSet))
	s.privacy.mu.Lock()
	if s.privacy.hits == nil {
		s.privacy.hits = make(map[string]int64)
	}
	for name := range hitSet {
		matched = append(matched, name)
		s.privacy.hits[name]++
	}
	if action == "block" {
		s.privacy.blocked++
		s.privacy.mu.Unlock()
		return payload, true, matched
	}
	s.privacy.redacted++
	s.privacy.mu.Unlock()

	out, err := json.Marshal(transformed)
	if err != nil {
		return payload, false, matched
	}
	return out, false, matched
}
