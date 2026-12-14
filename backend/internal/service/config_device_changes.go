package service

import (
	"encoding/json"
	"errors"
	"maps"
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

func (changes DeviceConfigChanges) restartOnly() bool {
	return changes == (DeviceConfigChanges{Restart: true})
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
	digests := make(map[string]string)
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
			if tag == "" || tag == "direct" || targets[tag]["type"] == "direct" {
				return nil, errors.New("device exit is missing")
			}
			digest, err := deviceExitDigest(tag, targets, digests)
			if err != nil {
				return nil, err
			}
			exit = group.NodeUIDs + ":" + digest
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

// Resolve only the fixed node's dependency graph. Generated tags can be
// renamed or reused, so compare the referenced configurations in their place.
// An empty cached digest marks a node on the current path.
func deviceExitDigest(tag string, targets map[string]map[string]any, digests map[string]string) (string, error) {
	if digest, seen := digests[tag]; seen {
		if digest == "" {
			return "", errors.New("cyclic device exit dependency")
		}
		return digest, nil
	}
	target := maps.Clone(targets[tag])
	if target == nil || tag == "" {
		return "", errors.New("missing device exit dependency")
	}
	digests[tag] = ""
	for _, key := range []string{"detour", "default"} {
		if ref, _ := target[key].(string); ref != "" {
			digest, err := deviceExitDigest(ref, targets, digests)
			if err != nil {
				return "", err
			}
			target[key] = digest
		}
	}
	if members, ok := target["outbounds"].([]any); ok {
		resolved := make([]string, len(members))
		for i, member := range members {
			ref, _ := member.(string)
			digest, err := deviceExitDigest(ref, targets, digests)
			if err != nil {
				return "", err
			}
			resolved[i] = digest
		}
		target["outbounds"] = resolved
	}
	data, err := json.Marshal(target)
	if err != nil {
		return "", err
	}
	digests[tag] = coreConfigDigest(data)
	return digests[tag], nil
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
