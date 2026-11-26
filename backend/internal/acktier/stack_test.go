//go:build windows && with_gvisor

package acktier

import (
	"context"
	"errors"
	"testing"

	"github.com/sagernet/gvisor/pkg/buffer"
	"github.com/sagernet/gvisor/pkg/tcpip"
	"github.com/sagernet/gvisor/pkg/tcpip/header"
	"github.com/sagernet/gvisor/pkg/tcpip/link/channel"
	"github.com/sagernet/gvisor/pkg/tcpip/stack"
	box "github.com/sagernet/sing-box"
	"github.com/sagernet/sing-box/include"
	"github.com/sagernet/sing-box/option"
	tuninbound "github.com/sagernet/sing-box/protocol/tun"
	tun "github.com/sagernet/sing-tun"
	"github.com/sagernet/sing/common/json"
	"github.com/sagernet/sing/service"
)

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
		Endpoint: channel.New(0, d.options.MTU, ""),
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

func startProxy(t *testing.T, ctx context.Context, manager *Manager) {
	t.Helper()
	ctx = include.Context(ctx)
	opened := false
	ctx = service.ContextWith[tuninbound.DeviceFactory](ctx, func(options tun.Options) (tun.Tun, error) {
		if opened {
			return nil, errors.New("sing-box opened the shared interface twice")
		}
		opened = true
		device, err := manager.OpenCoreTUN(options, true)
		if err != nil {
			return nil, err
		}
		return &memoryStackDevice{sharedTUN: device.(*sharedTUN)}, nil
	})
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
