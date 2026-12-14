package service

import (
	"encoding/json"
	"errors"
	"slices"
	"strings"
)

// Only counts and change categories cross the API. Never publish node
// credentials, addresses, excluded interfaces or whitelist entries.
type DeviceConfigChanges struct {
	Restart     bool `json:"restart,omitempty"`
	Added       int  `json:"added"`
	Removed     int  `json:"removed"`
	Exits       int  `json:"exits"`
	AllowLists  int  `json:"allow_lists"`
	Protection  bool `json:"protection"`
	Order       bool `json:"order,omitempty"`
	Replacement bool `json:"replacement,omitempty"`
	Recovery    bool `json:"recovery,omitempty"`
	Unmanaged   bool `json:"unmanaged"`
}

type deviceBinding struct {
	exit, domains string
	precedence    int
}

// Compare the effective binding per address, including a change behind the
// same UID (subscription refresh), without treating display renames as moves.
func deviceBindings(snapshot *coreConfigSnapshot) (map[string]deviceBinding, error) {
	bindings := map[string]deviceBinding{}
	if snapshot == nil || snapshot.Manifest == nil || len(snapshot.Manifest.Sources) == 0 {
		return bindings, nil
	}
	policy := snapshot.Manifest.Policy
	if policy == nil {
		return nil, errors.New("missing device policy")
	}
	var config struct {
		Outbounds []map[string]any `json:"outbounds"`
		Endpoints []map[string]any `json:"endpoints"`
	}
	if err := json.Unmarshal(snapshot.Data, &config); err != nil {
		return nil, err
	}
	targets := map[string]map[string]any{}
	for _, out := range append(config.Outbounds, config.Endpoints...) {
		tag, _ := out["tag"].(string)
		delete(out, "tag")
		targets[tag] = out
	}
	devices, err := enabledDeviceRulesFrom(policy.Rules)
	if err != nil {
		return nil, err
	}
	for index, rule := range devices {
		var exit string
		for _, group := range policy.Collections {
			if group == nil || !group.Enabled || group.RouteRuleID != rule.ID {
				continue
			}
			tags, _ := targets[group.Name]["outbounds"].([]any)
			if len(tags) != 1 {
				return nil, errors.New("device policy needs one fixed exit")
			}
			tag, _ := tags[0].(string)
			if targets[tag] == nil || tag == "direct" {
				return nil, errors.New("device exit is missing")
			}
			data, err := json.Marshal(targets[tag])
			if err != nil {
				return nil, err
			}
			exit = group.NodeUIDs + ":" + coreConfigDigest(data)
			break
		}
		if exit == "" {
			return nil, errors.New("unbound device policy")
		}
		domains := slices.Sorted(slices.Values(rule.DirectDomains))
		for _, source := range rule.Values {
			bindings[source] = deviceBinding{exit, strings.Join(domains, "\n"), index}
		}
	}
	if len(bindings) != len(snapshot.Manifest.Sources) {
		return nil, errors.New("inconsistent device scope")
	}
	for _, source := range snapshot.Manifest.Sources {
		if _, ok := bindings[source]; !ok {
			return nil, errors.New("inconsistent device scope")
		}
	}
	return bindings, nil
}

func deviceConfigChanges(before, after *coreConfigSnapshot) (DeviceConfigChanges, error) {
	var diff DeviceConfigChanges
	if before != nil && (before.Manifest == nil || after.Manifest == nil) {
		diff.Unmanaged = coreConfigDigest(before.Data) != coreConfigDigest(after.Data)
	}
	old, err := deviceBindings(before)
	if err != nil {
		return diff, err
	}
	next, err := deviceBindings(after)
	if err != nil {
		return diff, err
	}
	for source, binding := range old {
		updated, ok := next[source]
		if !ok {
			diff.Removed++
			continue
		}
		// An IP/CIDR and a MAC can match the same host. Compare each
		// normalized source's position, even if rule IDs have not moved.
		if updated.precedence != binding.precedence {
			diff.Order = true
		}
		if updated.exit != binding.exit {
			diff.Exits++
		}
		if updated.domains != binding.domains {
			diff.AllowLists++
		}
	}
	for source := range next {
		if _, ok := old[source]; !ok {
			diff.Added++
		}
	}
	if len(old) > 0 && len(next) > 0 {
		diff.Order = diff.Order && diff.Added == 0 && diff.Removed == 0
		prev, err := configDeviceFakeIPCIDRs(before.Data)
		if err != nil {
			return diff, err
		}
		now, err := configDeviceFakeIPCIDRs(after.Data)
		if err != nil {
			return diff, err
		}
		diff.Protection = !slices.Equal(prev, now)
	}
	return diff, nil
}
