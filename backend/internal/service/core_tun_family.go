package service

import (
	"encoding/json"
	"fmt"
	"net"
	"net/netip"
	"runtime"
)

type tunIPv6Guard interface {
	preflight() error
	enable() error
	verify() error
	disable() error
}

// Probe the address family locally. An offline machine, an IPv4-only uplink,
// or a missing default route does not prevent a dual-stack virtual adapter.
func systemTUNIPv6() (bool, error) {
	socket, err := net.ListenUDP("udp6", &net.UDPAddr{IP: net.IPv6loopback})
	if err == nil {
		socket.Close()
	} else if summarizeCheckupError(err) == "unsupported_address_family" {
		return false, nil
	}
	// A disabled loopback address is not proof that the stack is disabled.
	// Platform policy can prohibit new interfaces even when ::1 still works.
	return platformTUNIPv6()
}

// Preserve the saved config and its revision. Only the bytes handed to the
// library and the associated network ownership plan reflect host limitations.
func runtimeTUNConfig(data []byte, probe func() (bool, error)) ([]byte, activeTUNState, error) {
	state, err := parseActiveTUNState(data)
	if err != nil || !state.Enabled || !state.IPv6 {
		return data, state, err
	}
	supported, err := probe()
	if err != nil || supported {
		return data, state, err
	}
	config, err := decodeRuleDocument(data)
	if err != nil {
		return nil, state, err
	}
	inbounds, _ := config["inbounds"].([]any)
	for index, raw := range inbounds {
		inbound, _ := raw.(map[string]any)
		if inbound["type"] != "tun" {
			continue
		}
		addresses, _ := inbound["address"].([]any)
		if single, ok := inbound["address"].(string); ok {
			addresses = []any{single}
		}
		var v4 []string
		for _, item := range addresses {
			address, _ := item.(string)
			prefix, err := netip.ParsePrefix(address)
			if err != nil {
				return nil, state, fmt.Errorf("invalid address in TUN inbound %d", index)
			}
			if prefix.Addr().Is4() {
				v4 = append(v4, address)
			}
		}
		if len(v4) == len(addresses) {
			continue
		}
		if len(v4) == 0 {
			return nil, state, fmt.Errorf("TUN inbound %d has only IPv6 addresses but the system has disabled IPv6", index)
		}
		inbound["address"] = v4
		// With no IPv6 address, sing-tun's Windows strict routing filter
		// blocks that family even when an adapter retains IPv6 connectivity.
		if runtime.GOOS == "windows" && inbound["auto_route"] == true {
			inbound["strict_route"] = true
		}
	}
	data, err = json.Marshal(config)
	if err != nil {
		return nil, state, err
	}
	state, err = parseActiveTUNState(data)
	return data, state, err
}

// With auto_redirect, strict_route alone does not install an unreachable rule
// for the missing family. Cover both local traffic and forwarded packets.
func (s activeTUNState) needsIPv6FallbackCheck() bool {
	return runtime.GOOS == "linux" && s.ManagesRoutes && s.ExpectedIPv4 && !s.ExpectedIPv6
}
