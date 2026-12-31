package service

import (
	"context"
	"net"

	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/adapter/outbound"
	C "github.com/sagernet/sing-box/constant"
	"github.com/sagernet/sing-box/log"
	"github.com/sagernet/sing/common/buf"
	"github.com/sagernet/sing/common/bufio"
	M "github.com/sagernet/sing/common/metadata"
	N "github.com/sagernet/sing/common/network"
)

type embeddedOutboundRegistry struct{ *outbound.Registry }

func (r embeddedOutboundRegistry) CreateOutbound(ctx context.Context, router adapter.Router, logger log.ContextLogger, tag, outboundType string, options any) (adapter.Outbound, error) {
	if packetTunnelIPv6 != nil {
		ctx = packetTunnelNodeContext(ctx, options)
	}
	instance, err := r.Registry.CreateOutbound(ctx, router, logger, tag, outboundType, options)
	if err == nil && outboundType == C.TypeShadowsocksR {
		return &embeddedSSROutbound{Outbound: instance}, nil
	}
	return instance, err
}

type embeddedSSROutbound struct{ adapter.Outbound }

func (o *embeddedSSROutbound) DialContext(ctx context.Context, network string, destination M.Socksaddr) (net.Conn, error) {
	if N.NetworkName(network) != N.NetworkUDP {
		return o.Outbound.DialContext(ctx, network, destination)
	}
	conn, err := o.ListenPacket(ctx, destination)
	if err != nil {
		return nil, err
	}
	return bufio.NewBindPacketConn(conn, destination), nil
}

func (o *embeddedSSROutbound) ListenPacket(ctx context.Context, destination M.Socksaddr) (net.PacketConn, error) {
	conn, err := o.Outbound.ListenPacket(ctx, destination)
	if err != nil {
		return nil, err
	}
	return &ssrDomainPacketConn{PacketConn: conn}, nil
}

// The default net.PacketConn adapter converts Socksaddr to UDPAddr, which
// drops an FQDN before the SSR transport can encode or forward it.
type ssrDomainPacketConn struct{ net.PacketConn }

var _ N.NetPacketConn = (*ssrDomainPacketConn)(nil)

func (c *ssrDomainPacketConn) ReadPacket(buffer *buf.Buffer) (M.Socksaddr, error) {
	_, address, err := buffer.ReadPacketFrom(c.PacketConn)
	if err != nil {
		return M.Socksaddr{}, err
	}
	return M.SocksaddrFromNet(address).Unwrap(), nil
}

func (c *ssrDomainPacketConn) WritePacket(buffer *buf.Buffer, destination M.Socksaddr) error {
	defer buffer.Release()
	_, err := c.PacketConn.WriteTo(buffer.Bytes(), destination)
	return err
}
