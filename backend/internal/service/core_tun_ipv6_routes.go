package service

import (
	"encoding/json"
	"fmt"
	"net/netip"
	"slices"

	singjson "github.com/sagernet/sing/common/json"
	"github.com/sagernet/sing/common/json/badoption"
)

// OpenWrt uses the existing destination CIDR settings even when the selected
// file predates those settings or was imported instead of generated. Keep this
// merge out of the applied snapshot so removing a setting also removes its
// runtime exclusion without rewriting the selected file.
func (svc *SingboxService) configureOpenWrtIPv6TUNRoutes(snapshot *coreConfigSnapshot) ([]byte, error) {
	data := snapshot.Data
	// The platform predicate checks the OpenWrt release marker, independently
	// of whether dnsmasq takeover is enabled.
	if svc.store == nil || svc.dnsmasqSupported == nil || !svc.dnsmasqSupported() {
		return data, nil
	}
	settings, err := svc.store.GetTrafficBypassSettings()
	if err != nil {
		return nil, fmt.Errorf("Read OpenWrt TUN route exclusions: %w", err)
	}
	_, _, destinations, _, _ := trafficBypassValues(settings)
	var ipv6 []string
	for _, value := range destinations {
		prefix, err := netip.ParsePrefix(value)
		if err != nil {
			return nil, fmt.Errorf("Invalid saved destination CIDR for OpenWrt TUN routes")
		}
		if prefix.Addr().Is6() && !prefix.Addr().Is4In6() {
			ipv6 = append(ipv6, prefix.Masked().String())
		}
	}
	if len(ipv6) == 0 {
		return data, nil
	}
	fakeIPs, err := configDeviceFakeIPCIDRs(data)
	if err != nil {
		return nil, err
	}
	if snapshot.Manifest != nil && len(snapshot.Manifest.Sources) > 0 {
		fakeIPs, err = svc.deviceFakeIPCIDRsFrom(nil, fakeIPs)
		if err != nil {
			return nil, err
		}
	}
	exclusions, err := excludeDeviceFakeIPCIDRs(ipv6, fakeIPs)
	if err != nil {
		return nil, err
	}
	return mergeIPv6TUNRouteExclusions(data, exclusions)
}

func mergeIPv6TUNRouteExclusions(data []byte, exclusions []string) ([]byte, error) {
	if len(exclusions) == 0 {
		return data, nil
	}
	prefixes := make([]netip.Prefix, 0, len(exclusions))
	for _, cidr := range exclusions {
		prefix, err := netip.ParsePrefix(cidr)
		if err != nil {
			return nil, err
		}
		prefixes = append(prefixes, prefix)
	}
	var config map[string]json.RawMessage
	if err := json.Unmarshal(data, &config); err != nil {
		return nil, fmt.Errorf("Read configuration for OpenWrt TUN routes: %w", err)
	}
	if len(config["inbounds"]) == 0 {
		return data, nil
	}
	var inbounds []json.RawMessage
	if err := json.Unmarshal(config["inbounds"], &inbounds); err != nil {
		return nil, fmt.Errorf("Read inbounds for OpenWrt TUN routes: %w", err)
	}
	changed := false
	for i, raw := range inbounds {
		var options struct {
			Type      string `json:"type"`
			AutoRoute bool   `json:"auto_route"`
		}
		if err := json.Unmarshal(raw, &options); err != nil {
			return nil, fmt.Errorf("Read inbound for OpenWrt TUN routes: %w", err)
		}
		if options.Type != "tun" || !options.AutoRoute {
			continue
		}
		var inbound map[string]json.RawMessage
		if err := json.Unmarshal(raw, &inbound); err != nil {
			return nil, err
		}
		var existing badoption.Listable[netip.Prefix]
		if raw := inbound["route_exclude_address"]; len(raw) != 0 {
			if err := singjson.Unmarshal(raw, &existing); err != nil {
				return nil, fmt.Errorf("Invalid OpenWrt TUN route exclusions: %w", err)
			}
		}
		merged := slices.Clone([]netip.Prefix(existing))
		for _, prefix := range prefixes {
			if !slices.ContainsFunc(merged, func(existing netip.Prefix) bool { return existing.Masked() == prefix }) {
				merged = append(merged, prefix)
			}
		}
		if len(merged) == len(existing) {
			continue
		}
		addresses, err := json.Marshal(merged)
		if err != nil {
			return nil, err
		}
		inbound["route_exclude_address"] = addresses
		inbounds[i], err = json.Marshal(inbound)
		if err != nil {
			return nil, err
		}
		changed = true
	}
	if !changed {
		return data, nil
	}
	var err error
	config["inbounds"], err = json.Marshal(inbounds)
	if err != nil {
		return nil, err
	}
	return json.Marshal(config)
}
