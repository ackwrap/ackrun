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
	tun "github.com/sagernet/sing-tun"
	"github.com/sagernet/sing/common/control"
)

const meshMTU = 1280

func openPlatformTUN(options tun.Options) (*sharedTUN, error) {
	raw, err := tun.New(options)
	if err != nil {
		return nil, err
	}
	return &sharedTUN{
		Tun:     raw,
		options: options,
		addAliases: func(addresses meshAddresses) (func() error, error) {
			name, err := raw.Name()
			if err != nil {
				return nil, fmt.Errorf("无法定位 sing-box utun: %w", err)
			}
			return assignMeshAddresses(name, addresses)
		},
	}, nil
}

func assignMeshAddresses(name string, addresses meshAddresses) (func() error, error) {
	iface, err := net.InterfaceByName(name)
	if err != nil {
		return nil, fmt.Errorf("无法读取 sing-box utun: %w", err)
	}
	var cleanup []func() error
	remove := func() error {
		var errs error
		for _, undo := range slices.Backward(cleanup) {
			errs = errors.Join(errs, undo())
		}
		return errs
	}
	for _, prefix := range []netip.Prefix{addresses.ipv4, addresses.ipv6} {
		if !prefix.IsValid() {
			continue
		}
		ip := prefix.Addr().String()
		family, routeFamily := "inet", "-inet"
		args := []string{name, family, ip, ip, "netmask", "255.255.255.255", "alias"}
		if prefix.Addr().Is6() {
			family, routeFamily = "inet6", "-inet6"
			args = []string{name, family, ip, "prefixlen", "128", "alias"}
		}
		if err := runDarwinNetworkCommand("/sbin/ifconfig", args...); err != nil {
			return nil, errors.Join(fmt.Errorf("无法添加 AckTier utun 地址: %w", err), remove())
		}
		cleanup = append(cleanup, func() error {
			return runDarwinNetworkCommand("/sbin/ifconfig", name, family, ip, "-alias")
		})
		network := prefix.Masked().String()
		if err := runDarwinNetworkCommand("/sbin/route", "-q", "-n", "add", routeFamily, "-net", network, "-interface", name, "-ifa", ip); err != nil {
			return nil, errors.Join(fmt.Errorf("无法添加 AckTier utun 路由: %w", err), remove())
		}
		cleanup = append(cleanup, func() error {
			return runDarwinNetworkCommand("/sbin/route", "-q", "-n", "delete", routeFamily, "-net", network, "-interface", name)
		})
	}
	if iface.MTU > meshMTU {
		if err := runDarwinNetworkCommand("/sbin/ifconfig", name, "mtu", strconv.Itoa(meshMTU)); err != nil {
			return nil, errors.Join(fmt.Errorf("无法设置 AckTier utun MTU: %w", err), remove())
		}
		cleanup = append(cleanup, func() error {
			current, err := net.InterfaceByName(name)
			if err != nil || current.MTU != meshMTU {
				return err
			}
			return runDarwinNetworkCommand("/sbin/ifconfig", name, "mtu", strconv.Itoa(iface.MTU))
		})
	}
	return remove, nil
}

func runDarwinNetworkCommand(path string, args ...string) error {
	ctx, cancel := context.WithTimeout(context.Background(), 4*time.Second)
	defer cancel()
	return exec.CommandContext(ctx, path, args...).Run()
}

func configureStandaloneCard(name string, self types.PeerNode) error {
	iface, err := net.InterfaceByName(name)
	if err != nil {
		return errors.New("无法定位 AckTier 创建的独立 utun")
	}
	addrs, err := iface.Addrs()
	if err != nil {
		return errors.New("无法读取 AckTier 独立 utun 的地址")
	}
	has := func(wanted netip.Addr) bool {
		return slices.ContainsFunc(addrs, func(addr net.Addr) bool {
			prefix, err := netip.ParsePrefix(addr.String())
			return err == nil && prefix.Addr() == wanted
		})
	}
	if !self.IPv4.Is4() || !has(self.IPv4) {
		return errors.New("AckTier 独立 utun 未配置组网 IPv4 地址")
	}
	if self.IPv6.IsValid() && !has(self.IPv6) {
		prefix := netip.PrefixFrom(self.IPv6, types.OverlayIPv6Prefix.Bits())
		if err := runDarwinNetworkCommand("/sbin/ifconfig", name, "inet6", prefix.Addr().String(), "prefixlen", strconv.Itoa(prefix.Bits()), "alias"); err != nil {
			return fmt.Errorf("无法添加 AckTier 独立 utun 的 IPv6 地址: %w", err)
		}
	}
	return nil
}

func standaloneDeviceError(err error) error {
	if strings.Contains(err.Error(), "utun") {
		return errors.New("AckTier 无法创建 utun 网卡，请检查 Ackwrap 的 root 权限")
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
