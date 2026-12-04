package service

import (
	"context"
	"errors"
	"fmt"
	"net/netip"
	"os"
	"slices"

	"github.com/ackwrap/acktier/pkg/types"
	"github.com/sagernet/sing-box/option"

	"github.com/ackwrap/ackrun/internal/acktier"
)

var ErrAckTierShuttingDown = errors.New("Ackwrap is exiting, please restart before starting AckTier")
var ErrAckTierServerRequired = errors.New("Configure an AckTier control service URL before restarting")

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
	svc.applyAckTierPreferences(&cfg, preferences)
	listeners := preferences.Listeners()
	if err := listeners.Validate(); err != nil {
		return svc.AckTierStatus(), err
	}
	cfg.TransportListeners = &listeners
	return svc.ackTier.Start(ctx, cfg)
}

func (svc *SingboxService) RestartAckTier(ctx context.Context) (acktier.Status, error) {
	svc.lifecycleMu.Lock()
	defer svc.lifecycleMu.Unlock()
	if svc.ackTier == nil {
		return svc.AckTierStatus(), acktier.ErrUnsupported
	}
	if svc.closing.Load() {
		return svc.AckTierStatus(), ErrAckTierShuttingDown
	}
	preferences, err := svc.AckTierPreferences()
	if err != nil {
		return svc.AckTierStatus(), errors.New("Could not read AckTier preferences")
	}
	if preferences.ServerURL == "" {
		return svc.AckTierStatus(), ErrAckTierServerRequired
	}
	listeners := preferences.Listeners()
	if err := listeners.Validate(); err != nil {
		return svc.AckTierStatus(), err
	}
	if err := svc.stopAckTier(); err != nil {
		return svc.AckTierStatus(), err
	}
	cfg := acktier.Config{
		ServerURL:          preferences.ServerURL,
		UDPListen:          preferences.UDPListen,
		TransportListeners: &listeners,
	}
	svc.applyAckTierPreferences(&cfg, preferences)
	return svc.ackTier.Start(ctx, cfg)
}

func (svc *SingboxService) applyAckTierPreferences(cfg *acktier.Config, preferences acktier.Preferences) {
	if cfg.Hostname == "" {
		cfg.Hostname = preferences.Hostname
	}
	if cfg.TLSCAFile == "" {
		cfg.TLSCAFile = preferences.TLSCAFile
	}
	if !cfg.AllowInsecureHTTP {
		cfg.AllowInsecureHTTP = preferences.AllowInsecureHTTP
	}
	if cfg.EnableUPnP == nil {
		upnp := preferences.UPnPEnabled()
		cfg.EnableUPnP = &upnp
	}
	if cfg.EnableLANDiscovery == nil {
		lan := preferences.LANDiscoveryEnabled()
		cfg.EnableLANDiscovery = &lan
	}
	if cfg.RelayMode == "" {
		cfg.RelayMode = preferences.EffectiveRelayMode()
	}
	if cfg.RelayMaxMbps == 0 {
		cfg.RelayMaxMbps = preferences.RelayMaxMbps
	}
	if cfg.OwnerTrustFile == "" && cfg.EnrollmentTrust == "" {
		if _, err := os.Stat(svc.paths.AckTierOwnerTrustPath()); err == nil {
			cfg.OwnerTrustFile = svc.paths.AckTierOwnerTrustPath()
		}
	}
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
