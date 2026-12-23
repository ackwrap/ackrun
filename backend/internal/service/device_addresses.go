package service

import (
	"context"
	"encoding/json"
	"errors"
	"net"
	"net/netip"
	"os/exec"
	"slices"
	"time"

	"github.com/ackwrap/ackrun/internal/logging"
)

type DeviceAddressMatch struct {
	Source string   `json:"source"`
	MAC    string   `json:"mac"`
	IPv6   []string `json:"ipv6"`
}

type DeviceAddressResult struct {
	Matches    []DeviceAddressMatch `json:"matches"`
	MACAllowed bool                 `json:"mac_allowed"`
}

// Only read the local neighbour cache. Never probe the LAN or silently apply
// a learned address to a device's routing or firewall policy.
func (svc *RouteRuleService) DeviceAddresses(ctx context.Context, sources []string) (*DeviceAddressResult, error) {
	if !platformSupportsDNSMasqTakeover() {
		return nil, errors.New("Device address lookup requires OpenWrt")
	}
	sources, err := normalizeDeviceSources(sources)
	if err != nil {
		return nil, err
	}
	settings, err := svc.store.GetTrafficBypassSettings()
	if err != nil {
		return nil, errors.New("Cannot check device exclusions")
	}
	_, interfaces, _, direct, _ := trafficBypassValues(settings)
	ctx, cancel := context.WithTimeout(ctx, 3*time.Second)
	defer cancel()
	data, err := exec.CommandContext(ctx, "ip", "-j", "neigh", "show").Output()
	if err != nil {
		logging.Error("device.addresses", "Could not read the neighbour cache")
		return nil, errors.New("Could not read the OpenWrt neighbour cache")
	}
	matches, err := matchDeviceAddresses(data, sources, interfaces)
	if err != nil {
		return nil, err
	}
	logging.Info("device.addresses", "Matched %d device sources in the neighbour cache", len(matches))
	return &DeviceAddressResult{Matches: matches, MACAllowed: len(direct) == 0}, nil
}

func matchDeviceAddresses(data []byte, sources, excluded []string) ([]DeviceAddressMatch, error) {
	var rows []struct {
		Dst    string          `json:"dst"`
		Dev    string          `json:"dev"`
		MAC    string          `json:"lladdr"`
		State  []string        `json:"state"`
		Router json.RawMessage `json:"router"`
	}
	if json.Unmarshal(data, &rows) != nil || rows == nil {
		return nil, errors.New("Invalid OpenWrt neighbour data")
	}
	// A shared next hop or the same MAC on two links is ambiguous. An
	// address range must never expand into every client on a subnet.
	type peer struct {
		dev, ipv4 string
		ipv6      []string
		ambiguous bool
	}
	peers := make(map[string]*peer)
	owners := make(map[string]string)
	for _, row := range rows {
		hw, err := net.ParseMAC(row.MAC)
		if err != nil || len(hw) != 6 || hw[0]&1 != 0 || hw.String() == "00:00:00:00:00:00" || row.Dev == "" {
			continue
		}
		mac := hw.String()
		p := peers[mac]
		if p == nil {
			p = &peer{dev: row.Dev}
			peers[mac] = p
		}
		if len(row.Router) != 0 || p.dev != row.Dev || slices.Contains(excluded, row.Dev) {
			p.ambiguous = true
		}
		ip, err := netip.ParseAddr(row.Dst)
		if err != nil || !ip.IsGlobalUnicast() || ip.Is4In6() || ip.Zone() != "" ||
			!isActiveNeighbourState(row.State) {
			continue
		}
		key := netip.PrefixFrom(ip, ip.BitLen()).String()
		if owner := owners[key]; owner != "" && owner != mac {
			peers[owner].ambiguous, p.ambiguous = true, true
		}
		owners[key] = mac
		if ip.Is4() {
			if p.ipv4 != "" && p.ipv4 != key {
				p.ambiguous = true
			}
			p.ipv4 = key
		} else {
			p.ipv6 = appendUniqueStrings(p.ipv6, ip.String())
		}
	}
	matches := make([]DeviceAddressMatch, 0)
	for _, source := range sources {
		mac := source
		if prefix, err := netip.ParsePrefix(source); err == nil {
			if !prefix.Addr().Is4() || prefix.Bits() != 32 {
				continue
			}
			mac = owners[source]
		}
		p := peers[mac]
		if p == nil || p.ambiguous || (p.ipv4 == "" && len(p.ipv6) == 0) {
			continue
		}
		slices.Sort(p.ipv6)
		matches = append(matches, DeviceAddressMatch{Source: source, MAC: mac, IPv6: append([]string{}, p.ipv6...)})
	}
	return matches, nil
}

func isActiveNeighbourState(states []string) bool {
	for _, state := range states {
		switch state {
		case "REACHABLE", "PERMANENT", "DELAY", "PROBE":
			return true
		}
	}
	return false
}
