package service

import (
	"bytes"

	"github.com/sagernet/sing-box/common/srs"
	"github.com/sagernet/sing-box/option"
	"github.com/sagernet/sing-box/route/rule"
	boxjson "github.com/sagernet/sing/common/json"
)

// Only Ackwrap subscriptions pass through this path. Geo assets and native
// third-party rule sets keep their own loaders.
func filterSubscriptionProcesses(data []byte, binary bool) ([]byte, error) {
	var source option.PlainRuleSetCompat
	var err error
	if binary {
		// Don't expand compressed IP/domain matchers unless a rewrite is needed.
		source, err = srs.Read(bytes.NewReader(data), false)
		if err != nil || !rule.HasHeadlessRule(source.Options.Rules, hasHeadlessProcess) {
			return data, err
		}
		source, err = srs.Read(bytes.NewReader(data), true)
	} else {
		if !bytes.Contains(data, []byte("process_")) && !bytes.Contains(data, []byte(`\u`)) {
			return data, nil
		}
		source, err = boxjson.UnmarshalExtended[option.PlainRuleSetCompat](data)
	}
	if err != nil {
		return nil, err
	}
	rules, changed := filterSubscriptionRules(source.Options.Rules)
	if !changed {
		return data, nil
	}
	source.Options.Rules = rules
	if !binary {
		return boxjson.Marshal(source)
	}
	var output bytes.Buffer
	if err := srs.Write(&output, source.Options, source.Version); err != nil {
		return nil, err
	}
	return output.Bytes(), nil
}

func hasHeadlessProcess(rule option.DefaultHeadlessRule) bool {
	return len(rule.ProcessName)+len(rule.ProcessPath)+len(rule.ProcessPathRegex) != 0
}

func filterSubscriptionRules(rules []option.HeadlessRule) ([]option.HeadlessRule, bool) {
	kept := rules[:0]
	changed := false
	for i := range rules {
		item := &rules[i]
		if hasHeadlessProcess(item.DefaultOptions) {
			changed = true
			continue
		}
		logical := &item.LogicalOptions
		if children, filtered := filterSubscriptionRules(logical.Rules); filtered {
			changed = true
			if len(children) == 0 || logical.Invert || len(children) < len(logical.Rules) && logical.Mode != "or" {
				continue
			}
			logical.Rules = children
		}
		kept = append(kept, *item)
	}
	return kept, changed
}
