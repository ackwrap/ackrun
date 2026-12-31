package service

import (
	"context"
	"errors"
	"fmt"
	"net"
	"net/netip"
	"strings"
	"syscall"

	"github.com/sagernet/sing-box/adapter"
	C "github.com/sagernet/sing-box/constant"
	"github.com/sagernet/sing-box/dns"
	"github.com/sagernet/sing-box/dns/transport"
	"github.com/sagernet/sing-box/log"
	"github.com/sagernet/sing-box/option"
	M "github.com/sagernet/sing/common/metadata"
	N "github.com/sagernet/sing/common/network"
	singservice "github.com/sagernet/sing/service"
)

// The iOS host synthesizes addresses through Darwin. Android supplies the
// physical link's NAT64 prefix instead. Neither path sends names to the OS.
var packetTunnelIPv6 func(netip.Addr) netip.Addr

func (p *mobilePlatform) mobileDNSPath(ctx context.Context) bool {
	if p == nil || p.host == nil {
		return false
	}
	if p.hasPacketTunnelPath() {
		return true
	}
	// The observed prefix belongs to Android's preferred link. A dialer
	// inheriting a global network policy may use a different link.
	network := singservice.FromContext[adapter.NetworkManager](ctx)
	if network == nil || !p.UsePlatformAutoDetectInterfaceControl() {
		return false
	}
	defaults := network.DefaultOptions()
	return defaults.BindInterface == "" && defaults.NetworkStrategy == nil &&
		len(defaults.NetworkType) == 0 && len(defaults.FallbackNetworkType) == 0
}

func (p *mobilePlatform) synthesizeIPv6(ip netip.Addr) netip.Addr {
	if p.hasPacketTunnelPath() {
		if packetTunnelIPv6 == nil {
			return netip.Addr{}
		}
		return packetTunnelIPv6(ip)
	}
	if p.monitor == nil || !ip.Is4() || !ip.IsGlobalUnicast() || ip.IsPrivate() {
		return netip.Addr{}
	}
	p.monitor.mu.Lock()
	prefix := p.monitor.nat64Prefix
	p.monitor.mu.Unlock()
	// Android LinkProperties supplies a /96. RFC 6052 puts the IPv4
	// address in the low 32 bits. Never guess a prefix on older devices.
	if prefix.Bits() != 96 || !prefix.Addr().IsGlobalUnicast() || prefix.Addr().Is4In6() {
		return netip.Addr{}
	}
	v6, v4 := prefix.Addr().As16(), ip.As4()
	copy(v6[12:], v4[:])
	return netip.AddrFrom16(v6)
}

func packetTunnelDefaultPath(d option.DialerOptions) bool {
	return d.Detour == "" && d.BindInterface == "" && d.Inet4BindAddress == nil && d.Inet6BindAddress == nil &&
		d.NetworkStrategy == nil && len(d.NetworkType) == 0 && len(d.FallbackNetworkType) == 0
}

func newPacketTunnelUDP(ctx context.Context, logger log.ContextLogger, tag string, options option.RemoteDNSServerOptions) (adapter.DNSTransport, error) {
	platform, _ := singservice.FromContext[adapter.PlatformInterface](ctx).(*mobilePlatform)
	server := options.DNSServerAddressOptions.Build()
	if !platform.mobileDNSPath(ctx) || !server.Addr.Is4() ||
		!packetTunnelDefaultPath(options.DialerOptions) {
		return transport.NewUDP(ctx, logger, tag, options)
	}
	dialer, err := dns.NewRemoteDialer(ctx, options)
	if err != nil {
		return nil, err
	}
	if server.Port == 0 {
		server.Port = 53
	}
	return transport.NewUDPRaw(logger, dns.NewTransportAdapterWithRemoteOptions(C.DNSTypeUDP, tag, options),
		&packetTunnelDNSDialer{dialer, platform, platform.synthesizeIPv6}, server), nil
}

type packetTunnelDNSDialer struct {
	N.Dialer
	platform   *mobilePlatform
	synthesize func(netip.Addr) netip.Addr
}

func (d *packetTunnelDNSDialer) DialContext(ctx context.Context, network string, destination M.Socksaddr) (net.Conn, error) {
	conn, err := d.Dialer.DialContext(ctx, network, destination)
	if err == nil || ctx.Err() != nil || !destination.Addr.Is4() || d.synthesize == nil {
		return conn, err
	}
	ios := d.platform.hasPacketTunnelPath()
	noRoute := errors.Is(err, syscall.ENETUNREACH) || errors.Is(err, syscall.EHOSTUNREACH) || errors.Is(err, syscall.EADDRNOTAVAIL)
	if !noRoute && (ios || !errors.Is(err, syscall.EAFNOSUPPORT)) {
		return conn, err
	}
	label := "Android DNS"
	if ios {
		label = "iOS DNS"
	}
	mapped := d.synthesize(destination.Addr)
	if ctx.Err() != nil {
		return nil, ctx.Err()
	}
	if !mapped.Is6() || mapped.Is4In6() {
		// A link may not advertise NAT64 even when native IPv6 works. Only
		// the bundled AliDNS endpoint has a known equivalent IPv6 service.
		// Never send a custom resolver's requests to a different provider.
		if destination.Port != 53 || destination.Addr != netip.MustParseAddr("223.5.5.5") {
			return nil, fmt.Errorf("%s: no synthesized IPv6 address: %w", label, err)
		}
		mapped = netip.MustParseAddr("2400:3200::1")
	}
	// Use the original core dialer for both UDP and truncated-response TCP.
	destination.Addr = mapped
	conn, retryErr := d.Dialer.DialContext(ctx, network, destination)
	if retryErr != nil {
		// A synthesized address embeds the resolver IP and isn't in the
		// configured list of secrets. Don't print the retry's remote address.
		var errno syscall.Errno
		if errors.As(retryErr, &errno) {
			return nil, fmt.Errorf("%s: %w (IPv6 retry: %w)", label, err, errno)
		}
		return nil, fmt.Errorf("%s: IPv6 retry failed: %w", label, err)
	}
	d.platform.needsIPv6.Store(true)
	return conn, nil
}

// Limit synthesis to a direct outbound's own lookups or the proxy server
// itself. Don't change DNS replies sent to the device or proxy destinations.
func packetTunnelNodeContext(ctx context.Context, options any) context.Context {
	var host string
	if _, direct := options.(*option.DirectOutboundOptions); !direct {
		server, ok := options.(option.ServerOptionsWrapper)
		if !ok || !server.TakeServerOptions().ServerIsDomain() {
			return ctx
		}
		host = server.TakeServerOptions().Server
	}
	if wrapper, ok := options.(option.DialerOptionsWrapper); ok && !packetTunnelDefaultPath(wrapper.TakeDialerOptions()) {
		return ctx
	}
	platform, _ := singservice.FromContext[adapter.PlatformInterface](ctx).(*mobilePlatform)
	router := singservice.FromContext[adapter.DNSRouter](ctx)
	if !platform.mobileDNSPath(ctx) || router == nil {
		return ctx
	}
	ctx = singservice.ContextWithRegistry(ctx, singservice.RegistryFromContext(ctx).Clone())
	return singservice.ContextWith[adapter.DNSRouter](ctx, &packetTunnelNodeResolver{
		router, platform, host, platform.synthesizeIPv6,
	})
}

type packetTunnelNodeResolver struct {
	adapter.DNSRouter
	platform   *mobilePlatform
	host       string
	synthesize func(netip.Addr) netip.Addr
}

func (r *packetTunnelNodeResolver) Lookup(ctx context.Context, host string, opts adapter.DNSQueryOptions) ([]netip.Addr, error) {
	addrs, err := r.DNSRouter.Lookup(ctx, host, opts)
	if err != nil || !r.platform.needsIPv6.Load() || r.synthesize == nil || ctx.Err() != nil ||
		(r.host != "" && !strings.EqualFold(host, r.host)) {
		return addrs, err
	}
	// Prefer native AAAA even for UDP, where a local IPv4 listen can succeed
	// before the first write fails. Don't reorder the shared DNS result.
	var translated []netip.Addr
	for _, addr := range addrs {
		if addr.Is6() && !addr.Is4In6() {
			translated = append(translated, addr)
		}
	}
	if len(translated) > 0 {
		for _, addr := range addrs {
			if addr.Is4() || addr.Is4In6() {
				translated = append(translated, addr)
			}
		}
		return translated, nil
	}
	for _, addr := range addrs {
		if addr.Is4() {
			if mapped := r.synthesize(addr); mapped.Is6() && !mapped.Is4In6() {
				translated = append(translated, mapped)
			}
		}
	}
	if len(translated) == 0 {
		return addrs, nil
	}
	return append(translated, addrs...), nil
}
