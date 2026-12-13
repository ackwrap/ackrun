package mobilehost

import (
	"encoding/json"
	"net/netip"
	"testing"

	"github.com/ackwrap/ackrun/internal/service"
	"go4.org/netipx"
)

func TestAndroidTunnelPreservesMergedRoutes(t *testing.T) {
	var want netipx.IPSetBuilder
	for _, prefix := range []string{"0.0.0.0/0", "::/0"} {
		want.AddPrefix(netip.MustParsePrefix(prefix))
	}
	for _, prefix := range []string{
		"169.254.0.0/16", "10.0.0.0/8", "198.51.100.4/32", "203.0.113.128/27",
		"fe80::/10", "2001:db8:1::2/128", "2001:db8:2::3/128", "2001:db8:3::/64",
	} {
		want.RemovePrefix(netip.MustParsePrefix(prefix))
	}
	beforeMerge, err := want.IPSet()
	if err != nil {
		t.Fatal(err)
	}
	ackTier := netip.MustParsePrefix("10.42.0.0/16")
	settings := service.MobileTunnelSettings{
		Routes: append(beforeMerge.Prefixes(), ackTier), MTU: 1500,
		ExcludePackages: []string{"com.example.test"},
	}
	if len(settings.Routes) <= androidRouteBudget {
		t.Fatal("fixture must exercise route compaction")
	}
	data, err := marshalCompactAndroidTunnel(settings)
	if err != nil {
		t.Fatal(err)
	}
	var wire struct {
		Routes   []netip.Prefix `json:"routes"`
		Excluded []netip.Prefix `json:"exclude_routes"`
		Packages []string       `json:"exclude_packages"`
		MTU      int            `json:"mtu"`
	}
	if err := json.Unmarshal(data, &wire); err != nil {
		t.Fatal(err)
	}
	if len(wire.Routes)+len(wire.Excluded) > androidRouteBudget || wire.MTU != 1500 ||
		len(wire.Packages) != 1 || wire.Packages[0] != "com.example.test" {
		t.Fatal("unexpected compact tunnel settings")
	}
	var got netipx.IPSetBuilder
	for _, prefix := range wire.Routes {
		got.AddPrefix(prefix)
	}
	for _, prefix := range wire.Excluded {
		got.RemovePrefix(prefix)
	}
	want.AddPrefix(ackTier)
	expected, err := want.IPSet()
	if err != nil {
		t.Fatal(err)
	}
	actual, err := got.IPSet()
	if err != nil || !actual.Equal(expected) {
		t.Fatalf("Android route set changed after compaction: %v", err)
	}
}

func TestAndroidTunnelRejectsOversizedSparseRoutes(t *testing.T) {
	var settings service.MobileTunnelSettings
	for i := 0; i <= androidRouteBudget; i++ {
		ip := netip.AddrFrom4([4]byte{10, byte(i >> 8), byte(i), 1})
		settings.Routes = append(settings.Routes, netip.PrefixFrom(ip, 32))
	}
	for _, split := range []bool{true, false} {
		settings.SplitOnly = split
		if _, err := marshalCompactAndroidTunnel(settings); err == nil {
			t.Fatalf("accepted oversized route table (split=%v)", split)
		}
	}
}
