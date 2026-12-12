//go:build linux || windows || darwin

package acktier

import (
	"context"
	"errors"
	"fmt"
	"os"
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
	if !status.NetworkAuthorized || status.NetworkError != "" || !m.session.cardReady() {
		return Overview{DaemonRunning: true, SelfHostname: m.session.hostname, Status: &client.StatusResponse{
			State: "WaitingForControl", TUNName: status.TUNName,
			ControlMapPath: status.ControlMapPath, ControlViaRelay: status.ControlViaRelay,
		}}
	}
	// The cockpit needs mesh telemetry, not underlay endpoints or the SDK's
	// unfiltered operating-system error strings.
	status.ServerURL, status.NetworkWarning = "", ""
	if status.Decentralized != nil {
		status.Decentralized.PendingJoins = nil
		status.Decentralized.Relays = nil
	}
	status.MaxRelayMbps = max(0, status.MaxRelayMbps)
	for i := range status.Peers {
		status.Peers[i].DirectAddr = ""
	}
	mesh := node.MeshStatus()
	return Overview{DaemonRunning: true, SelfHostname: m.session.hostname, Status: &status, Mesh: &mesh}
}

// UpdateHostname applies a saved name to the existing session, if any.
// The caller serializes updates with start and stop.
func (m *Manager) UpdateHostname(ctx context.Context, hostname string) (bool, error) {
	hostname = deviceHostname(hostname)
	m.mu.Lock()
	session := m.session
	if session == nil || (session.hostname == hostname && !session.hostnameSyncPending) {
		m.mu.Unlock()
		return false, nil
	}
	m.mu.Unlock()

	err := session.node.SetHostname(ctx, hostname)
	m.mu.Lock()
	session.hostnameSyncPending = err != nil
	if err == nil {
		session.hostname = hostname
	}
	m.mu.Unlock()
	return err == nil, err
}

func (m *Manager) authorizedNode() (*client.Node, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.session != nil {
		node := m.session.node
		status := node.Status()
		if status.NetworkAuthorized && status.NetworkError == "" && m.session.cardReady() {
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
	if !ValidPeerTransport(peer, proto) {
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

func (m *Manager) SetPeerRelay(peer, relay string, hops []types.PeerRelayHopSpec) error {
	node, err := m.authorizedNode()
	if err != nil {
		return err
	}
	if err := node.SetPeerRelayPath(peer, relay, hops); err != nil {
		var pathErr *os.PathError
		if errors.As(err, &pathErr) {
			return errors.New("Could not save AckTier relay path")
		}
		return fmt.Errorf("%w: %w", ErrInvalidPeerRelay, err)
	}
	return nil
}
