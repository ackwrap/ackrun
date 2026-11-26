//go:build windows || darwin

package acktier

import (
	"context"
	"errors"
	"sync"

	tun "github.com/sagernet/sing-tun"

	"github.com/ackwrap/ackrun/internal/logging"
)

type meshSession struct {
	mode  string
	name  string
	close func() error
}

type Manager struct {
	mu           sync.Mutex
	statePath    string
	shared       *sharedTUN
	desired      *Config
	session      *meshSession
	lastError    string
	openCore     func(tun.Options) (*sharedTUN, error)
	startSession func(context.Context, Config, string, *sharedTUN) (*meshSession, error)
}

func NewManager(statePath string) *Manager {
	return &Manager{statePath: statePath, openCore: openPlatformTUN, startSession: launchSession}
}

func (m *Manager) Status() Status {
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.statusLocked()
}

func (m *Manager) statusLocked() Status {
	switch {
	case m.session != nil:
		return Status{Status: "running", Mode: m.session.mode, InterfaceName: m.session.name}
	case m.lastError != "":
		return Status{Status: "error", Error: m.lastError}
	case m.desired != nil:
		return Status{Status: "reconnecting"}
	default:
		return Status{Status: "stopped"}
	}
}

func (m *Manager) Start(ctx context.Context, cfg Config, coreHasTUN bool) (Status, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.session != nil {
		return m.statusLocked(), nil
	}
	if err := m.joinLocked(ctx, cfg, coreHasTUN); err != nil {
		return m.statusLocked(), err
	}
	m.desired = &cfg
	return m.statusLocked(), nil
}

func (m *Manager) Stop() error {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.desired = nil
	m.lastError = ""
	return m.stopLocked()
}

// Reconcile restores a requested mesh session after the core has finished
// starting or confirmed its TUN is closed.
func (m *Manager) Reconcile(ctx context.Context, coreHasTUN bool) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.desired != nil && m.session == nil {
		_ = m.joinLocked(ctx, *m.desired, coreHasTUN)
	}
}

func (m *Manager) joinLocked(ctx context.Context, cfg Config, coreHasTUN bool) error {
	if coreHasTUN && m.shared == nil {
		return m.recordErrorLocked(ErrShareTUN)
	}
	session, err := m.startSession(ctx, cfg, m.statePath, m.shared)
	if err != nil {
		return m.recordErrorLocked(err)
	}
	m.session = session
	m.lastError = ""
	logging.Info("core.acktier", "AckTier 已启动，模式 %s，网卡 %s", session.mode, session.name)
	return nil
}

func (m *Manager) stopLocked() error {
	if m.session == nil {
		return nil
	}
	session := m.session
	m.session = nil
	if err := session.close(); err != nil {
		return m.recordErrorLocked(err)
	}
	logging.Info("core.acktier", "AckTier 已停止，模式 %s", session.mode)
	return nil
}

func (m *Manager) recordErrorLocked(err error) error {
	m.lastError = err.Error()
	logging.Error("core.acktier", "%s", m.lastError)
	return err
}

func (m *Manager) OpenCoreTUN(options tun.Options, canShare bool) (tun.Tun, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if !canShare {
		if m.desired != nil {
			return nil, errors.Join(ErrBeforeDevice, ErrShareTUN)
		}
		return tun.New(options)
	}
	// Close the SDK's standalone adapter before opening the shared adapter.
	if err := m.stopLocked(); err != nil {
		return nil, errors.Join(ErrBeforeDevice, err)
	}
	device, err := m.openCore(options)
	if err != nil {
		return nil, err
	}
	device.manager = m
	return device, nil
}

func (m *Manager) sharedStarted(device *sharedTUN) {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.shared = device
}

func (m *Manager) closeShared(device *sharedTUN) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	var err error
	if m.shared == device {
		err = m.stopLocked()
		m.shared = nil
	}
	return errors.Join(err, device.Tun.Close())
}
