//go:build linux && !android

package acktier

import (
	"net/netip"
	"os"
	"testing"

	"github.com/ackwrap/acktier/pkg/client"
	"github.com/sagernet/netlink"
)

func TestMeshHostRoutes(t *testing.T) {
	if os.Getenv("ACKWRAP_ACKTIER_TUN_TEST") != "1" {
		t.Skip("requires a disposable Linux network namespace and TUN")
	}
	self, err := os.Readlink("/proc/self/ns/net")
	if err != nil {
		t.Fatal(err)
	}
	host, err := os.Readlink("/proc/1/ns/net")
	if err != nil || self == host {
		t.Fatal("requires a dedicated network namespace")
	}
	status := client.StatusResponse{Peers: []client.PeerStatus{{
		IPv4: "10.77.78.3", IPv6: "fdab:abcd::3",
		ApprovedRoutes: []netip.Prefix{netip.MustParsePrefix("192.168.35.0/24")},
	}}}
	device, err := openStandalonePacketDevice(func() client.StatusResponse { return status })
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = device.Close() })
	v4 := netip.MustParsePrefix("10.77.77.2/32")
	v6 := netip.MustParsePrefix("fdab:abcd::2/128")
	checkRoutes := func(want int) {
		t.Helper()
		link, err := netlink.LinkByName(InterfaceName)
		if err != nil {
			t.Fatal(err)
		}
		routes, err := netlink.RouteList(link, netlink.FAMILY_ALL)
		if err != nil {
			t.Fatal(err)
		}
		members := 0
		for _, route := range routes {
			if route.Dst == nil {
				continue
			}
			switch route.Dst.String() {
			case "10.77.78.3/32", "fdab:abcd::3/128":
				members++
			case "192.168.35.0/24":
				t.Fatal("an advertised LAN was installed on the router")
			}
		}
		if members != want {
			t.Fatalf("got %d member routes, want %d", members, want)
		}
	}
	for range 2 {
		if err := device.Configure(v4, v6, status.Peers[0].ApprovedRoutes); err != nil {
			t.Fatal(err)
		}
		checkRoutes(2)
	}
	if err := device.Configure(netip.Prefix{}, netip.Prefix{}, nil); err != nil {
		t.Fatal(err)
	}
	checkRoutes(0)

	lan := &netlink.Dummy{LinkAttrs: netlink.LinkAttrs{Name: "test-lan"}}
	if err := netlink.LinkAdd(lan); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = netlink.LinkDel(lan) })
	lanAddress, err := netlink.ParseAddr("10.77.78.1/24")
	if err != nil {
		t.Fatal(err)
	}
	if err := netlink.AddrAdd(lan, lanAddress); err != nil {
		t.Fatal(err)
	}
	if err := netlink.LinkSetUp(lan); err != nil {
		t.Fatal(err)
	}
	if err := device.Configure(v4, v6, nil); err == nil {
		t.Fatal("an AckTier member would have taken over an existing LAN address")
	}
	checkRoutes(0)
}
