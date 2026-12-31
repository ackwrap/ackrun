package service

import (
	"context"
	"errors"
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

func newPacketTunnelUDP(ctx context.Context, logger log.ContextLogger, tag string, options option.RemoteDNSServerOptions) (adapter.DNSTransport, error) {
	platform, _ := singservice.FromContext[adapter.PlatformInterface](ctx).(*mobilePlatform)
	server := options.DNSServerAddressOptions.Build()
	if platform == nil || !platform.hasPacketTunnelPath() || !server.Addr.Is4() ||
		options.Detour != "" || options.BindInterface != "" || options.Inet4BindAddress != nil {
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
	if err == nil || ctx.Err() != nil || !destination.Addr.Is4() ||
		(!errors.Is(err, syscall.ENETUNREACH) && !errors.Is(err, syscall.EHOSTUNREACH) && !errors.Is(err, syscall.EADDRNOTAVAIL)) {
		return conn, err
	}
	mapped := d.synthesize(destination.Addr)
	if !mapped.Is6() || mapped.Is4In6() || ctx.Err() != nil {
		return nil, err
	}
	// Retry the same server via the same core dialer, including TCP retries
	// for truncated DNS responses. Keep the configured port and socket policy.
	destination.Addr = mapped
	conn, retryErr := d.Dialer.DialContext(ctx, network, destination)
	if retryErr != nil {
		return nil, errors.Join(err, retryErr)
	}
	d.platform.nat64.Store(true)
	return conn, nil
}

// Limit synthesis to the node's own dialer. DNS answers sent to the device,
// connections through another outbound, and proxy destinations stay unchanged.
func packetTunnelNodeContext(ctx context.Context, options any) context.Context {
	server, ok := options.(option.ServerOptionsWrapper)
	if !ok || !server.TakeServerOptions().ServerIsDomain() {
		return ctx
	}
	if wrapper, ok := options.(option.DialerOptionsWrapper); ok {
		d := wrapper.TakeDialerOptions()
		if d.Detour != "" || d.BindInterface != "" || d.Inet4BindAddress != nil {
			return ctx
		}
	}
	platform, _ := singservice.FromContext[adapter.PlatformInterface](ctx).(*mobilePlatform)
	router := singservice.FromContext[adapter.DNSRouter](ctx)
	if platform == nil || !platform.hasPacketTunnelPath() || router == nil {
		return ctx
	}
	ctx = singservice.ContextWithRegistry(ctx, singservice.RegistryFromContext(ctx).Clone())
	return singservice.ContextWith[adapter.DNSRouter](ctx, &packetTunnelNodeResolver{
		router, platform, server.TakeServerOptions().Server, packetTunnelIPv6,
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
	if err != nil || !r.platform.nat64.Load() || !strings.EqualFold(host, r.host) || ctx.Err() != nil {
		return addrs, err
	}
	// Keep native AAAA records and the original IPv4 addresses available.
	var translated []netip.Addr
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
