//go:build !linux && !windows && !darwin && !android && !ios

package acktier

import (
	"context"
	"net"

	"github.com/ackwrap/acktier/pkg/client"
	"github.com/ackwrap/acktier/pkg/types"
)

type Manager struct{}

func NewManager(string, net.Dialer) *Manager { return &Manager{} }

func (*Manager) SetDialer(net.Dialer) {}

func (*Manager) SetPacketDeviceFactory(func() (client.PacketDevice, error)) {}

func (*Manager) Status() Status { return Status{Status: "unsupported"} }

func (*Manager) ActiveServerURL() string { return "" }

func (*Manager) P2PAdmin() (*client.Node, error) { return nil, ErrUnsupported }

func (*Manager) P2PPolicy() (*P2PPolicySnapshot, error) { return nil, ErrUnsupported }

func (*Manager) PublishP2PPolicy([]byte, string, uint64) (*P2PStatus, error) {
	return nil, ErrUnsupported
}

func (m *Manager) Start(context.Context, Config) (Status, error) {
	return m.Status(), ErrUnsupported
}

func (*Manager) Stop() error { return nil }

func (*Manager) Overview() Overview { return Overview{} }

func (*Manager) UpdateHostname(context.Context, string) (bool, error) { return false, nil }

func (*Manager) Ping(context.Context, string) (*client.PingResult, error) {
	return nil, ErrUnsupported
}

func (*Manager) NetCheck(context.Context) (*client.NetCheckReport, error) {
	return nil, ErrUnsupported
}

func (*Manager) LookupDNS(string) (DNSResult, error) { return DNSResult{}, ErrUnsupported }

func (*Manager) RefreshNetwork() error { return ErrUnsupported }

func (*Manager) SetPeerTransport(string, types.TransportProto) error { return ErrUnsupported }

func (*Manager) SetPeerRelay(string, string, []types.PeerRelayHopSpec) error { return ErrUnsupported }
