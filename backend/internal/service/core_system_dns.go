package service

import (
	"context"
	"errors"
	"net"
	"net/netip"
	"slices"
	"strconv"
	"strings"
	"sync"

	"github.com/sagernet/sing-box/option"
	tun "github.com/sagernet/sing-tun"

	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/model"
)

type desktopTUNDNS struct {
	platform      string
	interfaceName string
	addresses     []netip.Prefix
	servers       []netip.Addr
	inactive      string
	mu            sync.Mutex
	release       func()
}

// Use the same address calculation as the linked TUN's packet handler.
// Planning is also called while validating configurations, before any interface exists.
func planDesktopTUNDNS(platform string, config option.Options) *desktopTUNDNS {
	if platform != "darwin" && platform != "windows" {
		return nil
	}
	dns := &desktopTUNDNS{platform: platform, inactive: "当前配置未启用本机 TUN DNS"}
	var selected *option.TunInboundOptions
	for _, inbound := range config.Inbounds {
		options, ok := inbound.Options.(*option.TunInboundOptions)
		if !ok {
			continue
		}
		mode := tun.Options{DNSMode: options.DNSMode, AutoRoute: options.AutoRoute}
		if mode.DNSModeOrDefault() == tun.DNSModeDisabled {
			continue
		}
		if selected != nil {
			dns.inactive = "多个 TUN 入站配置了 DNS，无法确定本机解析器使用的网卡"
			return dns
		}
		selected = options
	}
	if selected == nil {
		return dns
	}
	if platform == "darwin" {
		if !selected.AutoRoute || config.DNS == nil || len(config.DNS.Servers) == 0 || len(selected.DNSAddress) != 0 {
			dns.inactive = "macOS 本机 DNS 接管需要自动路由和内嵌 DNS，且由 TUN 自动选择 DNS 地址"
			return dns
		}
		for _, server := range config.DNS.Servers {
			if server.Type == "local" {
				dns.inactive = "配置使用系统 DNS 作为上游，接管本机解析器会形成循环"
				return dns
			}
		}
	}
	options := tun.Options{DNSAddress: selected.DNSAddress}
	for _, prefix := range selected.Address {
		if prefix.Addr().Is4() {
			options.Inet4Address = append(options.Inet4Address, prefix)
		} else {
			options.Inet6Address = append(options.Inet6Address, prefix)
		}
	}
	dns.inactive = "TUN 配置没有可用的 DNS 地址"
	if len(options.DNSAddress) == 0 {
		// An implicit DNS server needs a peer address in at least one family.
		ipv4 := len(options.Inet4Address) > 0 && tun.HasNextAddress(options.Inet4Address[0], 1)
		ipv6 := len(options.Inet6Address) > 0 && tun.HasNextAddress(options.Inet6Address[0], 1)
		if !ipv4 && !ipv6 {
			return dns
		}
	}
	servers, err := options.DNSServerAddress()
	if err != nil || len(servers) == 0 {
		return dns
	}
	dns.inactive = ""
	dns.interfaceName = selected.InterfaceName
	dns.addresses = slices.Clone(selected.Address)
	dns.servers = servers
	return dns
}

func (d *desktopTUNDNS) start(ctx context.Context) error {
	if d.platform != "darwin" {
		return nil
	}
	if d.inactive != "" {
		logging.Info("core.system_dns", "%s", d.inactive)
		return nil
	}
	d.mu.Lock()
	defer d.mu.Unlock()
	if d.release != nil {
		return nil
	}
	release, err := activateDesktopTUNDNS(ctx, d)
	if err != nil {
		return err
	}
	d.release = release
	logging.Info("core.system_dns", "macOS 本机 DNS 已接管")
	return nil
}

func (d *desktopTUNDNS) close() {
	d.mu.Lock()
	defer d.mu.Unlock()
	if d.release != nil {
		d.release()
		d.release = nil
		logging.Info("core.system_dns", "macOS 本机 DNS 已恢复")
	}
}

func (d *desktopTUNDNS) status(ctx context.Context) model.RuntimeNetworkCheck {
	if d.inactive != "" {
		return model.RuntimeNetworkCheck{Status: "inactive", Message: d.inactive}
	}
	d.mu.Lock()
	defer d.mu.Unlock()
	if d.platform == "darwin" && d.release == nil {
		return model.RuntimeNetworkCheck{Status: "error", Message: "macOS 本机解析器接管未完成"}
	}
	if err := verifyDesktopTUNDNS(ctx, d); err != nil {
		return model.RuntimeNetworkCheck{Status: "error", Message: err.Error()}
	}
	return model.RuntimeNetworkCheck{Status: "verified", Message: "本机 TUN DNS 配置已核验"}
}

func (d *desktopTUNDNS) tunInterface() (net.Interface, error) {
	interfaces, err := net.Interfaces()
	if err != nil {
		return net.Interface{}, errors.New("无法读取本机网卡")
	}
	iface, found, err := findNativeTUNInterface(d.platform, d.interfaceName, d.addresses, interfaces, func(iface net.Interface) ([]net.Addr, error) {
		return iface.Addrs()
	})
	if err != nil || !found {
		return net.Interface{}, errors.New("找不到配置地址匹配的活动 TUN 网卡")
	}
	return iface, nil
}

func sameDNSServers(actual, configured []netip.Addr) bool {
	actual, configured = slices.Clone(actual), slices.Clone(configured)
	slices.SortFunc(actual, netip.Addr.Compare)
	slices.SortFunc(configured, netip.Addr.Compare)
	return slices.Equal(actual, configured)
}

func primaryDarwinNameservers(output string) []netip.Addr {
	output = strings.TrimSpace(output)
	if header, _, _ := strings.Cut(output, "\n"); header != "DNS configuration" {
		return nil
	}
	unscoped, _, _ := strings.Cut(output, "\nDNS configuration (")
	var primary []netip.Addr
	var primaryOrder uint32
	ambiguous := false
	for block := range strings.SplitSeq(unscoped, "\nresolver #") {
		var servers []netip.Addr
		order := uint32(200000) // macOS's default search order
		var domain string
		for line := range strings.SplitSeq(block, "\n") {
			key, value, _ := strings.Cut(line, ":")
			key, value = strings.TrimSpace(key), strings.TrimSpace(value)
			switch {
			case key == "domain":
				domain = value
			case key == "order":
				if number, err := strconv.ParseUint(value, 10, 32); err == nil {
					order = uint32(number)
				}
			case strings.HasPrefix(key, "nameserver["):
				if ip, err := netip.ParseAddr(value); err == nil {
					servers = append(servers, ip)
				}
			}
		}
		if domain != "" || len(servers) == 0 {
			continue
		}
		if len(primary) == 0 || order < primaryOrder {
			primary, primaryOrder, ambiguous = servers, order, false
		} else if order == primaryOrder && !sameDNSServers(primary, servers) {
			ambiguous = true
		}
	}
	if ambiguous {
		return nil
	}
	return primary
}
