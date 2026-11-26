//go:build with_gvisor

package sharedtun

import (
	"context"
	"errors"
	"net/netip"
	"testing"

	"github.com/sagernet/gvisor/pkg/buffer"
	"github.com/sagernet/gvisor/pkg/tcpip"
	"github.com/sagernet/gvisor/pkg/tcpip/header"
	"github.com/sagernet/gvisor/pkg/tcpip/link/channel"
	"github.com/sagernet/gvisor/pkg/tcpip/stack"
	box "github.com/sagernet/sing-box"
	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/include"
	"github.com/sagernet/sing-box/option"
	tun "github.com/sagernet/sing-tun"
	"github.com/sagernet/sing/common/json"
	"github.com/sagernet/sing/service"
)

// Only the TUN factory is supplied by the test platform. The embedded
// interface deliberately fails the test if this configuration calls an
// unexpected platform capability.
type memoryPlatform struct {
	adapter.PlatformInterface
	device *sharedTUN
	opened bool
}

func (p *memoryPlatform) Initialize(adapter.NetworkManager) error                { return nil }
func (p *memoryPlatform) UsePlatformAutoDetectInterfaceControl() bool            { return false }
func (p *memoryPlatform) UsePlatformInterface() bool                             { return true }
func (p *memoryPlatform) ProcessPlatformOptions(option.TunPlatformOptions) error { return nil }
func (p *memoryPlatform) UsePlatformDefaultInterfaceMonitor() bool               { return false }
func (p *memoryPlatform) UsePlatformNetworkInterfaces() bool                     { return false }
func (p *memoryPlatform) UnderNetworkExtension() bool                            { return false }
func (p *memoryPlatform) UsePlatformConnectionOwnerFinder() bool                 { return false }
func (p *memoryPlatform) UsePlatformNeighborResolver() bool                      { return false }
func (p *memoryPlatform) MyInterfaceAddress() []netip.Addr                       { return nil }

func (p *memoryPlatform) UsePlatformWIFIMonitor() bool { return false }
func (p *memoryPlatform) ClearDNSCache()               {}

func (p *memoryPlatform) OpenInterface(options *tun.Options, _ option.TunPlatformOptions) (tun.Tun, error) {
	if p.opened {
		return nil, errors.New("sing-box opened the shared interface twice")
	}
	if options.Name != p.device.mesh.Name() || options.MTU != uint32(p.device.mesh.MTU()) {
		return nil, errors.New("sing-box and AckTier disagree on the interface name or MTU")
	}
	p.opened = true
	return &memoryStackDevice{sharedTUN: p.device}, nil
}

// The real Windows server uses the system stack. The memory adapter supplies
// the gVisor link interface so the test exercises sing-box without installing
// the system stack's Windows firewall rule.
type memoryStackDevice struct{ *sharedTUN }

func (d *memoryStackDevice) WritePacket(packet *stack.PacketBuffer) (int, error) {
	view := packet.ToView()
	defer view.Release()
	return d.Write(view.AsSlice())
}

func (d *memoryStackDevice) NewEndpoint() (stack.LinkEndpoint, stack.NICOptions, error) {
	endpoint := &memoryLink{
		Endpoint: channel.New(0, uint32(d.mesh.MTU()), ""),
		device:   d,
	}
	go func() {
		for {
			packet, release, err := d.ReadPacket()
			if err != nil {
				return
			}
			_, dst := packetAddresses(packet)
			var protocol tcpip.NetworkProtocolNumber
			switch {
			case dst.Is4():
				protocol = header.IPv4ProtocolNumber
			case dst.Is6():
				protocol = header.IPv6ProtocolNumber
			default:
				release()
				continue
			}
			pkt := stack.NewPacketBuffer(stack.PacketBufferOptions{
				Payload:           buffer.MakeWithData(packet),
				IsForwardedPacket: true,
			})
			release()
			endpoint.InjectInbound(protocol, pkt)
			pkt.DecRef()
		}
	}()
	return endpoint, stack.NICOptions{}, nil
}

type memoryLink struct {
	*channel.Endpoint
	device *memoryStackDevice
}

func (l *memoryLink) WritePackets(packets stack.PacketBufferList) (int, tcpip.Error) {
	for i, packet := range packets.AsSlice() {
		if _, err := l.device.WritePacket(packet); err != nil {
			return i, &tcpip.ErrAborted{}
		}
	}
	return packets.Len(), nil
}

func startProxy(t *testing.T, ctx context.Context, device *sharedTUN) {
	t.Helper()
	ctx = include.Context(ctx)
	ctx = service.ContextWith[adapter.PlatformInterface](ctx, &memoryPlatform{device: device})
	options, err := json.UnmarshalExtendedContext[option.Options](ctx, []byte(`{
		"log": {"disabled": true},
		"inbounds": [{
			"type": "tun",
			"interface_name": "shared-test",
			"address": ["172.31.255.1/30"],
			"mtu": 1280,
			"stack": "gvisor",
			"dns_mode": "disabled"
		}],
		"outbounds": [{"type": "direct", "tag": "direct"}],
		"route": {
			"rules": [{"action": "route", "outbound": "direct", "override_address": "127.0.0.1"}],
			"final": "direct"
		}
	}`))
	if err != nil {
		t.Fatal(err)
	}
	proxy, err := box.New(box.Options{Context: ctx, Options: options})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		if err := proxy.Close(); err != nil {
			t.Errorf("close sing-box: %v", err)
		}
	})
	if err := proxy.Start(); err != nil {
		t.Fatal(err)
	}
}
