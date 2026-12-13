//go:build linux && !android

package acktier

import (
	"errors"
	"fmt"
	"net"
	"net/netip"
	"os"

	"github.com/ackwrap/acktier/pkg/client"
	"github.com/sagernet/netlink"
	"golang.org/x/sys/unix"
)

func configureMeshRoutes(link netlink.Link, ipv4, ipv6 netip.Prefix, status func() client.StatusResponse) error {
	local := make(map[netip.Prefix]bool, 2)
	for _, prefix := range []netip.Prefix{ipv4, ipv6} {
		if prefix.IsValid() {
			if !prefix.Addr().IsGlobalUnicast() || prefix.Bits() != prefix.Addr().BitLen() {
				return errors.New("AckTier assigned an invalid mesh host address")
			}
			local[prefix] = true
		}
	}
	peers := make(map[netip.Prefix]bool)
	if len(local) > 0 {
		// The SDK's route list also contains approved subnets and MagicDNS.
		// Use member addresses from the applied map so neither is installed.
		for _, peer := range status().Peers {
			for _, value := range []string{peer.IPv4, peer.IPv6} {
				addr, err := netip.ParseAddr(value)
				if err != nil || !addr.IsGlobalUnicast() || addr.Is4In6() {
					continue
				}
				if addr.Is4() && !ipv4.IsValid() || addr.Is6() && !ipv6.IsValid() {
					continue
				}
				prefix := netip.PrefixFrom(addr, addr.BitLen())
				if !local[prefix] {
					peers[prefix] = true
				}
			}
		}
	}
	if err := netlink.LinkSetMTU(link, meshMTU); err != nil {
		return errors.New("Could not set the AckTier interface MTU")
	}
	routes, err := netlink.RouteListFiltered(netlink.FAMILY_ALL,
		&netlink.Route{Table: unix.RT_TABLE_MAIN}, netlink.RT_FILTER_TABLE)
	if err != nil {
		return errors.New("Could not read the Linux routing table for AckTier")
	}
	addresses, err := netlink.AddrList(link, netlink.FAMILY_ALL)
	if err != nil {
		return errors.New("Could not read the AckTier interface addresses")
	}
	index := link.Attrs().Index
	for _, route := range routes {
		if route.LinkIndex == index || route.Dst == nil {
			continue
		}
		bits, _ := route.Dst.Mask.Size()
		if bits == 0 {
			continue
		}
		for prefix := range local {
			if route.Dst.Contains(net.IP(prefix.Addr().AsSlice())) {
				return errors.New("An AckTier interface address overlaps an existing Linux route")
			}
		}
		for prefix := range peers {
			if route.Dst.Contains(net.IP(prefix.Addr().AsSlice())) {
				return errors.New("An AckTier member address overlaps an existing Linux route")
			}
		}
	}
	for _, route := range routes {
		if route.LinkIndex != index || route.Dst == nil || route.Protocol != unix.RTPROT_STATIC {
			continue
		}
		prefix, err := netip.ParsePrefix(route.Dst.String())
		if err == nil && peers[prefix] {
			delete(peers, prefix)
			continue
		}
		if err := netlink.RouteDel(&route); err != nil && !errors.Is(err, unix.ESRCH) {
			return errors.New("Could not remove an obsolete AckTier member route")
		}
	}
	for _, address := range addresses {
		if address.IP.IsLinkLocalUnicast() {
			continue
		}
		prefix, err := netip.ParsePrefix(address.IPNet.String())
		if err == nil && local[prefix] {
			delete(local, prefix)
			continue
		}
		if err := netlink.AddrDel(link, &address); err != nil && !errors.Is(err, unix.EADDRNOTAVAIL) {
			return errors.New("Could not remove an obsolete AckTier address")
		}
	}
	for prefix := range local {
		address := netlink.Addr{IPNet: meshIPNet(prefix)}
		if prefix.Addr().Is6() {
			address.Flags = unix.IFA_F_NODAD
		}
		if err := netlink.AddrAdd(link, &address); err != nil && !errors.Is(err, os.ErrExist) {
			return errors.New("Could not assign the AckTier interface address")
		}
	}
	if !ipv4.IsValid() && !ipv6.IsValid() {
		return netlink.LinkSetDown(link)
	}
	if err := netlink.LinkSetUp(link); err != nil {
		return fmt.Errorf("Could not enable the AckTier interface: %w", err)
	}
	for prefix := range peers {
		route := netlink.Route{
			LinkIndex: index, Dst: meshIPNet(prefix), Scope: netlink.SCOPE_LINK,
			Protocol: unix.RTPROT_STATIC, Table: unix.RT_TABLE_MAIN,
		}
		if err := netlink.RouteAdd(&route); err != nil {
			return fmt.Errorf("Could not add the AckTier member route: %w", err)
		}
	}
	return nil
}

func meshIPNet(prefix netip.Prefix) *net.IPNet {
	return &net.IPNet{IP: net.IP(prefix.Addr().AsSlice()), Mask: net.CIDRMask(prefix.Bits(), prefix.Addr().BitLen())}
}
