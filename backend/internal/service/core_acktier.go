package service

import (
	"context"
	"errors"
	"fmt"
	"net/netip"
	"slices"

	"github.com/ackwrap/acktier/pkg/types"
	"github.com/sagernet/sing-box/option"

	"github.com/ackwrap/ackrun/internal/acktier"
)

var ErrAckTierShuttingDown = errors.New("Ackwrap is exiting, please restart before starting AckTier")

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
		return svc.AckTierStatus(), ErrAckTierShuttingDown
	}
	if status := svc.ackTier.Status(); status.InterfaceName != "" || status.Status == "unsupported" {
		return svc.ackTier.Start(ctx, cfg)
	}
	preferences, err := svc.AckTierPreferences()
	if err != nil {
		return svc.AckTierStatus(), errors.New("Could not read AckTier preferences")
	}
	listeners := preferences.Listeners()
	if err := listeners.Validate(); err != nil {
		return svc.AckTierStatus(), err
	}
	cfg.TransportListeners = &listeners
	return svc.ackTier.Start(ctx, cfg)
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

// Keep the exclusions in effect even if AckTier is started after the core.
func configureAckTierTUNOptions(platform string, inbounds []option.Inbound) error {
	if platform != "linux" && platform != "windows" && platform != "darwin" {
		return nil
	}
	for i, item := range inbounds {
		inbound, ok := item.Options.(*option.TunInboundOptions)
		if !ok {
			continue
		}
		if platform != "darwin" && inbound.InterfaceName == acktier.InterfaceName {
			return fmt.Errorf("inbounds[%d...interface_name has been retained by AckTier", i)
		}
		if !inbound.AutoRoute {
			continue
		}
		for _, prefix := range []netip.Prefix{types.OverlayIPv4Prefix, types.OverlayIPv6Prefix} {
			if !slices.Contains(inbound.RouteExcludeAddress, prefix) {
				inbound.RouteExcludeAddress = append(inbound.RouteExcludeAddress, prefix)
			}
		}
		if platform == "linux" && !slices.Contains(inbound.ExcludeInterface, acktier.InterfaceName) {
			inbound.ExcludeInterface = append(inbound.ExcludeInterface, acktier.InterfaceName)
		}
	}
	return nil
}
