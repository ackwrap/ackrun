package service

import (
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"os"
	"slices"

	"github.com/ackwrap/ackrun/internal/logging"
)

// Preserve numeric options when filtering a runtime copy or comparing
// structural fields for a rule-only reload.
func decodeRuleDocument(data []byte) (map[string]any, error) {
	var config map[string]any
	decoder := json.NewDecoder(bytes.NewReader(data))
	decoder.UseNumber()
	if err := decoder.Decode(&config); err != nil {
		return nil, err
	}
	if config == nil || decoder.Decode(&struct{}{}) != io.EOF {
		return nil, errors.New("Expected a single core configuration object")
	}
	return config, nil
}

func hasRuleCondition(rule map[string]any, keys ...string) bool {
	for _, key := range keys {
		if !emptyRuleList(rule[key]) {
			return true
		}
	}
	return false
}

func hasProcessCondition(rule map[string]any) bool {
	return hasRuleCondition(rule, "process_name", "process_path", "process_path_regex")
}

// Keep the selected file and applied snapshot portable. Only the runtime
// copy drops desktop process policies. OpenWrt also needs the local services
// in the generated TUN exclusions, even when process-based routing is off.
func (svc *SingboxService) platformRuleConfig(data []byte) ([]byte, error) {
	return svc.platformRuleConfigFor(data, mobileOS())
}

func (svc *SingboxService) platformRuleConfigFor(data []byte, mobile bool) ([]byte, error) {
	if !mobile && (svc.dnsmasqSupported == nil || !svc.dnsmasqSupported()) {
		return data, nil
	}
	config, err := decodeRuleDocument(data)
	if err != nil {
		return nil, err
	}
	executable, _ := os.Executable()
	defaults := defaultBypassProcessNames(executable)
	route, _ := config["route"].(map[string]any)
	filter := platformRuleFilter{filteredSets: make(map[string]bool)}
	subscriptionsChanged, err := svc.configurePlatformSubscriptions(data, config, filter)
	if err != nil {
		return nil, err
	}
	changed := filter.inlineSets(route)
	for _, section := range []string{"route", "dns"} {
		block, _ := config[section].(map[string]any)
		rules, ok := block["rules"].([]any)
		if !ok {
			continue
		}
		kept := rules[:0]
		for _, raw := range rules {
			rule, _ := raw.(map[string]any)
			if !mobile && section == "route" && isPlainProcessBypass(rule) &&
				(rule["inbound"] == "tun-in" || stringListEquals(rule["inbound"], "tun-in")) {
				names := dnsRuleStringConditions(rule, "process_name")
				// Older applied snapshots use route-to-direct rather than
				// bypass for the same generated TUN process exclusions.
				if slices.Contains(names, "ackwrap") && slices.Contains(names, "ackwrap.exe") {
					kept = append(kept, raw)
					continue
				}
				own := names[:0]
				for _, name := range names {
					if slices.Contains(defaults, name) {
						own = append(own, name)
					}
				}
				if len(own) > 0 {
					if len(own) != len(names) {
						rule["process_name"] = own
						changed = true
					}
					kept = append(kept, raw)
					continue
				}
			}
			keep, filtered := filter.rule(rule)
			changed = changed || filtered
			if keep {
				kept = append(kept, raw)
			}
		}
		block["rules"] = kept
	}
	if !changed && !subscriptionsChanged {
		return data, nil
	}
	if changed {
		logging.Info("core.config", "Skipped desktop-only process rules for this platform")
	}
	return json.Marshal(config)
}

type platformRuleFilter struct {
	// Presence invalidates negated references. True removes the tag as
	// well; remote sets stay live for positive matches on future refreshes.
	filteredSets map[string]bool
}

// An inline set cannot be empty. Drop process-only sets and their references
// together, preserving any other tags referenced by the same rule.
func (f platformRuleFilter) inlineSets(route map[string]any) bool {
	sets, ok := route["rule_set"].([]any)
	if !ok {
		return false
	}
	kept := sets[:0]
	changed := false
	for _, raw := range sets {
		set, _ := raw.(map[string]any)
		children, _ := set["rules"].([]any)
		if rules, filtered := f.rules(children); filtered {
			changed = true
			for _, tag := range dnsRuleStringConditions(set, "tag") {
				f.filteredSets[tag] = len(rules) == 0
			}
			if len(rules) == 0 {
				continue
			}
			set["rules"] = rules
		}
		kept = append(kept, raw)
	}
	route["rule_set"] = kept
	return changed
}

func (f platformRuleFilter) rules(children []any) ([]any, bool) {
	kept := children[:0]
	changed := false
	for _, raw := range children {
		child, _ := raw.(map[string]any)
		keep, filtered := f.rule(child)
		changed = changed || filtered
		if keep {
			kept = append(kept, raw)
		}
	}
	return kept, changed
}

// Never strip a predicate and turn a conditional action into a catch-all.
// An OR can keep its independent branches; an AND needs every condition.
func (f platformRuleFilter) rule(rule map[string]any) (keep, changed bool) {
	if hasProcessCondition(rule) {
		return false, true
	}
	if len(f.filteredSets) > 0 {
		tags := dnsRuleStringConditions(rule, "rule_set")
		kept := tags[:0]
		for _, tag := range tags {
			if removed, filtered := f.filteredSets[tag]; filtered {
				changed = true
				if removed {
					continue
				}
			}
			kept = append(kept, tag)
		}
		if changed {
			if len(kept) == 0 || rule["invert"] == true {
				return false, true
			}
			if len(kept) != len(tags) {
				rule["rule_set"] = kept
			}
			return true, true
		}
	}
	if children, ok := rule["rules"].([]any); ok {
		kept, filtered := f.rules(children)
		if filtered {
			if len(kept) == 0 || rule["invert"] == true || len(kept) < len(children) && rule["mode"] != "or" {
				return false, true
			}
			rule["rules"] = kept
			return true, true
		}
	}
	return true, false
}
