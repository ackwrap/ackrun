//go:build linux && !android

package service

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"net/netip"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"

	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/paths"
)

const deviceProtectionTable = "ackwrap_device_protection"
const deviceProtectionOwner = "Ackwrap device protection v3"
const localDeviceProtectionOwner = "Ackwrap device protection v2"
const legacyDeviceProtectionOwner = "Ackwrap device protection v1"
const deviceProtectionInclude = "/usr/share/nftables.d/ruleset-pre/30-ackwrap-protection.nft"

type nftDeviceProtection struct {
	path      string
	supported func() bool
	bootCheck func() error
	run       func(string, ...string) ([]byte, error)
	ipRun     func(...string) ([]byte, error)
}

func newDeviceProtection(p *paths.Paths) deviceProtectionFirewall {
	return &nftDeviceProtection{path: p.DeviceProtectionRulesPath(), supported: func() bool {
		data, err := os.ReadFile(deviceProtectionInclude)
		return platformSupportsDNSMasqTakeover() && err == nil && strings.Contains(string(data), `include "/etc/ackwrap-protection/*.nft"`)
	}, bootCheck: func() error {
		ctx, cancel := context.WithTimeout(context.Background(), linuxNetworkCommandTimeout)
		defer cancel()
		data, err := exec.CommandContext(ctx, "fw4", "print").CombinedOutput()
		if err != nil {
			return fmt.Errorf("Could not check fw4 load configuration: %w", err)
		}
		if !strings.Contains(string(data), `include "`+deviceProtectionInclude+`"`) {
			return fmt.Errorf("fw4 did not load the device protection file. Enable automatic firewall includes")
		}
		if strings.Contains(string(data), "flowtable ") {
			return fmt.Errorf("fw4 opener configuration with flow unmounted flow cannot confirm isolation from specified equipment; please close the associated software/hardware flow offload and load the firewall")
		}
		return nil
	}, run: runDeviceProtectionNFT}
}

func runDeviceProtectionNFT(input string, args ...string) ([]byte, error) {
	ctx, cancel := context.WithTimeout(context.Background(), linuxNetworkCommandTimeout)
	defer cancel()
	cmd := exec.CommandContext(ctx, "nft", args...)
	if input != "" && slices.Contains(args, "-j") {
		// nft 1.0.9 tries JSON before native syntax with --json. A pipe
		// loses the bytes consumed by the first parser on large rulesets.
		// Keep the exact validated batch seekable without leaving a named
		// rules file or replacing the atomic --echo with a later listing.
		batch, err := os.CreateTemp("", "ackwrap-nft-*")
		if err != nil {
			return nil, err
		}
		defer batch.Close()
		if err = os.Remove(batch.Name()); err != nil {
			return nil, err
		}
		if _, err = batch.WriteString(input); err != nil {
			return nil, err
		}
		if _, err = batch.Seek(0, 0); err != nil {
			return nil, err
		}
		cmd.Stdin = batch
	} else {
		cmd.Stdin = strings.NewReader(input)
	}
	return cmd.CombinedOutput()
}

func (g *nftDeviceProtection) Supported() bool { return g.supported() }

func protectionSources(values []string) ([]string, error) {
	values, err := normalizeDeviceSources(values)
	if err != nil {
		return nil, err
	}
	slices.Sort(values)
	return values, nil
}

func deviceProtectionRules(values, excluded []string, fakeIPs ...string) (string, string, error) {
	return renderDeviceProtectionRules(values, deviceProtectionOwner, excluded, fakeIPs...)
}

// Match the incoming interface before either MAC capture pass or DNS NAT.
// An excluded egress must never let an original LAN connection escape.
func writeDeviceIngressExclusions(b *strings.Builder, excluded []string) {
	for _, name := range excluded {
		fmt.Fprintf(b, " iifname %q counter return\n", name)
	}
}

// Previous formats are retained to validate and safely upgrade installed policies.
func renderDeviceProtectionRules(values []string, version string, excluded []string, fakeIPs ...string) (string, string, error) {
	values, err := protectionSources(values)
	if err != nil {
		return "", "", err
	}
	excluded, err = normalizeExcludedInterfaces(excluded)
	if err != nil {
		return "", "", err
	}
	interfaceData, _ := json.Marshal(excluded)
	data, _ := json.Marshal(values)
	fakeIPs, err = normalizeDeviceFakeIPCIDRs(fakeIPs...)
	if err != nil {
		return "", "", err
	}
	fakeData, _ := json.Marshal(fakeIPs)
	digestData := data
	if version != legacyDeviceProtectionOwner {
		digestData = append(append([]byte{}, data...), fakeData...)
	}
	if version == deviceProtectionOwner {
		digestData = append(digestData, interfaceData...)
	}
	owner := fmt.Sprintf("%s %x", version, sha256.Sum256(digestData))
	cidrs, macs := splitDeviceSources(values)
	if len(macs) > 0 && version != deviceProtectionOwner {
		return "", "", fmt.Errorf("MAC-based protection requires the current device protection format")
	}
	var b strings.Builder
	fmt.Fprintf(&b, "# %s\n# sources %s\n", version, data)
	if version != legacyDeviceProtectionOwner {
		fmt.Fprintf(&b, "# fakeip %s\n", fakeData)
	}
	if version == deviceProtectionOwner {
		fmt.Fprintf(&b, "# interfaces %s\n", interfaceData)
	}
	// Idempotent in a single nft transaction, including fw4 reloads and boots.
	fmt.Fprintf(&b, "add table inet %s\ndelete table inet %s\ntable inet %s {\n comment %q\n", deviceProtectionTable, deviceProtectionTable, deviceProtectionTable, owner)
	if len(macs) > 0 {
		b.WriteString(deviceMACNFTChain(macs, fakeIPs, excluded))
	}
	b.WriteString(" chain forward {\n type filter hook forward priority -5; policy accept;\n")
	if version == deviceProtectionOwner {
		for _, name := range excluded {
			fmt.Fprintf(&b, " iifname %q counter return\n", name)
			fmt.Fprintf(&b, " oifname %q ct direction reply counter return\n", name)
		}
	}
	for _, mac := range macs {
		// Port 1056 alone does not prove a local redirect: an older DNAT may
		// point at a LAN resolver using that port. DNS is never forward-exempt.
		fmt.Fprintf(&b, " ether saddr %s meta l4proto { tcp, udp } th dport 53 counter drop\n", mac)
		fmt.Fprintf(&b, " ether saddr %s meta l4proto { tcp, udp } ct original proto-dst 53 counter drop\n", mac)
		for _, family := range []string{"ip", "ip6"} {
			fmt.Fprintf(&b, " ether saddr %s %s counter return\n", mac, deviceLocalNFTMatch(family, fakeIPs...))
		}
		fmt.Fprintf(&b, " ether saddr %s counter drop\n", mac)
	}
	for _, value := range cidrs {
		family := "ip"
		if netip.MustParsePrefix(value).Addr().Is6() {
			family = "ip6"
		}
		if version != legacyDeviceProtectionOwner {
			// Existing conntrack DNS may predate our redirect. Never exempt it
			// just because the old resolver is on the LAN.
			fmt.Fprintf(&b, " %s saddr %s meta l4proto { tcp, udp } th dport 53 counter drop\n", family, value)
			fmt.Fprintf(&b, " %s saddr %s meta l4proto { tcp, udp } ct original proto-dst 53 counter drop\n", family, value)
			fmt.Fprintf(&b, " %s saddr %s %s counter return\n", family, value, deviceLocalNFTMatch(family, fakeIPs...))
		}
		fmt.Fprintf(&b, " %s saddr %s oifname != \"tun0\" counter drop\n", family, value)
	}
	b.WriteString(" }\n chain input {\n type filter hook input priority -5; policy accept;\n")
	if len(macs) > 0 {
		// Excluded links never participate in capture. A stale DNAT or
		// mark on such a link must not grant access to the MAC listeners.
		for _, name := range excluded {
			fmt.Fprintf(&b, " iifname %q meta l4proto { tcp, udp } th dport { %d, %d } counter drop\n", name, deviceMACPort, deviceMACDNSPort)
		}
		fmt.Fprintf(&b, " meta mark %s counter return\n", deviceMACMark)
		for _, mac := range macs {
			fmt.Fprintf(&b, " ether saddr %s meta l4proto { tcp, udp } ct original proto-dst 53 th dport %d counter return\n", mac, deviceMACDNSPort)
		}
		fmt.Fprintf(&b, " meta l4proto { tcp, udp } th dport { %d, %d } counter drop\n", deviceMACPort, deviceMACDNSPort)
	}
	if version == deviceProtectionOwner {
		writeDeviceIngressExclusions(&b, excluded)
	}
	for _, value := range cidrs {
		family := "ip"
		if netip.MustParsePrefix(value).Addr().Is6() {
			family = "ip6"
		}
		// Also reject established DNS flows created before takeover. Existing
		// conntrack NAT mappings are not rewritten by a new prerouting NAT rule.
		fmt.Fprintf(&b, " %s saddr %s meta l4proto { tcp, udp } th dport 53 counter drop\n", family, value)
		fmt.Fprintf(&b, " %s saddr %s meta l4proto { tcp, udp } ct original proto-dst 53 th dport != %d counter drop\n", family, value, deviceDNSPort)
	}
	b.WriteString(" }\n chain prerouting {\n type nat hook prerouting priority -191; policy accept;\n")
	if version == deviceProtectionOwner {
		writeDeviceIngressExclusions(&b, excluded)
	}
	if len(macs) > 0 {
		fmt.Fprintf(&b, " meta mark %s counter return\n", deviceMACMark)
		for _, mac := range macs {
			for _, protocol := range []string{"tcp", "udp"} {
				fmt.Fprintf(&b, " ether saddr %s %s dport 53 redirect to :%d\n", mac, protocol, deviceMACDNSPort)
			}
		}
	}
	for _, value := range cidrs {
		family := "ip"
		if netip.MustParsePrefix(value).Addr().Is6() {
			family = "ip6"
		}
		for _, protocol := range []string{"tcp", "udp"} {
			fmt.Fprintf(&b, " %s saddr %s %s dport 53 redirect to :%d\n", family, value, protocol, deviceDNSPort)
		}
	}
	b.WriteString(" }\n}\n")
	return b.String(), owner, nil
}

func (g *nftDeviceProtection) Sources() ([]string, error) {
	sources, _, _, err := g.readPolicy()
	return sources, err
}

func (g *nftDeviceProtection) FakeIPCIDRs() ([]string, error) {
	_, fakeIPs, _, err := g.readPolicy()
	return fakeIPs, err
}

func (g *nftDeviceProtection) readPolicy() ([]string, []string, []string, error) {
	data, err := os.ReadFile(g.path)
	if os.IsNotExist(err) {
		return nil, nil, nil, nil
	}
	if err != nil {
		return nil, nil, nil, err
	}
	lines := strings.SplitN(string(data), "\n", 5)
	if len(lines) != 5 || !strings.HasPrefix(lines[1], "# sources ") {
		return nil, nil, nil, fmt.Errorf("The device protection state file is corrupt. Protection remains enabled")
	}
	version := strings.TrimPrefix(lines[0], "# ")
	if version != deviceProtectionOwner && version != localDeviceProtectionOwner && version != legacyDeviceProtectionOwner {
		return nil, nil, nil, fmt.Errorf("The device protection state file has an invalid version")
	}
	var values, fakeIPs, excluded []string
	if err := json.Unmarshal([]byte(strings.TrimPrefix(lines[1], "# sources ")), &values); err != nil {
		return nil, nil, nil, fmt.Errorf("The equipment's leak-proof source log is invalid.")
	}
	if version != legacyDeviceProtectionOwner {
		if !strings.HasPrefix(lines[2], "# fakeip ") || json.Unmarshal([]byte(strings.TrimPrefix(lines[2], "# fakeip ")), &fakeIPs) != nil {
			return nil, nil, nil, fmt.Errorf("FakeIP record invalid")
		}
	}
	if version == deviceProtectionOwner {
		if !strings.HasPrefix(lines[3], "# interfaces ") || json.Unmarshal([]byte(strings.TrimPrefix(lines[3], "# interfaces ")), &excluded) != nil {
			return nil, nil, nil, fmt.Errorf("The device protection interface exclusion record is invalid")
		}
	}
	rules, _, err := renderDeviceProtectionRules(values, version, excluded, fakeIPs...)
	if err != nil {
		return nil, nil, nil, err
	}
	if !bytes.Equal(data, []byte(rules)) {
		return nil, nil, nil, fmt.Errorf("Enduring rules for equipment protection from leakage are inconsistent with source records")
	}
	values, err = protectionSources(values)
	return values, fakeIPs, excluded, err
}

func (g *nftDeviceProtection) inspectOwner() (string, error) {
	data, err := g.run("", "-j", "list", "tables")
	if err != nil {
		return "", fmt.Errorf("Unable to read the device's leakproof rules. Check the nftables and permissions: %w", err)
	}
	var state struct {
		NFTables []struct {
			Table *struct{ Family, Name, Comment string } `json:"table"`
		} `json:"nftables"`
	}
	if err := json.Unmarshal(data, &state); err != nil || state.NFTables == nil {
		return "", fmt.Errorf("Could not parse device protection rules")
	}
	for _, entry := range state.NFTables {
		if table := entry.Table; table != nil && table.Family == "inet" && table.Name == deviceProtectionTable {
			if !strings.HasPrefix(table.Comment, deviceProtectionOwner+" ") && !strings.HasPrefix(table.Comment, localDeviceProtectionOwner+" ") && !strings.HasPrefix(table.Comment, legacyDeviceProtectionOwner+" ") {
				return "", fmt.Errorf("Equipment leak-proofing forms were occupied by other procedures")
			}
			return table.Comment, nil
		}
	}
	return "", nil
}

func (g *nftDeviceProtection) VerifyDisabled() error {
	if !g.Supported() {
		return nil
	}
	owner, err := g.inspectOwner()
	if err != nil {
		return err
	}
	if owner != "" {
		return fmt.Errorf("There are still leak-proof rules in the kernel. Re-enactment or release of residual protection.")
	}
	return nil
}

func (g *nftDeviceProtection) Verify(values, excluded []string, fakeIPs ...string) error {
	var err error
	excluded, err = normalizeExcludedInterfaces(excluded)
	if err != nil {
		return err
	}
	values, err = protectionSources(values)
	if err != nil {
		return err
	}
	if !g.Supported() {
		return fmt.Errorf("Device protection requires OpenWrt fw4 and an up-to-date Ackwrap firewall include")
	}
	if g.bootCheck != nil {
		if err := g.bootCheck(); err != nil {
			return err
		}
	}
	previous, err := g.FakeIPCIDRs()
	if err != nil {
		return err
	}
	rules, expected, err := deviceProtectionRules(values, excluded, append(previous, fakeIPs...)...)
	if err != nil {
		return err
	}
	data, err := os.ReadFile(g.path)
	if err != nil || !bytes.Equal(data, []byte(rules)) {
		return fmt.Errorf("Enduring rules for equipment protection from leakage are not synchronized")
	}
	return g.verifyInstalled(values, excluded, expected)
}

func (g *nftDeviceProtection) verifyInstalled(values, excluded []string, expected string) error {
	if err := verifyNFTFlowtables(g.run, values); err != nil {
		return err
	}
	_, macs := splitDeviceSources(values)
	expectedCount := len(values)*8 + len(excluded)*4
	if len(macs) > 0 {
		expectedCount = 0 // MAC policies are verified below against the full recorded table.
		if err := g.macRoutes("verify"); err != nil {
			return err
		}
	}
	return g.verifyKernelPolicy(expected, expectedCount)
}

func (g *nftDeviceProtection) Apply(values, excluded []string, fakeIPs ...string) error {
	return g.apply(values, excluded, true, fakeIPs...)
}

// The transition guard must still be in place. Keep the wider durable
// policy until the smaller kernel policy and its MAC routes are verified.
func (g *nftDeviceProtection) Narrow(values, excluded []string, fakeIPs ...string) error {
	bootPolicy, err := os.ReadFile(g.path)
	if err != nil {
		return err
	}
	previous, err := g.Sources()
	if err != nil {
		return err
	}
	for _, value := range values {
		if !slices.Contains(previous, value) {
			return errors.New("Shrink-proof leaks can't introduce unprotected sources.")
		}
	}
	if err := g.apply(values, excluded, false, fakeIPs...); err != nil {
		// A late error (directory sync or concurrent fw4 reload) can happen
		// after replacing the file. Keep the broader policy for recovery.
		if current, readErr := os.ReadFile(g.path); readErr != nil || !bytes.Equal(current, bootPolicy) {
			err = errors.Join(err, writeProtectionFile(g.path, bootPolicy))
		}
		return err
	}
	return nil
}

func (g *nftDeviceProtection) apply(values, excluded []string, durableFirst bool, fakeIPs ...string) error {
	values, err := protectionSources(values)
	if err != nil {
		return err
	}
	if !g.Supported() {
		return fmt.Errorf("Device protection requires OpenWrt fw4 and an up-to-date Ackwrap firewall include")
	}
	if g.bootCheck != nil {
		if err := g.bootCheck(); err != nil {
			return err
		}
	}
	if _, err := g.inspectOwner(); err != nil {
		return err
	}
	if err := verifyNFTFlowtables(g.run, values); err != nil {
		return err
	}
	previous, err := g.FakeIPCIDRs()
	if err != nil {
		return err
	}
	fakeIPs = append(previous, fakeIPs...)
	rules, owner, err := deviceProtectionRules(values, excluded, fakeIPs...)
	if err != nil {
		return err
	}
	if _, err := g.run(rules, "-c", "-f", "-"); err != nil {
		if _, macs := splitDeviceSources(values); len(macs) > 0 {
			return fmt.Errorf("MAC device rule validation failed. Check nftables TPROXY support (OpenWrt: kmod-nft-tproxy): %w", err)
		}
		return fmt.Errorf("The equipment leak control rules failed to verify: %w", err)
	}
	// Durable intent precedes activation. A failed apply retains the intended
	// boot policy, and must never be reported as an enabled/healthy switch.
	if durableFirst {
		if err := writeProtectionFile(g.path, []byte(rules)); err != nil {
			return err
		}
	}
	echo, err := g.run(rules, "-j", "-e", "-f", "-")
	if err != nil {
		return fmt.Errorf("The installation of the equipment leak-proof rules failed, and a permanent blockage record has been kept: %w", err)
	}
	if err := g.recordKernelPolicy(echo, owner); err != nil {
		return fmt.Errorf("Device protection was installed. Recording the kernel rule verification baseline failed: %w", err)
	}
	if _, macs := splitDeviceSources(values); len(macs) > 0 {
		if err := g.macRoutes("apply"); err != nil {
			return err
		}
		logging.Info("device_protection.mac", "Installed traffic and DNS rules for %d MAC addresses", len(macs))
	} else if err := g.macRoutes("remove"); err != nil {
		return err
	}
	if !durableFirst {
		if err := g.verifyInstalled(values, excluded, owner); err != nil {
			return err
		}
		if err := writeProtectionFile(g.path, []byte(rules)); err != nil {
			return err
		}
	}
	return g.Verify(values, excluded, fakeIPs...)
}

func (g *nftDeviceProtection) Disable() error {
	if _, err := g.Sources(); err != nil {
		return err
	}
	return g.ForceDisable()
}

// Explicit recovery can remove a damaged policy file, but still checks the
// kernel table's ownership before touching any firewall state.
func (g *nftDeviceProtection) ForceDisable() error {
	owner, err := g.inspectOwner()
	if err != nil {
		return err
	}
	previous, readErr := os.ReadFile(g.path)
	if readErr != nil && !os.IsNotExist(readErr) {
		return readErr
	}
	// Keep the packet guard installed if policy-route cleanup refuses a foreign
	// replacement or fails partway through. Missing routes only cause blocking.
	if err := g.macRoutes("remove"); err != nil {
		return err
	}
	// Remove boot intent first. If interrupted, the running kernel keeps its
	// old guard until an explicit retry; normal lifecycle cleanup never removes it.
	if err := os.Remove(g.path); err != nil && !os.IsNotExist(err) {
		return err
	}
	if readErr == nil {
		dir, err := os.Open(filepath.Dir(g.path))
		if err == nil {
			err = dir.Sync()
			dir.Close()
		}
		if err != nil {
			return errors.Join(err, writeProtectionFile(g.path, previous))
		}
	}
	if owner != "" {
		if _, err := g.run("", "delete", "table", "inet", deviceProtectionTable); err != nil {
			var restoreErr error
			if len(previous) > 0 {
				restoreErr = writeProtectionFile(g.path, previous)
			}
			return errors.Join(fmt.Errorf("Could not disable device protection. Try again: %w", err), restoreErr)
		}
	}
	return nil
}

func writeProtectionFile(path string, data []byte) error {
	if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
		return err
	}
	f, err := os.CreateTemp(filepath.Dir(path), ".guard-*")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	if _, err := f.Write(data); err != nil {
		f.Close()
		return err
	}
	if err := f.Sync(); err != nil {
		f.Close()
		return err
	}
	if err := f.Close(); err != nil {
		return err
	}
	if err := os.Rename(f.Name(), path); err != nil {
		return err
	}
	dir, err := os.Open(filepath.Dir(path))
	if err != nil {
		return err
	}
	defer dir.Close()
	return dir.Sync()
}
