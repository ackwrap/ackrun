//go:build linux && !android

package service

import (
	"fmt"
	"strings"
	"testing"
)

func TestCoreNetworkStatusComparesRecordedKernelRules(t *testing.T) {
	ids, err := normalizeManagedIPRuleIDs(managedIPRuleProfiles[2])
	if err != nil {
		t.Fatal(err)
	}
	lines := []string{"1: from all lookup 1234"}
	for _, id := range managedIPRuleProfiles[2] {
		rule, _ := managedIPRuleSpecByID(id)
		lines = append(lines, fmt.Sprintf("%d: %s", rule.priority, rule.line))
	}
	match := func(lines []string) bool {
		return matchesCoreTUNRules(parseIPRuleSnapshot(strings.Join(lines, "\n")), []string{"1234"}, ids)
	}
	if !match(lines) {
		t.Fatal("live rules did not match their normalized ownership record")
	}
	if match(lines[1:]) {
		t.Fatal("missing priority-one lookup was marked verified")
	}
	if match(append(lines, "9000: from all lookup 4321")) {
		t.Fatal("conflicting priority was marked verified")
	}
	if match(lines[:len(lines)-1]) {
		t.Fatal("missing fallback rule was marked verified")
	}
}
