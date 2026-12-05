package service

import (
	"errors"
	"net"
	"testing"
)

func TestNativeTUNStatusRequiresMatchingActiveInterface(t *testing.T) {
	interfaces := []net.Interface{
		{Name: "utun0", Flags: net.FlagUp},
		{Name: "utun1", Flags: net.FlagUp},
		{Name: "tun0", Flags: net.FlagUp},
		{Name: "utun2"},
	}
	addresses := func(iface net.Interface) ([]net.Addr, error) {
		if iface.Name == "utun0" {
			return nil, errors.New("interface removed during enumeration")
		}
		return []net.Addr{
			&net.IPNet{IP: net.ParseIP("172.19.0.1"), Mask: net.CIDRMask(30, 32)},
			&net.IPNet{IP: net.ParseIP("fdfe:dcba:9876::1"), Mask: net.CIDRMask(126, 128)},
		}, nil
	}
	for _, test := range []struct {
		name, platform, config, status string
	}{
		{"macOS legacy", "darwin", `{"inbounds":[{"type":"tun","tag":"tun-in","interface_name":"tun0","address":["172.19.0.1/30","fdfe:dcba:9876::1/126"]}]}`, "verified"},
		{"Windows named", "windows", `{"inbounds":[{"type":"tun","interface_name":"tun0","address":"172.19.0.1/30"}]}`, "verified"},
		{"wrong address", "windows", `{"inbounds":[{"type":"tun","interface_name":"tun0","address":["172.19.0.1/30","fdfe:dcba:9875::1/126"]}]}`, "error"},
		{"down", "darwin", `{"inbounds":[{"type":"tun","interface_name":"utun2","address":"172.19.0.1/30"}]}`, "error"},
		{"no TUN", "darwin", `{"inbounds":[{"type":"mixed"}]}`, "unknown"},
	} {
		t.Run(test.name, func(t *testing.T) {
			check := checkNativeTUNInterfaces(test.platform, []byte(test.config), interfaces, addresses)
			if check.Status != test.status {
				t.Errorf("TUN check = %+v, want %s", check, test.status)
			}
		})
	}
	state, err := parseActiveTUNState([]byte(`{"inbounds":[{"type":"tun","address":"172.19.0.1/30","auto_route":true}]}`))
	if err != nil || !state.ExpectedIPv4 || !state.ManagesRoutes {
		t.Fatalf("single-address TUN config not recognized during startup: %+v, %v", state, err)
	}
}
