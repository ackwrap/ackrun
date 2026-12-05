package service

import (
	"net/netip"
	"strings"
	"testing"

	"github.com/sagernet/sing-box/option"
)

func TestDesktopTUNDNSPlanPreservesPlatformResolverIntent(t *testing.T) {
	inbound := &option.TunInboundOptions{
		AutoRoute: true,
		Address:   []netip.Prefix{netip.MustParsePrefix("172.19.0.1/30"), netip.MustParsePrefix("fdfe:dcba:9876::1/126")},
	}
	config := option.Options{}
	config.Inbounds = []option.Inbound{{Type: "tun", Tag: "tun-in", Options: inbound}}
	config.DNS = &option.DNSOptions{RawDNSOptions: option.RawDNSOptions{Servers: []option.DNSServerOptions{{Type: "udp"}}}}
	want := []netip.Addr{netip.MustParseAddr("172.19.0.2"), netip.MustParseAddr("fdfe:dcba:9876::2")}
	for _, platform := range []string{"windows", "darwin"} {
		plan := planDesktopTUNDNS(platform, config)
		if plan.inactive != "" || !sameDNSServers(plan.servers, want) {
			t.Fatalf("%s TUN DNS plan = %v, %s", platform, plan.servers, plan.inactive)
		}
	}

	inbound.DNSMode = "disabled"
	if plan := planDesktopTUNDNS("darwin", config); plan.inactive == "" {
		t.Fatal("macOS takeover enabled despite disabled TUN DNS")
	}
	inbound.DNSMode = "hijack"
	config.DNS.Servers[0].Type = "local"
	if plan := planDesktopTUNDNS("darwin", config); !strings.Contains(plan.inactive, "DNS loop") {
		t.Fatal("macOS could switch the system resolver back into its own local DNS upstream")
	}
	// Windows already sets DNS on Wintun. The operating system can keep
	// scoped DNS on the physical adapter for sing-box's local upstream.
	if plan := planDesktopTUNDNS("windows", config); plan.inactive != "" {
		t.Fatalf("Windows interface DNS plan was lost: %s", plan.inactive)
	}

	config.DNS.Servers[0].Type = "udp"
	inbound.Address = []netip.Prefix{netip.MustParsePrefix("172.19.0.1/32")}
	if plan := planDesktopTUNDNS("darwin", config); plan.inactive == "" || len(plan.servers) > 0 {
		t.Fatalf("TUN without a DNS peer was enabled: %+v", plan.servers)
	}
}

func TestMacDNSStatusDoesNotMistakeScopedResolversForDefault(t *testing.T) {
	const output = `DNS configuration

resolver #1
  nameserver[0] : 192.0.2.53
  order   : 100000

resolver #2
  domain   : example.net
  nameserver[0] : 172.19.0.2

DNS configuration (for scoped queries)

resolver #1
  nameserver[0] : 172.19.0.2
  nameserver[1] : fdfe:dcba:9876::2
`
	tunDNS := []netip.Addr{netip.MustParseAddr("172.19.0.2"), netip.MustParseAddr("fdfe:dcba:9876::2")}
	if primary := primaryDarwinNameservers(output); !sameDNSServers(primary, []netip.Addr{netip.MustParseAddr("192.0.2.53")}) {
		t.Fatalf("primary resolver = %v", primary)
	}
	scoped := output[strings.Index(output, "DNS configuration ("):]
	if primary := primaryDarwinNameservers(scoped); len(primary) != 0 {
		t.Fatalf("scoped resolver claimed as system default: %v", primary)
	}
	defaultTUN := strings.Replace(output, "  domain   : example.net\n  nameserver[0] : 172.19.0.2",
		"  nameserver[0] : fdfe:dcba:9876::2\n  nameserver[1] : 172.19.0.2\n  order   : 90000", 1)
	if primary := primaryDarwinNameservers(defaultTUN); !sameDNSServers(primary, tunDNS) {
		t.Fatalf("default TUN resolver = %v", primary)
	}
	tiedResolvers := strings.Replace(defaultTUN, "90000", "100000", 1)
	if primary := primaryDarwinNameservers(tiedResolvers); len(primary) > 0 {
		t.Fatalf("multiple default resolvers reported as one: %v", primary)
	}
}
