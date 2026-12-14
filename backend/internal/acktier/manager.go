//go:build linux || windows || darwin || android || ios

package acktier

import (
	"context"
	"errors"
	"net"
	"strconv"
	"sync"
	"sync/atomic"

	"github.com/ackwrap/acktier/pkg/client"

	"github.com/ackwrap/ackrun/internal/logging"
)

type meshSession struct {
	node                *client.Node
	close               func() error
	hostname            string
	hostnameSyncPending bool
	p2p                 bool
	customDevice        bool
	checkingCard        atomic.Bool
	cardFailed          atomic.Bool
}

type Manager struct {
	mu                  sync.Mutex
	statePath           string
	dialer              net.Dialer
	packetDeviceFactory func() (client.PacketDevice, error)
	session             *meshSession
	lastError           error
}

func NewManager(statePath string, dialer net.Dialer) *Manager {
	return &Manager{statePath: statePath, dialer: dialer}
}

func (m *Manager) SetDialer(dialer net.Dialer) {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.dialer = dialer
}

func (m *Manager) SetPacketDeviceFactory(factory func() (client.PacketDevice, error)) {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.packetDeviceFactory = factory
}

func (m *Manager) Status() Status {
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.statusLocked()
}

func (m *Manager) ActiveServerURL() string {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.session == nil {
		return ""
	}
	return m.session.node.Status().ServerURL
}

func (m *Manager) statusLocked() Status {
	switch {
	case m.session != nil:
		node := m.session.node.Status()
		status := Status{Status: "reconnecting", Mode: "standalone", InterfaceName: node.TUNName}
		if m.session.p2p {
			status.P2P = publicP2PStatus(node.Decentralized)
			status.P2PSaved = true
			status.AwaitingAuthorization = status.P2P != nil && status.P2P.PendingApproval
		}
		if node.NetworkError != "" || m.session.cardFailed.Load() {
			status.Status = "error"
			status.Error = "AckTier could not configure the mesh interface or routes"
		} else if node.NetworkAuthorized && !status.AwaitingAuthorization && m.session.cardReady() {
			status.Status = "running"
			status.IPv4, status.IPv6 = node.IPv4, node.IPv6
		}
		return status
	case errors.Is(m.lastError, ErrAwaitingAuthorization):
		return Status{Status: "stopped", AwaitingAuthorization: true}
	case m.lastError != nil:
		return Status{Status: "error", Error: m.lastError.Error()}
	default:
		return Status{Status: "stopped"}
	}
}

func (s *meshSession) cardReady() bool {
	return !s.checkingCard.Load() && !s.cardFailed.Load()
}

func (m *Manager) Start(ctx context.Context, cfg Config) (Status, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.session != nil {
		if cfg.P2P != nil || m.session.p2p {
			return m.statusLocked(), ErrP2PConflict
		}
		return m.statusLocked(), nil
	}
	statePath := m.statePath
	if cfg.P2P != nil {
		statePath = cfg.P2P.StatePath
	}
	session, err := launchSession(ctx, cfg, statePath, m.dialer, m.packetDeviceFactory)
	if err != nil {
		m.recordErrorLocked(err)
		return m.statusLocked(), err
	}
	m.session = session
	m.lastError = nil
	logging.Info("core.acktier", "AckTier started on its dedicated interface")
	return m.statusLocked(), nil
}

// The service holds its AckTier lock until the admin operation finishes.
func (m *Manager) P2PAdmin() (*client.Node, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.session != nil && m.session.p2p {
		status := m.session.node.DecentralizedStatus()
		if status.Enabled && status.IsAdmin {
			return m.session.node, nil
		}
	}
	return nil, ErrP2PAdmin
}

func (m *Manager) P2PPolicy() (*P2PPolicySnapshot, error) {
	node, err := m.P2PAdmin()
	if err != nil {
		return nil, err
	}
	snap, err := node.DecentralizedPolicy()
	if err != nil {
		return nil, err
	}
	return &P2PPolicySnapshot{
		NetworkID:   snap.NetworkID,
		Version:     snap.Version,
		VersionText: strconv.FormatUint(snap.Version, 10),
		ExpiresAt:   snap.ExpiresAt,
		Policy:      snap.Policy,
	}, nil
}

func (m *Manager) PublishP2PPolicy(rawPolicy []byte, expectedNetworkID string, expectedVersion uint64) (*P2PStatus, error) {
	node, err := m.P2PAdmin()
	if err != nil {
		return nil, err
	}
	st, err := node.PublishDecentralizedPolicy(rawPolicy, expectedNetworkID, expectedVersion)
	if err != nil {
		return nil, err
	}
	return publicP2PStatus(&st), nil
}

func (m *Manager) Stop() error {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.lastError = nil
	if m.session == nil {
		return nil
	}
	session := m.session
	m.session = nil
	if err := session.close(); err != nil {
		m.recordErrorLocked(err)
		return err
	}
	logging.Info("core.acktier", "AckTier stopped and released its dedicated interface")
	return nil
}

func (m *Manager) recordErrorLocked(err error) {
	m.lastError = err
	if errors.Is(err, ErrAwaitingAuthorization) {
		logging.Info("core.acktier", "%s", err)
		return
	}
	logging.Error("core.acktier", "%s", err)
}
