//go:build !linux && !windows && !darwin

package acktier

import (
	"context"
	"net"
)

type Manager struct{}

func NewManager(string, net.Dialer) *Manager { return &Manager{} }

func (*Manager) Status() Status { return Status{Status: "unsupported"} }

func (m *Manager) Start(context.Context, Config) (Status, error) {
	return m.Status(), ErrUnsupported
}

func (*Manager) Stop() error { return nil }
