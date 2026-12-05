package service

import (
	"errors"
	"fmt"

	"github.com/ackwrap/ackrun/internal/logging"
)

var errTransitionProtectionUnsupported = errors.New("The current environment does not support automatic re-launching of leak protection")

// The independent firewall table must outlive sing-box's own route/fw4 cleanup.
// Callers hold lifecycleMu. Without a ready recovered core, it remains in place.
type coreTransitionGuard interface {
	Enable([]string, []string, ...string) error
	Disable() error
}

// Check/install protection before launching the detached OpenWrt installer,
// rather than discovering an unsupported firewall during service shutdown.
func (svc *SingboxService) ProtectForAppUpdate() error {
	svc.lifecycleMu.Lock()
	defer svc.lifecycleMu.Unlock()
	if !svc.IsRunning() {
		return nil
	}
	return svc.protectCoreTransition(activeTUNState{})
}

func (svc *SingboxService) protectCoreTransition(candidate activeTUNState) error {
	if svc.transitionGuard == nil {
		return nil
	}
	if !svc.runningTUN && !candidate.ManagesRoutes {
		return nil
	}
	sources := appendUniqueStrings(append([]string(nil), svc.runningDeviceIPs...), candidate.DeviceDNSCIDRs...)
	sources = appendUniqueStrings(sources, candidate.DeviceSources...)
	sources, err := svc.transitionDeviceSources(sources)
	if err != nil {
		return err
	}
	// Use loaded and preflighted ranges, not the active file which could have
	// changed since preflight (or become invalid before daemon shutdown).
	fakeIPs, err := svc.deviceFakeIPCIDRsFrom(nil, candidate.FakeIPCIDRs)
	if err != nil {
		return err
	}
	excluded, err := deviceExcludedInterfaces(svc.store)
	if err != nil {
		return err
	}
	if err := svc.transitionGuard.Enable(sources, excluded, fakeIPs...); err != nil {
		if errors.Is(err, errTransitionProtectionUnsupported) {
			required, checkErr := svc.requiresDeviceProtection()
			if checkErr != nil {
				return checkErr
			}
			if !required {
				logging.Info("core.network_guard.skip", "Skip interim leak protection not supported by the current environment and continue core operations (no guaranteed cut-off during switching): %v", err)
				return nil
			}
		}
		logging.Error("core.network_guard", "Unable to activate leak protection and cancel core: %v", err)
		return fmt.Errorf("Enabled to restart leak protection failed, core not stopped: %w", err)
	}
	return nil
}

func (svc *SingboxService) requiresDeviceProtection() (bool, error) {
	if svc.store != nil {
		settings, err := svc.store.GetGeneralSettings()
		if err != nil {
			return false, err
		}
		if settings.DeviceProtectionEnabled {
			return true, nil
		}
	}
	if svc.deviceProtection != nil {
		sources, err := svc.deviceProtection.Sources()
		return len(sources) > 0, err
	}
	return false, nil
}

func (svc *SingboxService) transitionDeviceSources(sources []string) ([]string, error) {
	if svc.deviceProtection != nil {
		previous, err := svc.deviceProtection.Sources()
		if err != nil {
			return nil, err
		}
		sources = appendUniqueStrings(sources, previous...)
	}
	if len(sources) == 0 {
		return nil, nil
	}
	return normalizeDeviceSources(sources)
}

func (svc *SingboxService) releaseCoreTransition() error {
	if svc.transitionGuard == nil {
		return nil
	}
	if err := svc.transitionGuard.Disable(); err != nil {
		logging.Error("core.network_guard", "The core is ready, but the leak protection has failed: %v", err)
		return fmt.Errorf("Unable to restart leak protection: %w", err)
	}
	return nil
}
