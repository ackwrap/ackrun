//go:build linux && !android

package service

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"slices"
	"strings"

	"github.com/ackwrap/acktier/pkg/types"

	"github.com/ackwrap/ackrun/internal/acktier"
	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/paths"
)

const (
	transitionGuardTable       = "ackwrap_transition"
	transitionGuardOwner       = "Ackwrap core transition guard v2"
	legacyTransitionGuardOwner = "Ackwrap core transition guard v1"
)

type nftTransitionGuard struct {
	run       func(input string, args ...string) ([]byte, error)
	statePath string
	offload   *fw4OffloadPause
}

func runCoreNFT(input string, args ...string) ([]byte, error) {
	ctx, cancel := context.WithTimeout(context.Background(), linuxNetworkCommandTimeout)
	defer cancel()
	cmd := exec.CommandContext(ctx, "nft", args...)
	cmd.Stdin = strings.NewReader(input)
	return cmd.CombinedOutput()
}

func newCoreTransitionGuard(p *paths.Paths) coreTransitionGuard {
	g := &nftTransitionGuard{statePath: p.CoreTransitionGuardPath(), run: runCoreNFT}
	g.offload = newFW4OffloadPause(p, g.run)
	return g
}

func (g *nftTransitionGuard) inspect(checkOffload bool) (present bool, flows []byte, err error) {
	present, err = ownedCoreTable(g.run, transitionGuardTable, transitionGuardOwner, legacyTransitionGuardOwner)
	if err == nil && checkOffload {
		flows, err = readNFTFlowtables(g.run)
	}
	return present, flows, err
}

func ownedCoreTable(run func(string, ...string) ([]byte, error), name string, owners ...string) (bool, error) {
	output, err := run("", "-j", "list", "tables")
	if err != nil {
		// Enable classifies a missing nft only when no recovery state is pending.
		return false, err
	}
	var ruleset struct {
		NFTables []struct {
			Table *struct {
				Family  string `json:"family"`
				Name    string `json:"name"`
				Comment string `json:"comment"`
			} `json:"table"`
		} `json:"nftables"`
	}
	if err := json.Unmarshal(output, &ruleset); err != nil || ruleset.NFTables == nil {
		return false, errors.New("Could not parse the nftables table list")
	}
	for _, object := range ruleset.NFTables {
		if table := object.Table; table != nil && table.Family == "inet" && table.Name == name {
			if !slices.Contains(owners, table.Comment) {
				return false, errors.New("The leak-proof list name is occupied by non-Ackwrap rules")
			}
			return true, nil
		}
	}
	return false, nil
}

func (g *nftTransitionGuard) Enable(sources, excluded []string, fakeIPs ...string) error {
	excluded, err := normalizeExcludedInterfaces(excluded)
	if err != nil {
		return err
	}
	pendingOffload := false
	if g.offload != nil {
		pendingOffload, err = g.offload.pending()
		if err != nil {
			return err
		}
	}
	_, markerErr := os.Stat(g.statePath)
	canSkip := os.IsNotExist(markerErr) && !pendingOffload
	present, rulesetData, err := g.inspect(true)
	if err != nil {
		if canSkip && (errors.Is(err, exec.ErrNotFound) || errors.Is(err, os.ErrNotExist)) {
			return fmt.Errorf("%w Not available: nft", errTransitionProtectionUnsupported)
		}
		return fmt.Errorf("Failed to check leakproofs: %w", err)
	}
	// Preserve both identities and pools through failed reloads and restarts.
	if data, err := os.ReadFile(g.statePath); err == nil {
		lines := strings.SplitN(strings.TrimSpace(string(data)), "\n", 2)
		switch lines[0] {
		case legacyTransitionGuardOwner:
			// Never narrow a legacy global guard while a transition is pending.
			sources = nil
			var previous []string
			if len(lines) == 2 && json.Unmarshal([]byte(lines[1]), &previous) != nil {
				return errors.New("The FakeIP record for restart protection is invalid")
			}
			fakeIPs = append(fakeIPs, previous...)
		case transitionGuardOwner:
			var previous transitionGuardPolicy
			if len(lines) != 2 || json.Unmarshal([]byte(lines[1]), &previous) != nil || previous.Sources == nil || previous.FakeIPs == nil {
				return errors.New("Reactivation of leak-proof equipment range is invalid.")
			}
			if len(previous.Sources) > 0 {
				if _, err := normalizeDeviceSources(previous.Sources); err != nil {
					return fmt.Errorf("The re-entry of the leak-proof equipment range is invalid: %w", err)
				}
			}
			if len(previous.Sources) == 0 || len(sources) == 0 {
				sources = nil
			} else {
				sources = appendUniqueStrings(sources, previous.Sources...)
			}
			fakeIPs = append(fakeIPs, previous.FakeIPs...)
		default:
			return errors.New("Reactivation of leak-proof record is invalid.")
		}
	} else if !os.IsNotExist(err) {
		return err
	} else if present {
		return errors.New("Reactivation of leak-proof meters but missing range records; denied coverage; first proceed with network repair")
	}
	if len(sources) > 0 {
		sources, err = normalizeDeviceSources(sources)
		if err != nil {
			return err
		}
	}
	fakeIPs, err = normalizeDeviceFakeIPCIDRs(fakeIPs...)
	if err != nil {
		return err
	}
	if flowErr := checkNFTFlowtables(rulesetData, sources); flowErr != nil || pendingOffload {
		if flowErr != nil && !errors.Is(flowErr, errFlowtableConflict) {
			return flowErr
		}
		if g.offload == nil {
			if canSkip && !present {
				return fmt.Errorf("%w: %v", errTransitionProtectionUnsupported, flowErr)
			}
			return flowErr
		}
		if err := g.offload.pause(rulesetData); err != nil {
			if errors.Is(err, errTransitionProtectionUnsupported) && flowErr != nil {
				err = errors.Join(err, flowErr)
			}
			if errors.Is(err, errTransitionProtectionUnsupported) && (!canSkip || present) {
				return fmt.Errorf("There are protections that cannot be Skipped: %v", err)
			}
			return err
		}
		// Reloads can change tables and handles. Re-check ownership and fast
		// paths before writing intent or stopping the still-running core.
		present, rulesetData, err = g.inspect(true)
		if err != nil {
			return err
		}
		if err := checkNFTFlowtables(rulesetData, sources); err != nil {
			return err
		}
	}
	policyData, _ := json.Marshal(transitionGuardPolicy{Sources: append([]string{}, sources...), FakeIPs: append([]string{}, fakeIPs...)})
	// Persist intent before the atomic nft operation. If Ackwrap exits after
	// installing the table, the next ready core can still remove it. Mixed-only,
	// unprivileged deployments never need to inspect the host firewall.
	if err := writeProtectionFile(g.statePath, []byte(transitionGuardOwner+"\n"+string(policyData)+"\n")); err != nil {
		return fmt.Errorf("Recording leak protection failed: %w", err)
	}
	rules := transitionGuardRules(present, excluded, fakeIPs...)
	if len(sources) > 0 {
		rules = transitionDeviceGuardRules(present, sources, excluded, fakeIPs...)
	}
	if _, err := g.run(rules, "-f", "-"); err != nil {
		// Do not log nft diagnostics: they may contain existing network data.
		return fmt.Errorf("Could not install the traffic protection rules atomically: %w", err)
	}
	if len(sources) > 0 {
		logging.Info("core.network_guard", "Installed temporary protection for %d device sources during core transition", len(sources))
	} else {
		logging.Info("core.network_guard", "Global TUN restarted protection (unequipped identity or old version not fully protected), maintained %d  Clear exclusion interface", len(excluded))
	}
	return nil
}

func transitionGuardRules(replace bool, excluded []string, fakeIPs ...string) string {
	var rules strings.Builder
	var ingressBypass, bypass strings.Builder
	for _, name := range excluded {
		// Match the same ingress interfaces as TUN exclude_interface. Only
		// replies may use the reverse exemption; unrelated egress stays guarded.
		fmt.Fprintf(&ingressBypass, "\t\tiifname %q return\n", name)
		fmt.Fprintf(&bypass, "\t\tiifname %q accept\n\t\toifname %q ct direction reply accept\n", name, name)
	}
	if replace {
		fmt.Fprintf(&rules, "delete table inet %s\n", transitionGuardTable)
	}
	// Hold new remote TCP connections before auto_redirect can send their SYN
	// to a closing listener. Retransmits can use the new listener once ready.
	// Leave router management, local destinations and excluded ingress alone.
	local4, local6 := deviceLocalNFTMatch("ip", fakeIPs...), deviceLocalNFTMatch("ip6", fakeIPs...)
	// No established-flow exemption in forward: cached DNS, existing TCP and
	// UDP sessions must not fall back to direct WAN access. The output mark is
	// assigned to sing-box sockets by auto_redirect and Ackwrap's controlled
	// download/DNS sockets, allowing startup without unlocking unrelated output.
	fmt.Fprintf(&rules, `table inet %s {
	comment "%s"
	chain ingress {
		type filter hook prerouting priority -199; policy accept;
		meta l4proto != tcp return
		tcp flags & (syn | ack) != syn return
		%s
		fib daddr type local return
		%s return
		%s return
		drop
	}
	chain forward {
		type filter hook forward priority -1; policy drop;
		%s
		meta l4proto { tcp, udp } th dport 53 drop
		meta l4proto { tcp, udp } ct original proto-dst 53 drop
		%s accept
		%s accept
	}
	chain output {
		type filter hook output priority 300; policy drop;
		oifname "lo" accept
		meta mark 0x%x accept
		oifname %q ip daddr %s ct original ip daddr %s accept
		oifname %q ip6 daddr %s ct original ip6 daddr %s accept
		ct direction reply accept
		icmpv6 type { nd-router-solicit, nd-router-advert, nd-neighbor-solicit, nd-neighbor-advert } accept
		ip daddr 255.255.255.255 udp sport 68 udp dport 67 accept
		ip6 daddr ff02::1:2 udp sport 546 udp dport 547 accept
		meta l4proto { tcp, udp } th dport 53 drop
		meta l4proto { tcp, udp } ct original proto-dst 53 drop
		%s accept
		%s accept
	}
}
`, transitionGuardTable, transitionGuardOwner, ingressBypass.String(), local4, local6,
		bypass.String(), local4, local6, defaultAutoRedirectMark,
		acktier.InterfaceName, types.OverlayIPv4Prefix, types.OverlayIPv4Prefix,
		acktier.InterfaceName, types.OverlayIPv6Prefix, types.OverlayIPv6Prefix,
		local4, local6)
	return rules.String()
}

func (g *nftTransitionGuard) Disable() error {
	return g.disable(false)
}

func (g *nftTransitionGuard) disable(force bool) error {
	if !force {
		if _, err := os.Stat(g.statePath); os.IsNotExist(err) {
			if g.offload != nil {
				return g.offload.restore()
			}
			return nil
		} else if err != nil {
			return err
		}
	}
	present, _, err := g.inspect(false)
	if err != nil {
		return err
	}
	if present {
		if _, err := g.run("", "delete", "table", "inet", transitionGuardTable); err != nil {
			return fmt.Errorf("Could not remove the Ackwrap traffic protection table: %w", err)
		}
	}
	if err := os.Remove(g.statePath); err != nil && !os.IsNotExist(err) {
		return err
	}
	if g.offload != nil {
		return g.offload.restore()
	}
	return nil
}
