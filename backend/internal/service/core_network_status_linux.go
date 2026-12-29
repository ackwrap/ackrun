//go:build linux && !android

package service

import (
	"errors"
	"fmt"
	"net"
	"os"
	"os/exec"
	"slices"
	"strings"

	"github.com/sagernet/netlink/nl"
	"golang.org/x/sys/unix"

	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/model"
)

// The independent daemon installs this rule *before* the exit routes and
// retains it while its kill switch is active. Its 10520/10521 lookups and
// table 52390 alone are also used by plain mesh networks.
func (rules ipRuleSnapshot) ackTierRule(priority int, rule string) bool {
	for _, line := range rules.lines[priority] {
		switch line {
		case rule, rule + " proto bgp", rule + " proto 186", rule + " protocol bgp", rule + " protocol 186":
			return true
		}
	}
	return false
}

func (rules ipRuleSnapshot) ackTierExit() bool {
	return rules.ackTierRule(10522, "not from all fwmark 0x40000/0x40000 unreachable")
}

func readExitRules() (ipRuleSnapshot, ipRuleSnapshot, error) {
	ipPath, err := exec.LookPath("ip")
	if err != nil {
		return ipRuleSnapshot{}, ipRuleSnapshot{}, fmt.Errorf("check system exit before TUN startup: %w", err)
	}
	_, ipv6Err := os.Stat("/proc/net/if_inet6")
	return readPlatformRuleSnapshots(ipPath, true, !os.IsNotExist(ipv6Err))
}

func checkAckTierExit() error {
	if platformSupportsDNSMasqTakeover() {
		return nil
	}
	v4, v6, err := readExitRules()
	if err != nil {
		return err
	}
	if v4.ackTierExit() || v6.ackTierExit() {
		return errAckTierExit
	}
	return nil
}

// The kill switch alone is sufficient to defer a new start, but cannot
// justify stopping a working proxy. Require the capture rules and default
// route installed by AckTier, including the guard for the other IP family.
func ackTierExitReady() bool {
	v4, v6, err := readExitRules()
	if err != nil || !v4.ackTierExit() || len(v6.lines) != 0 && !v6.ackTierExit() ||
		!v4.ackTierRule(10520, "not from all fwmark 0x40000/0x40000 lookup 52390") ||
		!v4.ackTierRule(10521, "from all fwmark 0x40000/0x40000 lookup main") {
		return false
	}
	out, err := runLinuxNetworkCommand(linuxNetworkCommandTimeout, "ip", "-4", "route", "show", "table", "52390", "default")
	fields := strings.Fields(string(out))
	return err == nil && len(fields) >= 5 && fields[0] == "default" && fields[1] == "dev" &&
		fields[3] == "proto" && (fields[4] == "bgp" || fields[4] == "186") && !slices.Contains(fields, "linkdown")
}

// Called with both the network and embedded instance locks after verified
// cleanup. Do not release a guard replaced by another launch while waiting.
func (svc *SingboxService) releaseExitGuard() error {
	if svc.exitGuard == nil || !ackTierExitReady() {
		return nil
	}
	current, err := os.Stat(svc.paths.CoreTransitionGuardPath())
	if os.IsNotExist(err) || err == nil && !os.SameFile(current, svc.exitGuard) {
		svc.exitGuard = nil
		return nil
	}
	if err != nil {
		return err
	}
	if required, err := svc.requiresDeviceProtection(); err != nil || required {
		return err
	}
	if err := svc.releaseCoreTransition(); err != nil {
		return err
	}
	svc.exitGuard = nil
	return nil
}

// acktierd may restore its exit after Ackwrap has finished auto-starting.
// Subscribe before the first read so an installation in that gap isn't lost.
// Only the same auto-started instance may yield, never a manual replacement.
func (svc *SingboxService) watchAckTierExit(autoStart bool) {
	if platformSupportsDNSMasqTakeover() {
		return
	}
	run := svc.embeddedRun
	socket, err := nl.Subscribe(unix.NETLINK_ROUTE, unix.RTNLGRP_IPV4_RULE, unix.RTNLGRP_IPV6_RULE, unix.RTNLGRP_IPV4_ROUTE)
	if err != nil {
		logging.Error("core.auto_start", "Cannot watch system exit rules: %v", err)
		return
	}
	unix.CloseOnExec(socket.GetFd())
	go func() {
		<-run.exited
		socket.Close()
	}()
	go func() {
		check := true
		for {
			if check && ackTierExitReady() {
				svc.lifecycleMu.Lock()
				if !svc.closing.Load() && svc.embeddedRun == run && !svc.stopping && ackTierExitReady() {
					if _, err := svc.stop("AckTier system exit activated"); err == nil {
						svc.waitForAckTierExit(autoStart)
					}
					svc.lifecycleMu.Unlock()
					return
				}
				svc.lifecycleMu.Unlock()
			}
			messages, _, err := socket.Receive()
			if errors.Is(err, unix.ENOBUFS) {
				check = true
				continue
			}
			if err != nil {
				select {
				case <-run.exited:
					return
				default:
					logging.Error("core.auto_start", "Lost system exit rule notifications: %v", err)
					return
				}
			}
			check = false
			for _, msg := range messages {
				// rtm_dst_len is the second byte of a route message.
				if msg.Header.Type == unix.RTM_NEWRULE || msg.Header.Type == unix.RTM_NEWROUTE && len(msg.Data) >= 2 && msg.Data[1] == 0 {
					check = true
					break
				}
			}
		}
	}()
}

func verifyCoreTUNOwnership(path, name string) model.RuntimeNetworkCheck {
	failure := model.RuntimeNetworkCheck{Status: "error", Message: "TUN policy rules or the redirect table differ from the startup record"}
	unknown := model.RuntimeNetworkCheck{Status: "unknown", Message: "Could not read the current TUN takeover status"}
	state, present, err := readSingboxRouteTableState(path)
	if err != nil || !present || state.Phase != singboxOwnershipReady {
		return unknown
	}
	if name != "" {
		if device, err := net.InterfaceByName(name); err != nil || device.Flags&net.FlagUp == 0 {
			return model.RuntimeNetworkCheck{Status: "error", Message: "The TUN interface is missing or disabled"}
		}
	}
	ipPath, err := exec.LookPath("ip")
	if err != nil {
		return unknown
	}
	nftPath, err := exec.LookPath("nft")
	if err != nil {
		return unknown
	}
	ipv4, ipv6, err := readPlatformRuleSnapshots(ipPath, state.ExpectIPv4, state.ExpectIPv6)
	if err != nil {
		return unknown
	}
	if state.ExpectIPv4 && !matchesCoreTUNRules(ipv4, state.IPv4Tables, state.IPv4Rules) ||
		state.ExpectIPv6 && !matchesCoreTUNRules(ipv6, state.IPv6Tables, state.IPv6Rules) {
		return failure
	}
	for _, family := range []struct {
		v6     bool
		tables []string
	}{
		{false, state.IPv4Tables},
		{true, state.IPv6Tables},
	} {
		for _, table := range family.tables {
			args := []string{"route", "show", "table", table}
			if family.v6 {
				args = append([]string{"-6"}, args...)
			}
			output, err := runLinuxNetworkCommand(linuxNetworkCommandTimeout, ipPath, args...)
			if err != nil || !isSingboxRedirectRouteTable(string(output), family.v6) {
				return failure
			}
		}
	}
	handle, exists, err := currentSingboxNFTTableHandle(nftPath)
	if err != nil {
		return unknown
	}
	if !exists || handle != state.NFTTableHandle {
		return failure
	}
	return model.RuntimeNetworkCheck{Status: "verified", Message: "Kernel policy rules and redirect table ownership verified"}
}

func matchesCoreTUNRules(observed ipRuleSnapshot, tables, rules []string) bool {
	actual := observed.managedRuleIDs()
	slices.Sort(actual) // The persisted rule IDs are normalized in lexical order.
	if !slices.Equal(actual, rules) || validateManagedIPRuleDeletions(observed, rules) != nil {
		return false
	}
	for _, table := range tables {
		if !observed.hasExactPriorityOneLookupTable(table) {
			return false
		}
	}
	return true
}
