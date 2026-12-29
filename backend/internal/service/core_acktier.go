package service

import (
	"context"
	"errors"
	"fmt"
	"net/netip"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"time"

	"github.com/ackwrap/acktier/pkg/trustednode"
	"github.com/ackwrap/acktier/pkg/types"
	"github.com/sagernet/sing-box/option"

	"github.com/ackwrap/ackrun/internal/acktier"
	"github.com/ackwrap/ackrun/internal/logging"
)

var ErrAckTierShuttingDown = errors.New("Ackwrap is exiting, please restart before starting AckTier")
var ErrAckTierServerRequired = errors.New("Configure an AckTier control service URL before restarting")
var ErrInvalidAckTierConfig = errors.New("Invalid AckTier configuration")

var errAckTierExit = errors.New("AckTier is managing the system exit. Release its system exit before starting Ackwrap TUN")

func (svc *SingboxService) checkDeferredExit() error {
	err := checkAckTierExit()
	if !errors.Is(err, errAckTierExit) || svc.exitGuard == nil {
		return err
	}
	// The route may have arrived after the guard rules. Reacquire both
	// locks before finishing a handover interrupted at that point.
	if err := svc.withNetworkLifecycleLock(func() error {
		release, err := tryLockEmbeddedCore(svc.paths.EmbeddedCoreLockPath())
		if err != nil {
			return err
		}
		defer release()
		return svc.releaseExitGuard()
	}); err != nil {
		return err
	}
	return errAckTierExit
}

// Only a daemon start can be deferred. Never hold the lifecycle lock while
// waiting, and never reuse a launch plan after a stop or a settings change.
func (svc *SingboxService) waitForAckTierExit(autoStart bool) {
	if svc.exitRetry != nil || svc.closing.Load() {
		return
	}
	logging.Info("core.auto_start", "AckTier owns the system exit; waiting to start Ackwrap TUN")
	const interval = 2 * time.Second
	var timer *time.Timer
	var warned bool
	timer = time.AfterFunc(interval, func() {
		svc.lifecycleMu.Lock()
		defer svc.lifecycleMu.Unlock()
		if svc.exitRetry != timer {
			return
		}
		if svc.closing.Load() || svc.IsRunning() {
			svc.cancelExitRetry()
			return
		}
		if err := svc.checkDeferredExit(); err != nil {
			failed := !errors.Is(err, errAckTierExit)
			if failed && !warned {
				logging.Error("core.auto_start", "Cannot verify system exit handover: %v", err)
			}
			warned = failed
			timer.Reset(interval)
			return
		}
		svc.cancelExitRetry()
		if svc.store != nil {
			settings, err := svc.store.GetGeneralSettings()
			if err != nil {
				svc.reportEmbeddedFailure(err)
				return
			}
			autoStart = settings.AutoStartCore
		}
		logging.Info("core.auto_start", "AckTier released the system exit; rechecking core startup")
		if err := svc.startIfConfiguredLocked(autoStart); err != nil {
			logging.Error("core.auto_start", "Deferred core startup failed: %v", err)
		}
	})
	svc.exitRetry = timer
}

func (svc *SingboxService) cancelExitRetry() {
	svc.exitGuard = nil
	if svc.exitRetry != nil {
		svc.exitRetry.Stop()
		svc.exitRetry = nil
	}
}

func (svc *SingboxService) AckTierStatus() acktier.Status {
	if svc.ackTier == nil {
		return acktier.Status{Status: "unsupported"}
	}
	status := svc.ackTier.Status()
	if status.Status == "stopped" || status.Status == "error" && status.Mode == "" {
		status.P2PSaved, _, _ = svc.savedAckTierP2P()
	}
	return status
}

func (svc *SingboxService) StartAckTier(ctx context.Context, cfg acktier.Config) (acktier.Status, error) {
	svc.ackTierMu.Lock()
	defer svc.ackTierMu.Unlock()
	if svc.AckTierStatus().Status == "unsupported" {
		return svc.AckTierStatus(), acktier.ErrUnsupported
	}
	if svc.closing.Load() {
		return svc.AckTierStatus(), ErrAckTierShuttingDown
	}
	if svc.ackTier.Status().P2P != nil {
		return svc.AckTierStatus(), acktier.ErrP2PConflict
	}
	preferences, err := svc.readStoredAckTierPreferences()
	if err != nil {
		return svc.AckTierStatus(), errors.New("Could not read AckTier preferences")
	}
	if strings.TrimSpace(cfg.ServerURL) == "" {
		cfg.ServerURL = svc.ackTierDefaultServerURL(preferences.ServerURL)
	}
	enrollLocal, err := svc.prepareAckTierConfig(&cfg, preferences)
	if err != nil {
		return svc.AckTierStatus(), err
	}
	status, err := svc.startAckTierSession(ctx, cfg, enrollLocal)
	if err == nil {
		if saveErr := svc.saveAckTierResume(); saveErr != nil {
			return status, saveErr
		}
	}
	if preferences.ServerURL == "" {
		switch {
		case err == nil:
			preferences.ServerURL = svc.ackTier.ActiveServerURL()
		case errors.Is(err, acktier.ErrAwaitingAuthorization):
			preferences.ServerURL = cfg.ServerURL
		}
		if preferences.ServerURL != "" {
			_ = svc.writeAckTierPreferences(preferences)
		}
	}
	return status, err
}

func (svc *SingboxService) RestartAckTier(ctx context.Context) (acktier.Status, error) {
	svc.ackTierMu.Lock()
	defer svc.ackTierMu.Unlock()
	if svc.AckTierStatus().Status == "unsupported" {
		return svc.AckTierStatus(), acktier.ErrUnsupported
	}
	if svc.closing.Load() {
		return svc.AckTierStatus(), ErrAckTierShuttingDown
	}
	if svc.ackTier.Status().P2P != nil {
		return svc.startAckTierP2PLocked(ctx, acktier.P2PStart{}, "", false, true)
	}
	preferences, err := svc.AckTierPreferences()
	if err != nil {
		return svc.AckTierStatus(), errors.New("Could not read AckTier preferences")
	}
	serverURL := svc.ackTier.ActiveServerURL()
	if serverURL == "" {
		serverURL = preferences.ServerURL
	}
	if serverURL == "" {
		return svc.AckTierStatus(), ErrAckTierServerRequired
	}
	cfg := acktier.Config{ServerURL: serverURL}
	enrollLocal, err := svc.prepareAckTierConfig(&cfg, preferences)
	if err != nil {
		return svc.AckTierStatus(), err
	}
	if err := ctx.Err(); err != nil {
		return svc.AckTierStatus(), err
	}
	if err := svc.stopAckTier(); err != nil {
		return svc.AckTierStatus(), err
	}
	status, err := svc.startAckTierSession(ctx, cfg, enrollLocal)
	if err == nil {
		err = svc.saveAckTierResume()
	}
	return status, err
}

func (svc *SingboxService) startAckTierSession(ctx context.Context, cfg acktier.Config, enrollLocal bool) (acktier.Status, error) {
	if enrollLocal && svc.ackTier.ActiveServerURL() == "" {
		if err := svc.enrollLocalTrustedAckTier(ctx, cfg); err != nil {
			return svc.AckTierStatus(), err
		}
	}
	return svc.ackTier.Start(ctx, cfg)
}

func (svc *SingboxService) prepareAckTierConfig(cfg *acktier.Config, preferences acktier.Preferences) (enrollLocal bool, err error) {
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
	if err := cfg.Validate(); err != nil {
		return false, fmt.Errorf("%w: %w", ErrInvalidAckTierConfig, err)
	}
	if cfg.OwnerTrustFile == "" && cfg.EnrollmentTrust == "" {
		if cfg.ServerURL == pairedAckTierCenter(svc.paths) {
			cfg.OwnerTrustFile = filepath.Join(svc.paths.AckTierTrustedNodeDir(), trustednode.TrustFile)
			enrollLocal = cfg.AuthKey == ""
		} else if _, err := os.Stat(svc.paths.AckTierOwnerTrustPath()); err == nil {
			cfg.OwnerTrustFile = svc.paths.AckTierOwnerTrustPath()
		}
	}
	if preferences.TransportListeners == nil && cfg.UDPListen != "" {
		preferences.UDPListen = cfg.UDPListen
	}
	listeners := preferences.Listeners()
	if err := listeners.Validate(); err != nil {
		return false, fmt.Errorf("%w: %w", ErrInvalidAckTierConfig, err)
	}
	cfg.TransportListeners = &listeners
	return enrollLocal, nil
}

func (svc *SingboxService) StopAckTier() error {
	svc.ackTierMu.Lock()
	defer svc.ackTierMu.Unlock()
	if err := svc.clearAckTierResume(); err != nil {
		return err
	}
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
