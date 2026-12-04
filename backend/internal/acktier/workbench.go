//go:build linux || windows || darwin

package acktier

import (
	"context"
	"errors"
	"strings"

	"github.com/ackwrap/acktier/pkg/client"
	"github.com/ackwrap/acktier/pkg/types"
)

func (m *Manager) Overview() Overview {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.session == nil {
		return Overview{}
	}
	node := m.session.node
	status := node.Status()
	if !status.NetworkAuthorized || status.NetworkError != "" {
		return Overview{DaemonRunning: true, Status: &client.StatusResponse{
			State: "WaitingForControl", TUNName: status.TUNName,
		}}
	}
	// The cockpit needs mesh telemetry, not underlay endpoints or the SDK's
	// unfiltered operating-system error strings.
	status.ServerURL, status.NetworkWarning = "", ""
	status.MaxRelayMbps = max(0, status.MaxRelayMbps)
	for i := range status.Peers {
		status.Peers[i].DirectAddr = ""
	}
	mesh := node.MeshStatus()
	return Overview{DaemonRunning: true, Status: &status, Mesh: &mesh}
}

func (m *Manager) authorizedNode() (*client.Node, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.session != nil {
		node := m.session.node
		status := node.Status()
		if status.NetworkAuthorized && status.NetworkError == "" {
			return node, nil
		}
	}
	return nil, ErrNotAuthorized
}

func (m *Manager) Ping(ctx context.Context, target string) (*client.PingResult, error) {
	node, err := m.authorizedNode()
	if err != nil {
		return nil, err
	}
	result, err := node.Ping(ctx, target)
	if err != nil {
		return nil, errors.New("AckTier could not reach the selected device")
	}
	result.Endpoint = ""
	return result, nil
}

func (m *Manager) NetCheck(ctx context.Context) (*client.NetCheckReport, error) {
	node, err := m.authorizedNode()
	if err != nil {
		return nil, err
	}
	result := node.NetCheck(ctx)
	return &result, nil
}

func (m *Manager) LookupDNS(name string) (DNSResult, error) {
	node, err := m.authorizedNode()
	if err != nil {
		return DNSResult{}, err
	}
	ipv4, ipv6, fqdn, ok := node.LookupDNS(name)
	if !ok {
		return DNSResult{}, errors.New("No AckTier MagicDNS result for this name")
	}
	result := DNSResult{FQDN: fqdn}
	if ipv4.IsValid() {
		result.IPv4 = ipv4.String()
	}
	if ipv6.IsValid() {
		result.IPv6 = ipv6.String()
	}
	return result, nil
}

func (m *Manager) RefreshNetwork() error {
	node, err := m.authorizedNode()
	if err != nil {
		return err
	}
	node.NotifyNetworkChange()
	return nil
}

var ErrInvalidPeerTransport = errors.New("Invalid peer or transport protocol")

func (m *Manager) SetPeerTransport(peer string, proto types.TransportProto) error {
	peer = strings.TrimSpace(peer)
	if peer == "" || len(peer) > 253 || !proto.Valid() {
		return ErrInvalidPeerTransport
	}
	node, err := m.authorizedNode()
	if err != nil {
		return err
	}
	if err := node.SetPeerTransport(peer, proto); err != nil {
		return ErrInvalidPeerTransport
	}
	return nil
}
