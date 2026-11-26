package service

import (
	"context"
	"errors"
	"net/netip"
	"runtime"

	"github.com/ackwrap/acktier/pkg/types"
	"github.com/sagernet/sing-box/option"
	tuninbound "github.com/sagernet/sing-box/protocol/tun"
	tun "github.com/sagernet/sing-tun"
	singservice "github.com/sagernet/sing/service"

	"github.com/ackwrap/ackrun/internal/acktier"
)

var ErrAckTierCoreBusy = errors.New("内嵌核心仍在启动或清理，请稍后启动 AckTier")

func (svc *SingboxService) AckTierStatus() acktier.Status {
	if svc.ackTier == nil {
		return acktier.Status{Status: "unsupported"}
	}
	return svc.ackTier.Status()
}

func (svc *SingboxService) StartAckTier(ctx context.Context, cfg acktier.Config) (acktier.Status, error) {
	svc.lifecycleMu.Lock()
	defer svc.lifecycleMu.Unlock()
	if svc.ackTier == nil {
		return svc.AckTierStatus(), acktier.ErrUnsupported
	}
	if svc.closing.Load() {
		return svc.AckTierStatus(), ErrAckTierCoreBusy
	}
	svc.mu.Lock()
	run := svc.readyEmbeddedRunLocked()
	busy := run == nil && svc.isRunning()
	coreHasTUN := run != nil && run.tun
	svc.mu.Unlock()
	if busy {
		return svc.AckTierStatus(), ErrAckTierCoreBusy
	}
	return svc.ackTier.Start(ctx, cfg, coreHasTUN)
}

func (svc *SingboxService) StopAckTier() error {
	svc.lifecycleMu.Lock()
	defer svc.lifecycleMu.Unlock()
	return svc.stopAckTier()
}

func (svc *SingboxService) stopAckTier() error {
	if svc.ackTier != nil {
		return svc.ackTier.Stop()
	}
	return nil
}

func (svc *SingboxService) reconcileAckTier(coreHasTUN bool) {
	if svc.ackTier != nil && !svc.closing.Load() {
		svc.ackTier.Reconcile(context.Background(), coreHasTUN)
	}
}

func withAckTierTUNFactory(ctx context.Context, m *acktier.Manager, inbounds []option.Inbound) context.Context {
	if m == nil || runtime.GOOS != "windows" && runtime.GOOS != "darwin" {
		return ctx
	}
	canShare := canShareAckTierTUN(inbounds)
	return singservice.ContextWith[tuninbound.DeviceFactory](ctx, func(options tun.Options) (tun.Tun, error) {
		return m.OpenCoreTUN(options, canShare)
	})
}

func canShareAckTierTUN(inbounds []option.Inbound) bool {
	var target *option.TunInboundOptions
	for _, inbound := range inbounds {
		if options, ok := inbound.Options.(*option.TunInboundOptions); ok {
			if target != nil {
				return false
			}
			target = options
		}
	}
	if target == nil || target.Stack != "system" {
		return false
	}
	for _, addresses := range [][]netip.Prefix{target.Address, target.Inet4Address, target.Inet6Address} {
		for _, addr := range addresses {
			if addr.Overlaps(types.OverlayIPv4Prefix) || addr.Overlaps(types.OverlayIPv6Prefix) {
				return false
			}
		}
	}
	return true
}
