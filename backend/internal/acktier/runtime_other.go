//go:build !windows && !darwin

package acktier

import (
	"context"

	tun "github.com/sagernet/sing-tun"
)

type Manager struct{}

func NewManager(string) *Manager { return &Manager{} }

func (*Manager) Status() Status { return Status{Status: "unsupported"} }

func (m *Manager) Start(context.Context, Config, bool) (Status, error) {
	return m.Status(), ErrUnsupported
}

func (*Manager) Stop() error                     { return nil }
func (*Manager) Reconcile(context.Context, bool) {}

func (*Manager) OpenCoreTUN(o tun.Options, _ bool) (tun.Tun, error) {
	return tun.New(o)
}
