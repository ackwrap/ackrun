package service

import (
	"fmt"
	"net/netip"
	"strings"

	"github.com/ackwrap/ackrun/internal/model"
)

func normalizeDeviceDirectDomains(values []string) ([]string, error) {
	if len(values) > 256 {
		return nil, fmt.Errorf("The white list of direct domain names of devices supports a maximum of 256 domains")
	}
	domains := make([]string, 0, len(values))
	for _, value := range values {
		domain := strings.TrimSuffix(strings.ToLower(strings.TrimSpace(value)), ".")
		_, ipErr := netip.ParseAddr(domain)
		if !validDNSHostDomain(domain) || !strings.Contains(domain, ".") || ipErr == nil {
			return nil, fmt.Errorf("Straight-Cyber Name %q  Invalid: Please fill in the domain name or pennycode, without protocol, path, port or wildcard", value)
		}
		domains = appendUniqueStrings(domains, domain)
	}
	return domains, nil
}

func deviceDirectDNSServerTag(id int64) string {
	return fmt.Sprintf("ackwrap-device-direct-dns-%d", id)
}

func deviceDirectRouteRules(device model.RouteRule, fakeIPs []string) []map[string]interface{} {
	if len(device.DirectDomains) == 0 {
		return nil
	}
	rules := []map[string]interface{}{
		map[string]interface{}{"source_ip_cidr": device.Values, "network": []string{"tcp", "udp"}, "action": "sniff"},
		map[string]interface{}{"source_ip_cidr": device.Values, "domain_suffix": device.DirectDomains, "action": "resolve", "server": deviceDirectDNSServerTag(device.ID)},
		// Never release an unresolved FakeIP, even when sniffing finds an allowed domain.
		map[string]interface{}{"source_ip_cidr": device.Values, "ip_cidr": fakeIPs, "action": "reject"},
		// Keep public whitelist traffic inside the core so persistent protection still
		// blocks it if the core exits. Kernel bypass here would defeat that contract.
		map[string]interface{}{"source_ip_cidr": device.Values, "domain_suffix": device.DirectDomains, "action": "route", "outbound": "direct"},
	}
	for i, rule := range rules {
		delete(rule, "source_ip_cidr")
		rules[i] = deviceSourceRule(device.Values, rule)
	}
	return rules
}
