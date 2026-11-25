//go:build linux

package service

import (
	"net"
	"os/exec"
	"slices"

	"github.com/ackwrap/ackrun/internal/model"
)

func verifyCoreTUNOwnership(path, name string) model.RuntimeNetworkCheck {
	failure := model.RuntimeNetworkCheck{Status: "error", Message: "TUN 策略规则或重定向表与启动记录不一致"}
	unknown := model.RuntimeNetworkCheck{Status: "unknown", Message: "无法读取当前 TUN 接管状态"}
	state, present, err := readSingboxRouteTableState(path)
	if err != nil || !present || state.Phase != singboxOwnershipReady {
		return unknown
	}
	if name != "" {
		if device, err := net.InterfaceByName(name); err != nil || device.Flags&net.FlagUp == 0 {
			return model.RuntimeNetworkCheck{Status: "error", Message: "TUN 接口不存在或未启用"}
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
	return model.RuntimeNetworkCheck{Status: "verified", Message: "内核策略规则与重定向表归属已核验"}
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
