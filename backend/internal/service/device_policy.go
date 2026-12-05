package service

import (
	"fmt"
	"net/netip"
	"runtime"
	"strings"

	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/store"
)

const deviceDNSInboundTag = "ackwrap-device-dns-in"
const deviceDNSPort = 1054

// Device rules are source-only proxy rules. Keeping them out of mixed OR rules
// makes DNS and traffic matching identical, with no accidental catch-all.
func normalizeDeviceRule(req *model.RouteRuleRequest) error {
	if req.Outbound != "proxy" || req.Invert {
		return fmt.Errorf("The device rules must use proxy policy and cannot be matched in reverse")
	}
	values, err := normalizeDeviceSources(req.Values)
	if err != nil {
		return err
	}
	req.Values = values
	req.DirectDomains, err = normalizeDeviceDirectDomains(req.DirectDomains)
	return err
}

func normalizeDeviceCIDRs(values []string) ([]string, error) {
	if len(values) == 0 || len(values) > 128 {
		return nil, fmt.Errorf("The number of device addresses must be between 1 and 128")
	}
	result := []string{}
	for _, value := range values {
		value = strings.TrimSpace(value)
		prefix, err := netip.ParsePrefix(value)
		if err != nil {
			address, addressErr := netip.ParseAddr(value)
			if addressErr != nil || address.Zone() != "" {
				return nil, fmt.Errorf("The device address must be an IP or CIDR segment")
			}
			prefix = netip.PrefixFrom(address, address.BitLen())
		}
		prefix = prefix.Masked()
		if prefix.Bits() == 0 || prefix.Addr().Is4In6() || !prefix.Addr().IsGlobalUnicast() || prefix.Addr().IsUnspecified() {
			return nil, fmt.Errorf("Device address cannot use default route, loop, group, link local or IPv4 map address")
		}
		result = appendUniqueStrings(result, prefix.String())
	}
	return result, nil
}

func deviceDNSServerTag(id int64) string { return fmt.Sprintf("ackwrap-device-dns-%d", id) }

func validateDeviceCollection(req *model.ProxyCollectionRequest) error {
	if req.Type != "selector" || req.SourceType != "manual" || len(req.ReferencedGroupIDs) > 0 || len(req.NodeUIDs) != 1 || req.NodeUIDs[0] == "direct" || strings.TrimSpace(req.NodeUIDs[0]) == "" {
		return fmt.Errorf("The device policy must manually fix an agent node, not select a node group, automatically speed or straight-link")
	}
	return nil
}

func (s *ConfigGeneratorService) deviceRules() ([]model.RouteRule, error) {
	if s.store.GetProxyMode() != "rule" {
		return nil, nil
	}
	rules, err := s.routeRules()
	if err != nil {
		return nil, err
	}
	return enabledDeviceRulesFrom(rules)
}

func enabledDeviceRules(db *store.Store) ([]model.RouteRule, error) {
	return (&ConfigGeneratorService{store: db}).deviceRules()
}

func enabledDeviceRulesFrom(rules []model.RouteRule) ([]model.RouteRule, error) {
	var devices []model.RouteRule
	for _, rule := range rules {
		if !rule.Enabled || rule.RuleType != "source_ip_cidr" {
			continue
		}
		req := model.RouteRuleRequest{Values: rule.Values, DirectDomains: rule.DirectDomains, Outbound: rule.Outbound, Invert: rule.Invert}
		if err := normalizeDeviceRule(&req); err != nil {
			return nil, fmt.Errorf("Equipment rules %d  Invalid: %w", rule.ID, err)
		}
		rule.Values = req.Values
		rule.DirectDomains = req.DirectDomains
		devices = append(devices, rule)
	}
	return devices, nil
}

func deviceRuleCIDRs(rules []model.RouteRule) []string {
	var cidrs []string
	for _, rule := range rules {
		cidrs = appendUniqueStrings(cidrs, rule.Values...)
	}
	return cidrs
}

func (s *ConfigGeneratorService) validateDevicePolicies() error {
	rules, err := s.deviceRules()
	if err != nil || len(rules) == 0 {
		return err
	}
	mode := s.store.GetInboundMode()
	if runtime.GOOS != "linux" || (mode != "tun" && mode != "tun_mixed") {
		return fmt.Errorf("The device rules require TUN or TUN + Mixed to take over from Linux/ OpenWrt, switch to run mode or disable device rules")
	}
	if len(deviceRuleCIDRs(rules)) > 128 {
		return fmt.Errorf("A total of 128 address ranges supported by all enabler rules")
	}
	collections, err := s.routeCollections()
	if err != nil {
		return err
	}
	for _, rule := range rules {
		found := false
		for _, col := range collections {
			if col.RouteRuleID != rule.ID || !col.Enabled {
				continue
			}
			req := &model.ProxyCollectionRequest{Type: col.Type, SourceType: col.SourceType, NodeUIDs: col.NodeUIDs}
			if err := validateDeviceCollection(req); err != nil {
				return fmt.Errorf("Equipment rules %d: %w", rule.ID, err)
			}
			found = true
		}
		if !found {
			return fmt.Errorf("Equipment rules %d A fixed node policy that has not yet been tied in", rule.ID)
		}
	}
	dns, err := s.effectiveDNSGlobalSettings()
	if err != nil {
		return err
	}
	if dns == nil || !dns.Enabled {
		return fmt.Errorf("Device rules need to enable DNS management to ensure that DNS follows the equipment export")
	}
	if _, err := s.deviceFakeIPCIDRs(); err != nil {
		return err
	}
	settings, err := s.store.GetTrafficBypassSettings()
	if err != nil {
		return err
	}
	_, interfaces, targets, sources, domains := trafficBypassValues(settings)
	if _, err := normalizeExcludedInterfaces(interfaces); err != nil {
		return err
	}
	if len(domains) > 0 {
		return fmt.Errorf("Device rules cannot be activated at the same time as domain traffic exclusion: domain names may be decrypted to an extranet, please remove domain name exclusion; local target IP/CIDR can be retained")
	}
	for _, value := range targets {
		prefix, err := netip.ParsePrefix(value)
		if err != nil || !isDeviceLocalDestination(prefix) {
			return fmt.Errorf("Device rules allow only local targets to be excluded from IP/CIDR traffic. Please remove the target exclusions with an offline address")
		}
	}
	for i, rule := range rules {
		cidrs, macs := splitDeviceSources(rule.Values)
		if len(macs) > 0 && (len(interfaces) > 0 || len(sources) > 0) {
			return fmt.Errorf("MAC Device Rules cannot be activated with the exclusion of interfaces or direct links from sources. Please remove the conflict")
		}
		for _, prior := range rules[:i] {
			_, previousMACs := splitDeviceSources(prior.Values)
			for _, mac := range macs {
				for _, previous := range previousMACs {
					if mac == previous {
						return fmt.Errorf("Equipment rules %d and %d MAC Overlap", rule.ID, prior.ID)
					}
				}
			}
		}
		for _, value := range cidrs {
			prefix := netip.MustParsePrefix(value)
			for _, excluded := range sources {
				other, err := netip.ParsePrefix(excluded)
				if err == nil && prefix.Overlaps(other) {
					return fmt.Errorf("Equipment rules %d  Remove the direct link from the device first", rule.ID)
				}
			}
			for _, prior := range rules[:i] {
				previousCIDRs, _ := splitDeviceSources(prior.Values)
				for _, other := range previousCIDRs {
					if prefix.Overlaps(netip.MustParsePrefix(other)) {
						return fmt.Errorf("Equipment rules %d and %d The address range is overlapping. Please keep the only exit for the equipment.", rule.ID, prior.ID)
					}
				}
			}
		}
	}
	return nil
}

func (s *ConfigGeneratorService) appendDeviceDNS(servers []map[string]interface{}, tags map[string]bool, templateTag, directTemplateTag string) ([]map[string]interface{}, []map[string]interface{}, error) {
	devices, err := s.deviceRules()
	if err != nil || len(devices) == 0 {
		return servers, nil, err
	}
	overrides, err := s.routeRuleOutboundOverrides()
	if err != nil {
		return nil, nil, err
	}
	var template map[string]interface{}
	for _, server := range servers {
		if server["tag"] == templateTag {
			template = server
			break
		}
	}
	if template == nil {
		return nil, nil, fmt.Errorf("Device DNS missing available proxy DNS Final, please configure remote DNS first")
	}
	directTemplate := template
	for _, server := range servers {
		if server["tag"] == directTemplateTag {
			if serverType, _ := server["type"].(string); isStrategyDNSRemoteType(serverType) {
				directTemplate = server
			}
		}
	}
	rules := make([]map[string]interface{}, 0, len(devices))
	for _, device := range devices {
		outbound := overrides[device.ID]
		if outbound == "" {
			return nil, nil, fmt.Errorf("Equipment rules %d Not bound to enable proxy policy", device.ID)
		}
		tag := deviceDNSServerTag(device.ID)
		if tags[tag] {
			return nil, nil, fmt.Errorf("DNS Server Label %s  Saved by device DNS, rename the same name Server", tag)
		}
		clone := make(map[string]interface{}, len(template))
		for key, value := range template {
			clone[key] = value
		}
		clone["tag"], clone["detour"] = tag, outbound
		servers = append(servers, clone)
		tags[tag] = true
		if len(device.DirectDomains) > 0 {
			directTag := deviceDirectDNSServerTag(device.ID)
			if tags[directTag] {
				return nil, nil, fmt.Errorf("DNS Server Label %s  Saved by device DNS, rename the same name Server", directTag)
			}
			directClone := make(map[string]interface{}, len(directTemplate))
			for key, value := range directTemplate {
				directClone[key] = value
			}
			directClone["tag"] = directTag
			// No detour uses the resolver's own direct dialer, preserving bootstrap options.
			delete(directClone, "detour")
			servers = append(servers, directClone)
			tags[directTag] = true
			rules = append(rules, deviceSourceRule(device.Values, map[string]interface{}{
				"domain_suffix": device.DirectDomains, "server": directTag,
			}))
			logging.Info("config_generator.device", "Equipment rules %d  Generate %d A straight-link white list.", device.ID, len(device.DirectDomains))
		}
		rules = append(rules, deviceSourceRule(device.Values, map[string]interface{}{"server": tag}))
	}
	if _, macs := splitDeviceSources(deviceRuleCIDRs(devices)); len(macs) > 0 {
		rules = append(rules, map[string]interface{}{"inbound": deviceMACInbounds(), "action": "reject"})
	}
	logging.Info("config_generator.device", "Generate %d A route for equipment bound to the DNS export", len(devices))
	return servers, rules, nil
}
