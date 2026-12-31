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

// Only the iOS host supplies address synthesis. Never send a hostname to the
// system resolver or infer a NAT64 prefix from the VPN's own addresses.
var packetTunnelIPv6 func(netip.Addr) netip.Addr

func packetTunnelDefaultPath(d option.DialerOptions) bool {
	return d.Detour == "" && d.BindInterface == "" && d.Inet4BindAddress == nil && d.Inet6BindAddress == nil &&
		d.NetworkStrategy == nil && len(d.NetworkType) == 0 && len(d.FallbackNetworkType) == 0
}

func newPacketTunnelUDP(ctx context.Context, logger log.ContextLogger, tag string, options option.RemoteDNSServerOptions) (adapter.DNSTransport, error) {
	platform, _ := singservice.FromContext[adapter.PlatformInterface](ctx).(*mobilePlatform)
	server := options.DNSServerAddressOptions.Build()
	if platform == nil || !platform.hasPacketTunnelPath() || !server.Addr.Is4() ||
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
		&packetTunnelDNSDialer{dialer, platform, packetTunnelIPv6}, server), nil
}

type packetTunnelDNSDialer struct {
	N.Dialer
	platform   *mobilePlatform
	synthesize func(netip.Addr) netip.Addr
}

func (d *packetTunnelDNSDialer) DialContext(ctx context.Context, network string, destination M.Socksaddr) (net.Conn, error) {
	conn, err := d.Dialer.DialContext(ctx, network, destination)
	if err == nil || ctx.Err() != nil || !destination.Addr.Is4() || d.synthesize == nil ||
		(!errors.Is(err, syscall.ENETUNREACH) && !errors.Is(err, syscall.EHOSTUNREACH) && !errors.Is(err, syscall.EADDRNOTAVAIL)) {
		return conn, err
	}
	mapped := d.synthesize(destination.Addr)
	if ctx.Err() != nil {
		return nil, ctx.Err()
	}
	if !mapped.Is6() || mapped.Is4In6() {
		// Darwin may not advertise NAT64 even when native IPv6 works. Only
		// the bundled AliDNS endpoint has a known equivalent IPv6 service.
		// Never send a custom resolver's requests to a different provider.
		if destination.Port != 53 || destination.Addr != netip.MustParseAddr("223.5.5.5") {
			return nil, fmt.Errorf("iOS DNS: no synthesized IPv6 address: %w", err)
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
			return nil, fmt.Errorf("iOS DNS: %w (IPv6 retry: %w)", err, errno)
		}
		return nil, fmt.Errorf("iOS DNS: IPv6 retry failed: %w", err)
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
	if platform == nil || !platform.hasPacketTunnelPath() || router == nil {
		return ctx
	}
	ctx = singservice.ContextWithRegistry(ctx, singservice.RegistryFromContext(ctx).Clone())
	return singservice.ContextWith[adapter.DNSRouter](ctx, &packetTunnelNodeResolver{
		router, platform, host, packetTunnelIPv6,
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
