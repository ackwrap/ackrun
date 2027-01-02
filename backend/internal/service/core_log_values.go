package service

import (
	"encoding/json"
	"net"
	"net/netip"
	"sort"
	"strings"
	"sync"

	"github.com/ackwrap/ackrun/internal/protocol/tsubasa"
)

// Only retain the values needed to sanitize output. The running policy,
// staged candidate and draining generations may all log concurrently.
type coreLogValues struct {
	mu      sync.RWMutex
	active  *coreSecrets
	sets    map[*coreSecrets]struct{}
	ordered coreSecrets
}

type coreSecrets []string

func (v *coreLogValues) add(data []byte) (func(bool), error) {
	var doc any
	if err := json.Unmarshal(data, &doc); err != nil {
		return nil, err
	}
	next := collectCoreSecrets(doc)
	v.mu.Lock()
	if v.sets == nil {
		v.sets = make(map[*coreSecrets]struct{})
	}
	previous := v.active
	v.sets[&next] = struct{}{}
	v.active = &next
	v.rebuildLocked()
	v.mu.Unlock()
	// Release the rejected candidate immediately or the old policy once
	// its last connection and background task have finished.
	return func(committed bool) {
		v.mu.Lock()
		defer v.mu.Unlock()
		if committed {
			delete(v.sets, previous)
		} else {
			delete(v.sets, &next)
			v.active = previous
		}
		v.rebuildLocked()
	}, nil
}

// A newly staged value may extend an old one. Always replace the longest
// value first, including when the two strings belong to different policies.
func (v *coreLogValues) rebuildLocked() {
	if len(v.sets) == 1 {
		v.ordered = *v.active
		return
	}
	seen := make(map[string]struct{})
	for set := range v.sets {
		for _, value := range *set {
			seen[value] = struct{}{}
		}
	}
	v.ordered = orderedSecrets(seen)
}

func collectCoreSecrets(doc any) coreSecrets {
	seen := make(map[string]struct{})
	addEndpoint := func(value string) {
		if value == "" {
			return
		}
		seen[value] = struct{}{}
		host, _, err := net.SplitHostPort(value)
		if err != nil {
			host = value
		}
		if host != "" {
			seen[host] = struct{}{}
		}
		if ip, err := netip.ParseAddr(host); err == nil {
			seen[ip.Unmap().String()] = struct{}{}
		}
	}
	var walk func(any, bool)
	walk = func(val any, sensitive bool) {
		switch item := val.(type) {
		case map[string]any:
			for key, child := range item {
				secret := sensitive || isSensitiveConfigField(key)
				switch strings.ToLower(key) {
				case "server", "server_name", "address", "host", "url", "control_url", "uuid", "public_key", "username", "obfs_param", "protocol_param":
					secret = true
				case "look_name":
					secret = true
					if names, ok := child.(string); ok && item["type"] == tsubasa.Type {
						for _, name := range tsubasa.SplitLookNames(names) {
							seen[name] = struct{}{}
						}
					}
				case "servers", "also":
					// DNS also uses servers for nested objects.
					if item["type"] == tsubasa.Type {
						for _, text := range stringListValue(child) {
							addEndpoint(text)
						}
					}
				}
				walk(child, secret)
			}
		case []any:
			for _, child := range item {
				walk(child, sensitive)
			}
		case []string:
			for _, child := range item {
				walk(child, sensitive)
			}
		case string:
			if sensitive && item != "" {
				seen[item] = struct{}{}
			}
		}
	}
	walk(doc, false)
	return orderedSecrets(seen)
}

func orderedSecrets(seen map[string]struct{}) coreSecrets {
	values := make(coreSecrets, 0, len(seen))
	for value := range seen {
		values = append(values, value)
	}
	sort.Slice(values, func(i, j int) bool { return len(values[i]) > len(values[j]) })
	return values
}

func (values coreSecrets) redact(line string) string {
	for _, value := range values {
		line = strings.ReplaceAll(line, value, "[REDACTED]")
	}
	return line
}

func embeddedDiagnostic(line string, config any) string {
	line = cleanLogLine(line)
	if v, ok := config.(*coreLogValues); ok {
		if v != nil {
			v.mu.RLock()
			values := v.ordered
			v.mu.RUnlock()
			line = values.redact(line)
		}
	} else {
		line = collectCoreSecrets(config).redact(line)
	}
	return strings.TrimSpace(line)
}
