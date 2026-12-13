//go:build darwin && !ios

package acktier

import (
	"context"
	"errors"
	"fmt"
	"net"
	"net/netip"
	"os/exec"
	"slices"
	"strconv"
	"strings"
	"time"

	"github.com/ackwrap/acktier/pkg/types"
	"github.com/sagernet/sing/common/control"
)

func runDarwinNetworkCommand(path string, args ...string) error {
	ctx, cancel := context.WithTimeout(context.Background(), 4*time.Second)
	defer cancel()
	return exec.CommandContext(ctx, path, args...).Run()
}

func configureStandaloneCard(name string, self types.PeerNode) error {
	iface, err := net.InterfaceByName(name)
	if err != nil {
		return errors.New("Unable to locate independent utun created by AckTier")
	}
	addrs, err := iface.Addrs()
	if err != nil {
		return errors.New("Unable to read AckTier address for independent utun")
	}
	has := func(wanted netip.Addr) bool {
		return slices.ContainsFunc(addrs, func(addr net.Addr) bool {
			prefix, err := netip.ParsePrefix(addr.String())
			return err == nil && prefix.Addr() == wanted
		})
	}
	if !self.IPv4.Is4() || !has(self.IPv4) {
		return errors.New("AckTier Independent utun Unconfigured Group Network IPv4 Address")
	}
	if self.IPv6.IsValid() && !has(self.IPv6) {
		prefix := netip.PrefixFrom(self.IPv6, types.OverlayIPv6Prefix.Bits())
		if err := runDarwinNetworkCommand("/sbin/ifconfig", name, "inet6", prefix.Addr().String(), "prefixlen", strconv.Itoa(prefix.Bits()), "alias"); err != nil {
			return fmt.Errorf("Could not add IPv6 address for AckTier standalone utun: %w", err)
		}
	}
	return nil
}

func standaloneDeviceError(err error) error {
	if strings.Contains(err.Error(), "utun") {
		return errors.New("AckTier could not create the utun interface. Check Ackwrap's root permissions")
	}
	return nil
}

func underlayDNSServers(ctx context.Context, iface *control.Interface) ([]netip.Addr, error) {
	ctx, cancel := context.WithTimeout(ctx, 3*time.Second)
	defer cancel()
	output, err := exec.CommandContext(ctx, "/usr/sbin/scutil", "--dns").Output()
	if err != nil {
		return nil, err
	}
	var servers []netip.Addr
	for _, resolver := range strings.Split(string(output), "resolver #") {
		var nameservers []netip.Addr
		matchesInterface := false
		for _, line := range strings.Split(resolver, "\n") {
			key, value, ok := strings.Cut(line, ":")
			if !ok {
				continue
			}
			key, value = strings.TrimSpace(key), strings.TrimSpace(value)
			switch {
			case key == "if_index":
				index, _, _ := strings.Cut(value, " ")
				matchesInterface = index == strconv.Itoa(iface.Index)
			case strings.HasPrefix(key, "nameserver["):
				if server, err := netip.ParseAddr(value); err == nil {
					nameservers = append(nameservers, server)
				}
			}
		}
		if matchesInterface {
			for _, server := range nameservers {
				if !slices.Contains(servers, server) {
					servers = append(servers, server)
				}
			}
		}
	}
	return servers, nil
}
