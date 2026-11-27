//go:build linux || windows || darwin

package acktier

import (
	"context"
	"net"
	"sync"

	"github.com/ackwrap/ackrun/internal/logging"
)

type meshSession struct {
	name  string
	close func() error
}

type Manager struct {
	mu        sync.Mutex
	statePath string
	dialer    net.Dialer
	session   *meshSession
	lastError string
}

func NewManager(statePath string, dialer net.Dialer) *Manager {
	return &Manager{statePath: statePath, dialer: dialer}
}

func (m *Manager) Status() Status {
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.statusLocked()
}

func (m *Manager) statusLocked() Status {
	switch {
	case m.session != nil:
		return Status{Status: "running", Mode: "standalone", InterfaceName: m.session.name}
	case m.lastError != "":
		return Status{Status: "error", Error: m.lastError}
	default:
		return Status{Status: "stopped"}
	}
}

func (m *Manager) Start(ctx context.Context, cfg Config) (Status, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.session != nil {
		return m.statusLocked(), nil
	}
	session, err := launchSession(ctx, cfg, m.statePath, m.dialer)
	if err != nil {
		m.recordErrorLocked(err)
		return m.statusLocked(), err
	}
	m.session = session
	m.lastError = ""
	logging.Info("core.acktier", "AckTier has been activated. Independent card. %s", session.name)
	return m.statusLocked(), nil
}

func (m *Manager) Stop() error {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.lastError = ""
	if m.session == nil {
		return nil
	}
	session := m.session
	m.session = nil
	if err := session.close(); err != nil {
		m.recordErrorLocked(err)
		return err
	}
	logging.Info("core.acktier", "AckTier has stopped. Independent card. %s", session.name)
	return nil
}

func (m *Manager) recordErrorLocked(err error) {
	m.lastError = err.Error()
	logging.Error("core.acktier", "%s", m.lastError)
}
