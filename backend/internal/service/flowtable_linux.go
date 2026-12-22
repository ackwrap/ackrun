//go:build linux && !android

package service

import (
	"encoding/json"
	"errors"
	"fmt"
	"net/netip"
	"slices"
	"strings"
)

var errFlowtableConflict = errors.New("nftables flow offloading detected")

// Inventory every flowtable without reading unrelated TUN rules or set
// elements. An empty but valid inventory is different from a failed query.
func readNFTFlowtables(run func(string, ...string) ([]byte, error)) ([]byte, error) {
	data, err := run("", "-j", "list", "flowtables")
	if err != nil {
		return nil, fmt.Errorf("Could not list nftables flowtable offloading: %w", err)
	}
	return data, nil
}

func verifyNFTFlowtables(run func(string, ...string) ([]byte, error), sources []string) error {
	data, err := readNFTFlowtables(run)
	if err != nil {
		return err
	}
	return checkNFTFlowtables(data, sources)
}

// A flowtable inventory describes flow admission, not the connections already cached
// in a flowtable. In particular, removing a flow-add rule, excluding a source,
// or seeing zero rule counters does not establish that the fast path is empty.
// Only a disjoint address family is a sufficient proof here. MAC identities
// cover both families; an empty source list denotes the legacy whole-TUN guard.
func checkNFTFlowtables(data []byte, sources []string) error {
	v4, v6 := len(sources) == 0, len(sources) == 0
	if len(sources) > 0 {
		values, err := normalizeDeviceSources(sources)
		if err != nil {
			return err
		}
		cidrs, macs := splitDeviceSources(values)
		v4, v6 = len(macs) > 0, len(macs) > 0
		for _, cidr := range cidrs {
			prefix := netip.MustParsePrefix(cidr)
			v4 = v4 || prefix.Addr().Is4()
			v6 = v6 || prefix.Addr().Is6()
		}
	}
	scope := "the specified devices"
	if len(sources) == 0 {
		scope = "the current global TUN protection scope"
	}
	return checkFlowtableFamilies(data, v4, v6, scope)
}

func checkFlowtableFamilies(data []byte, v4, v6 bool, scope string) error {
	var state struct {
		NFTables []map[string]json.RawMessage `json:"nftables"`
	}
	if json.Unmarshal(data, &state) != nil || state.NFTables == nil {
		return fmt.Errorf("Could not parse currentable check for nftables status")
	}
	var conflicts []string
	for _, entry := range state.NFTables {
		raw, exists := entry["flowtable"]
		if !exists {
			continue
		}
		var table struct {
			Family string   `json:"family"`
			Table  string   `json:"table"`
			Name   string   `json:"name"`
			Dev    []string `json:"dev"`
			Flags  []string `json:"flags"`
		}
		if json.Unmarshal(raw, &table) != nil {
			return fmt.Errorf("Flowtable information is incomplete to confirm isolation from protection; please close the flow unloading and reload the firewall and try again")
		}
		if table.Family == "ip" && !v4 || table.Family == "ip6" && !v6 {
			continue
		}
		kind := "software flow offloading"
		if slices.Contains(table.Flags, "offload") {
			kind = "hardware flow offloading"
		} else if table.Family != "ip" && table.Family != "ip6" && table.Family != "inet" {
			kind = "unknown offloading scope"
		}
		devices := "unknown interfaces"
		if len(table.Dev) > 0 {
			devices = fmt.Sprintf("interfaces %q", table.Dev)
		}
		conflicts = append(conflicts, fmt.Sprintf("%q/%q/%q (%s, %s)", table.Family, table.Table, table.Name, kind, devices))
	}
	if len(conflicts) == 0 {
		return nil
	}
	return fmt.Errorf("%w: %s. Could not verify isolation from %s. Existing offloaded connections may bypass traffic protection. Changing match conditions or interface exclusions alone cannot verify isolation. Disable the affected flow offloading, reload the firewall, and try again", errFlowtableConflict, strings.Join(conflicts, ", "), scope)
}
