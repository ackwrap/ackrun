package service

import (
	"net/netip"
	"slices"
	"testing"

	"github.com/ackwrap/acktier/pkg/types"
	"github.com/sagernet/sing-box/option"

	"github.com/ackwrap/ackrun/internal/acktier"
)

func TestAckTierDedicatedTUNExclusions(t *testing.T) {
	existingPrefix := netip.MustParsePrefix("192.0.2.0/24")
	for _, platform := range []string{"linux", "windows", "darwin", "freebsd"} {
		t.Run(platform, func(t *testing.T) {
			initial := option.TunInboundOptions{
				AutoRoute:           true,
				RouteExcludeAddress: []netip.Prefix{existingPrefix},
			}
			if platform == "linux" {
				initial.ExcludeInterface = []string{"other-vpn"}
			}
			routed := initial
			unrouted := option.TunInboundOptions{}
			inbounds := []option.Inbound{{Options: &routed}, {Options: &unrouted}}
			for range 2 {
				if err := configureAckTierTUNOptions(platform, inbounds); err != nil {
					t.Fatal(err)
				}
			}
			wantPrefixes := []netip.Prefix{existingPrefix}
			if platform != "freebsd" {
				wantPrefixes = append(wantPrefixes, types.OverlayIPv4Prefix, types.OverlayIPv6Prefix)
			}
			wantInterfaces := []string{}
			if platform == "linux" {
				wantInterfaces = append(wantInterfaces, "other-vpn", acktier.InterfaceName)
			}
			if !slices.Equal(routed.RouteExcludeAddress, wantPrefixes) || !slices.Equal(routed.ExcludeInterface, wantInterfaces) {
				t.Fatalf("unexpected TUN bypasses: %v, %v", routed.RouteExcludeAddress, routed.ExcludeInterface)
			}
			if len(unrouted.RouteExcludeAddress)+len(unrouted.ExcludeInterface) > 0 {
				t.Fatal("a manually routed TUN was changed")
			}
		})
	}
}

func TestAckTierDedicatedTUNName(t *testing.T) {
	inbounds := []option.Inbound{{Options: &option.TunInboundOptions{InterfaceName: acktier.InterfaceName}}}
	for _, platform := range []string{"linux", "windows"} {
		if err := configureAckTierTUNOptions(platform, inbounds); err == nil {
			t.Fatalf("%s allowed sing-box to take the AckTier interface name", platform)
		}
	}
}
