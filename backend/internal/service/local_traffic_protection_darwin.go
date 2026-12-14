//go:build darwin && !ios

package service

import (
	"bytes"
	"context"
	"crypto/sha256"
	"errors"
	"fmt"
	"net/netip"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"

	"github.com/ackwrap/ackrun/internal/paths"
	"github.com/sagernet/sing/common/json"
	"golang.org/x/sys/unix"
)

type pfLocalTrafficFirewall struct {
	anchor    string
	tokenPath string
}

func newLocalTrafficFirewall(p *paths.Paths) localTrafficFirewall {
	id := sha256.Sum256([]byte(filepath.Clean(p.DataDir)))
	return pfLocalTrafficFirewall{
		anchor:    fmt.Sprintf("com.apple/000.ackwrap-%x", id[:8]),
		tokenPath: p.LocalTrafficProtectionPath() + ".pf-reference",
	}
}

const pfLocalTrafficBlock = "block drop quick all"

var (
	pfInterfaceName = regexp.MustCompile(`^utun[0-9]+$`)
	pfTokenLine     = regexp.MustCompile(`(?m)^Token\s*:\s*([0-9]+)\s*$`)
)

func runLocalTrafficPF(input string, args ...string) (string, error) {
	ctx, cancel := context.WithTimeout(context.Background(), 6*time.Second)
	defer cancel()
	command := exec.CommandContext(ctx, "/sbin/pfctl", args...)
	command.Stdin = strings.NewReader(input)
	var output []byte
	var err error
	if len(args) == 1 && args[0] == "-E" {
		output, err = command.CombinedOutput() // The PF reference token can be on stderr.
	} else {
		output, err = command.Output()
	}
	if err != nil {
		// PF diagnostics can quote addresses or rules. Do not surface them.
		return "", errors.New("MacOS PF operation failed, check administrator privileges and firewall status")
	}
	return strings.TrimSpace(string(output)), nil
}

func (g pfLocalTrafficFirewall) verifyAnchorPosition() error {
	root, err := runLocalTrafficPF("", "-sr")
	if err != nil {
		return err
	}
	// Use only the system's existing wildcard hook. Never replace the root
	// ruleset, and reject a competing earlier hook rather than claiming cover.
	reached := false
	for _, line := range strings.Split(root, "\n") {
		line = strings.TrimSpace(line)
		if line == `anchor "com.apple/*" all` {
			reached = true
			break
		}
		if line != "" && !strings.HasPrefix(line, "scrub") {
			break
		}
	}
	if !reached {
		return errors.New("MacOS PF Lack of a verifiable system firewall entrance")
	}
	anchors, err := runLocalTrafficPF("", "-a", "com.apple", "-s", "Anchors")
	if err != nil {
		return err
	}
	name := strings.TrimPrefix(g.anchor, "com.apple/")
	for _, line := range strings.Split(anchors, "\n") {
		peer := strings.TrimPrefix(strings.TrimSpace(line), "com.apple/")
		if peer != "" && peer != name && (peer < name || strings.HasPrefix(peer, "000.ackwrap-")) {
			return errors.New("MacOS PF has other priority matching rules that do not confirm the interruption")
		}
	}
	interfaces, err := runLocalTrafficPF("", "-s", "Interfaces", "-v")
	if err != nil {
		return err
	}
	for _, line := range strings.Split(interfaces, "\n") {
		if strings.Contains(line, "(skip)") && !strings.HasPrefix(strings.TrimSpace(line), "lo0 ") {
			return errors.New("MacOS PF has an interface that skips the filter and cannot confirm the breakup")
		}
	}
	return nil
}

func (g pfLocalTrafficFirewall) IsInstalled() (bool, error) {
	rules, err := runLocalTrafficPF("", "-a", g.anchor, "-sr")
	if err != nil || rules == "" {
		return false, err
	}
	if !strings.HasSuffix(rules, pfLocalTrafficBlock) {
		return false, errors.New("MacOS PF has changed the block rules.")
	}
	info, err := runLocalTrafficPF("", "-si")
	if err != nil || !strings.HasPrefix(info, "Status: Enabled") {
		return false, errors.New("MacOS PF not enabled")
	}
	if err := g.verifyAnchorPosition(); err != nil {
		return false, err
	}
	return true, nil
}

func pfLocalTrafficBootID() (string, error) {
	raw, err := unix.SysctlRaw("kern.boottime")
	if err != nil {
		return "", errors.New("Could not read macOS startup identifier")
	}
	return fmt.Sprintf("%x", sha256.Sum256(raw)), nil
}

func (g pfLocalTrafficFirewall) reference(boot string) (string, error) {
	raw, err := os.ReadFile(g.tokenPath)
	if errors.Is(err, os.ErrNotExist) {
		return "", nil
	}
	if err != nil {
		return "", errors.New("Could not read Ackwrap PF reference")
	}
	fields := strings.Fields(string(raw))
	if len(fields) != 2 {
		return "", errors.New("The PF citation record for Ackwrap is invalid")
	}
	if fields[0] != boot {
		return "", nil
	}
	if _, err := strconv.ParseUint(fields[1], 10, 64); err != nil {
		return "", errors.New("The PF citation record for Ackwrap is invalid")
	}
	return fields[1], nil
}

func (g pfLocalTrafficFirewall) Apply(config []byte, allowTunnel bool, lan []netip.Prefix) error {
	if os.Geteuid() != 0 {
		return errors.New("MacOS traffic protection requires admin privileges")
	}
	peers, err := pfLocalTrafficPeers(config)
	if err != nil {
		return err
	}
	var tunnel string
	var addresses []netip.Prefix
	if allowTunnel {
		iface, prefixes, err := localTrafficTunnel(config)
		if err != nil {
			return err
		}
		if !pfInterfaceName.MatchString(iface.Name) {
			return errors.New("Not verified MacOS interface")
		}
		tunnel, addresses = iface.Name, prefixes
	}
	boot, err := pfLocalTrafficBootID()
	if err != nil {
		return err
	}
	token, err := g.reference(boot)
	if err != nil {
		return err
	}
	if err := g.verifyAnchorPosition(); err != nil {
		return err
	}
	if token == "" {
		// PF evaluates old states before new rules. Do not flush unrelated
		// firewall states, and don't claim protection when they may bypass it.
		states, err := runLocalTrafficPF("", "-s", "states")
		if err != nil {
			return err
		}
		if states != "" {
			return errors.New("MacOS PF has other connections that cannot be safely activated to protect from leaks")
		}
	}
	rules := pfLocalTrafficRules(tunnel, addresses, peers, lan)
	if _, err := runLocalTrafficPF(rules, "-n", "-a", g.anchor, "-f", "-"); err != nil {
		return err
	}
	if _, err := runLocalTrafficPF(rules, "-a", g.anchor, "-f", "-"); err != nil {
		return err
	}
	if token != "" {
		return nil
	}
	output, err := runLocalTrafficPF("", "-E")
	if err != nil {
		return err
	}
	match := pfTokenLine.FindStringSubmatch(output)
	if match == nil {
		return errors.New("Could not verify PF reference for Ackwrap")
	}
	if err := writePrivateStateFile(g.tokenPath, []byte(boot+" "+match[1]+"\n")); err != nil {
		// Keep the filtering rules but don't leak an untracked PF reference.
		_, releaseErr := runLocalTrafficPF("", "-X", match[1])
		return errors.Join(errors.New("Could not save the PF reference for Ackwrap"), releaseErr)
	}
	return nil
}

// PF pins upstream exceptions to literal addresses and ports.
func (pfLocalTrafficFirewall) canReusePeers(previous, next []byte) bool {
	a, err := pfLocalTrafficPeers(previous)
	if err != nil {
		return false
	}
	b, err := pfLocalTrafficPeers(next)
	if err != nil {
		return false
	}
	slices.SortFunc(a, netip.AddrPort.Compare)
	slices.SortFunc(b, netip.AddrPort.Compare)
	return slices.Equal(a, b)
}

func pfLocalTrafficPeers(config []byte) ([]netip.AddrPort, error) {
	var options struct {
		Outbounds []struct {
			Server string `json:"server"`
			Port   uint16 `json:"server_port"`
			Detour string `json:"detour"`
		} `json:"outbounds"`
	}
	if err := json.Unmarshal(config, &options); err != nil {
		return nil, errors.New("Cannot read to replace upstream configuration")
	}
	seen := make(map[netip.AddrPort]bool)
	var peers []netip.AddrPort
	for _, outbound := range options.Outbounds {
		if outbound.Server == "" || outbound.Detour != "" {
			continue
		}
		address, err := netip.ParseAddr(outbound.Server)
		if err != nil || address.Zone() != "" || !address.IsGlobalUnicast() || outbound.Port == 0 {
			return nil, errors.New("MacOS traffic protection requires the use of a clear agent upstream IP and port")
		}
		peer := netip.AddrPortFrom(address.Unmap(), outbound.Port)
		if !seen[peer] {
			peers = append(peers, peer)
			seen[peer] = true
		}
	}
	if len(peers) == 0 {
		return nil, errors.New("MACOS Flow-proof upstream no released agent")
	}
	return peers, nil
}

func pfLocalTrafficRules(tunnel string, addresses []netip.Prefix, peers []netip.AddrPort, lan []netip.Prefix) string {
	var rules bytes.Buffer
	rules.WriteString(`pass quick on lo0 all no state
pass quick inet proto udp from any port 68 to any port 67 no state
pass quick inet proto udp from any port 67 to any port 68 no state
pass quick inet6 proto udp from any port 546 to any port 547 no state
pass quick inet6 proto udp from any port 547 to any port 546 no state
pass quick inet6 proto ipv6-icmp all icmp6-type { 133, 134, 135, 136 } no state
`)
	family := func(address netip.Addr) string {
		if address.Is4() {
			return "inet"
		}
		return "inet6"
	}
	for _, prefix := range addresses {
		address := prefix.Addr()
		fmt.Fprintf(&rules, "pass out quick on %s %s from %s to any no state\n", tunnel, family(address), address)
		fmt.Fprintf(&rules, "pass in quick on %s %s from any to %s no state\n", tunnel, family(address), address)
	}
	for _, peer := range peers {
		fmt.Fprintf(&rules, "pass out quick %s proto { tcp, udp } from any to %s port %d user 0 no state\n", family(peer.Addr()), peer.Addr(), peer.Port())
		fmt.Fprintf(&rules, "pass in quick %s proto { tcp, udp } from %s port %d to any no state\n", family(peer.Addr()), peer.Addr(), peer.Port())
	}
	rules.WriteString(`block drop out quick proto { tcp, udp } from any to any port { 53, 853 }
block drop in quick proto { tcp, udp } from any port { 53, 853 } to any
`)
	for _, ipv4 := range []bool{true, false} {
		var prefixes []string
		for _, prefix := range lan {
			if prefix.Addr().Is4() == ipv4 {
				prefixes = append(prefixes, prefix.String())
			}
		}
		if len(prefixes) == 0 {
			continue
		}
		addressFamily := "inet6"
		if ipv4 {
			addressFamily = "inet"
		}
		group := strings.Join(prefixes, ", ")
		fmt.Fprintf(&rules, "pass out quick %s from any to { %s } no state\n", addressFamily, group)
		fmt.Fprintf(&rules, "pass in quick %s from { %s } to any no state\n", addressFamily, group)
	}
	rules.WriteString(pfLocalTrafficBlock + "\n")
	return rules.String()
}

func (g pfLocalTrafficFirewall) Remove() error {
	boot, err := pfLocalTrafficBootID()
	if err != nil {
		return err
	}
	token, err := g.reference(boot)
	if err != nil {
		return err
	}
	if _, err := runLocalTrafficPF("", "-a", g.anchor, "-F", "rules"); err != nil {
		return err
	}
	if token != "" {
		if _, err := runLocalTrafficPF("", "-X", token); err != nil {
			return err
		}
	}
	if err := os.Remove(g.tokenPath); err != nil && !errors.Is(err, os.ErrNotExist) {
		return errors.New("Could not clear PF reference log for Ackwrap")
	}
	return nil
}
