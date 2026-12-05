package embeddedssr

import (
	"context"
	"net"

	"github.com/ackwrap/ackrun/experiments/embedded-ssr/internal/patchssr/protocol/shadowsocksr"
	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/log"
	"github.com/sagernet/sing-box/option"
	"github.com/sagernet/sing/common/buf"
	"github.com/sagernet/sing/common/bufio"
	M "github.com/sagernet/sing/common/metadata"
	N "github.com/sagernet/sing/common/network"
)

func newSSROutbound(ctx context.Context, router adapter.Router, logger log.ContextLogger, tag string, options option.ShadowsocksROutboundOptions) (adapter.Outbound, error) {
	implementation, err := shadowsocksr.NewOutbound(ctx, router, logger, tag, options)
	if err != nil {
		return nil, err
	}
	return &ssrOutbound{Outbound: implementation}, nil
}

type ssrOutbound struct {
	adapter.Outbound
}

func (o *ssrOutbound) DialContext(ctx context.Context, network string, destination M.Socksaddr) (net.Conn, error) {
	if N.NetworkName(network) != N.NetworkUDP {
		return o.Outbound.DialContext(ctx, network, destination)
	}
	conn, err := o.ListenPacket(ctx, destination)
	if err != nil {
		return nil, err
	}
	return bufio.NewBindPacketConn(conn, destination), nil
}

func (o *ssrOutbound) ListenPacket(ctx context.Context, destination M.Socksaddr) (net.PacketConn, error) {
	conn, err := o.Outbound.ListenPacket(ctx, destination)
	if err != nil {
		return nil, err
	}
	return &domainPacketConn{PacketConn: conn}, nil
}

// sing's generic net.PacketConn adapter converts Socksaddr to UDPAddr,
// dropping the FQDN before the SSR transport can encode or forward it.
type domainPacketConn struct {
	net.PacketConn
}

var _ N.NetPacketConn = (*domainPacketConn)(nil)

func (c *domainPacketConn) ReadPacket(buffer *buf.Buffer) (M.Socksaddr, error) {
	_, address, err := buffer.ReadPacketFrom(c.PacketConn)
	if err != nil {
		return M.Socksaddr{}, err
	}
	return M.SocksaddrFromNet(address).Unwrap(), nil
}

func (c *domainPacketConn) WritePacket(buffer *buf.Buffer, destination M.Socksaddr) error {
	defer buffer.Release()
	_, err := c.PacketConn.WriteTo(buffer.Bytes(), destination)
	return err
}
