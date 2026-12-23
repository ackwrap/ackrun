package service

import (
	"errors"
	"fmt"
	"net/netip"
	"os"
	"slices"

	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/model"
)

type deviceProtectionFirewall interface {
	Supported() bool
	Sources() ([]string, error)
	FakeIPCIDRs() ([]string, error)
	Apply([]string, []string, ...string) error
	Narrow([]string, []string, ...string) error
	Verify([]string, []string, ...string) error
	VerifyDisabled() error
	Disable() error
	ForceDisable() error
}

func (svc *SettingsService) checkDeviceProtectionMode(compatible bool) error {
	settings, err := svc.store.GetGeneralSettings()
	if err != nil {
		return err
	}
	if settings.DeviceProtectionEnabled && !compatible {
		return errors.New("Flow protection is open. Please turn off protection before switching to this mode.")
	}
	return nil
}

func (svc *SingboxService) desiredProtectedSources() ([]string, error) {
	if svc.store == nil {
		return nil, errors.New("Storage for device protection settings is unavailable")
	}
	if svc.store.GetProxyMode() != "rule" || svc.store.GetInboundMode() == "mixed" {
		return nil, errors.New("Device protection requires Rule mode and TUN takeover. Disable protection before switching modes")
	}
	rules, err := enabledDeviceRules(svc.store)
	if err != nil {
		return nil, err
	}
	return protectedDeviceSources(rules)
}

func protectedDeviceSources(rules []model.RouteRule) ([]string, error) {
	cidrs := deviceRuleCIDRs(rules)
	if len(cidrs) == 0 {
		return nil, errors.New("Please configure and activate at least one stationary node rule")
	}
	if len(cidrs) > 128 {
		return nil, errors.New("Maximum 128 address range supported by equipment protection from leakage")
	}
	slices.Sort(cidrs)
	return cidrs, nil
}

// Caller holds networkLifecycleMu, as do settings, startup and exit cleanup.
func (svc *SingboxService) restoreDeviceProtection(extraFakeIPs ...string) error {
	if svc.deviceProtection == nil {
		if svc.store != nil {
			settings, err := svc.store.GetGeneralSettings()
			if err != nil {
				return err
			}
			if settings.DeviceProtectionEnabled {
				return errors.New("The current platform cannot perform leak protection of open equipment")
			}
		}
		return nil
	}
	persisted, err := svc.deviceProtection.Sources()
	if err != nil {
		return err
	}
	var enabled bool
	if svc.store != nil {
		settings, err := svc.store.GetGeneralSettings()
		if err != nil {
			return err
		}
		enabled = settings.DeviceProtectionEnabled
	}
	if !enabled && len(persisted) == 0 {
		return nil
	}
	if enabled && len(persisted) == 0 {
		return errors.New("Permanent leak protection is open, but there is a lack of installed protection; please check the firewall first and re-enact the protection")
	}
	excluded, err := deviceExcludedInterfaces(svc.store)
	if err != nil {
		return err
	}
	fakeIPs, err := svc.deviceFakeIPCIDRsFrom(nil, extraFakeIPs)
	if err != nil {
		return err
	}
	if err := svc.deviceProtection.Verify(persisted, excluded, fakeIPs...); err == nil {
		return nil
	}
	if err := svc.deviceProtection.Apply(persisted, excluded, fakeIPs...); err != nil {
		return err
	}
	logging.Info("device_protection.restore", "Restored %d  Permanent leak protection within a single address range", len(persisted))
	return nil
}

func (svc *SettingsService) deviceProtectionStatus(settings *model.GeneralSettings) {
	settings.DeviceProtectionScope = nil
	settings.DeviceProtectionStatus = "disabled"
	if svc.singbox == nil || svc.singbox.deviceProtection == nil {
		if settings.DeviceProtectionEnabled {
			settings.DeviceProtectionStatus, settings.DeviceProtectionError = "error", "The current platform does not support leak protection of open equipment"
		}
		return
	}
	core := svc.singbox
	core.networkLifecycleMu.Lock()
	defer core.networkLifecycleMu.Unlock()
	guard := core.deviceProtection
	settings.DeviceProtectionSupported = guard.Supported()
	sources, err := guard.Sources()
	settings.DeviceProtectionCount = len(sources)
	if !settings.DeviceProtectionEnabled && err == nil && len(sources) == 0 {
		err = guard.VerifyDisabled()
		if err == nil {
			return
		}
	}
	if err == nil && !settings.DeviceProtectionEnabled {
		err = errors.New("A traffic protection operation is pending. Retry enabling protection or explicitly disable it")
	}
	if err == nil {
		var fakeIPs, excluded []string
		fakeIPs, err = guard.FakeIPCIDRs()
		if err == nil {
			excluded, err = deviceExcludedInterfaces(core.store)
			if err == nil {
				err = guard.Verify(sources, excluded, fakeIPs...)
			}
		}
	}
	if err != nil {
		settings.DeviceProtectionStatus, settings.DeviceProtectionError = "error", err.Error()
	} else {
		// Describe verified firewall sources, never unapplied rule drafts.
		cidrs, macs := splitDeviceSources(sources)
		scope := &model.DeviceProtectionScope{MAC: len(macs)}
		for _, cidr := range cidrs {
			prefix, err := netip.ParsePrefix(cidr)
			if err == nil && prefix.Addr().Is4() {
				scope.IPv4++
			} else if err == nil && prefix.Addr().Is6() {
				scope.IPv6++
			}
		}
		settings.DeviceProtectionScope = scope
		settings.DeviceProtectionStatus = "blocked"
		if status, _, _ := core.embeddedRuntimeStatus(); status == model.RuntimeRunning {
			if _, err := os.Stat(core.paths.CoreTransitionGuardPath()); os.IsNotExist(err) {
				settings.DeviceProtectionStatus = "protected"
			}
		}
	}
}

// Called under SettingsService's network lock. The switch is a separate
// transaction so rollback of an unrelated Geo/DNS setting cannot remove a guard.
func (svc *SettingsService) setDeviceProtection(enabled bool, previous *model.GeneralSettings) (resultErr error) {
	defer func() {
		if resultErr != nil {
			logging.Error("device_protection.update", "Upgrading equipment leakproof failure, target state: %t: %v", enabled, resultErr)
		}
	}()
	core := svc.singbox
	if core == nil || core.deviceProtection == nil {
		return errors.New("The current platform does not support equipment leakproofing")
	}
	if core.IsRunning() {
		return errors.New("Please stop the core and switch the flow to protect the leak.")
	}
	release, err := acquireNetworkLifecycleFileLock(core.paths.NetworkLifecycleLockPath())
	if err != nil {
		return err
	}
	defer release()
	next := *previous
	next.DeviceProtectionEnabled = enabled
	if enabled {
		if svc.store.GetProxyMode() != "rule" || svc.store.GetInboundMode() == "mixed" {
			return errors.New("Equipment leak prevention requires a rule model and TUN take over")
		}
		sources, err := core.deviceProtection.Sources()
		if err != nil {
			return err
		}
		applied, err := readAppliedCoreConfig(core.paths)
		if err != nil {
			return err
		}
		if applied != nil && applied.Manifest != nil {
			sources = appendUniqueStrings(sources, applied.Manifest.Sources...)
		}
		if len(sources) == 0 {
			// The initial opt-in is itself an explicit request to install
			// protection before the first device config can be started.
			g := NewConfigGeneratorService(svc.store, core.paths, core)
			if err := g.validateDevicePolicies(); err != nil {
				return err
			}
			sources, err = core.desiredProtectedSources()
			if err != nil {
				return err
			}
		}
		excluded, err := deviceExcludedInterfaces(core.store)
		if err != nil {
			return err
		}
		var appliedPools []string
		if applied != nil {
			appliedPools, err = configDeviceFakeIPCIDRs(applied.Data)
			if err != nil {
				return err
			}
		}
		fakeIPs, err := core.deviceFakeIPCIDRsFrom(nil, appliedPools)
		if err != nil {
			return err
		}
		if err := core.deviceProtection.Apply(sources, excluded, fakeIPs...); err != nil {
			return err
		}
		if err := svc.store.SetGeneralSettings(&next); err != nil {
			return fmt.Errorf("The protection has been installed but the setup has failed to save and the blockage is maintained: %w", err)
		}
	} else {
		// Explicit opt-out only. If persistence fails, do not touch the guard.
		if err := svc.store.SetGeneralSettings(&next); err != nil {
			return err
		}
		if err := core.deviceProtection.Disable(); err != nil {
			return errors.Join(err, svc.store.SetGeneralSettings(previous))
		}
	}
	logging.Info("device_protection.update", "Updated device protection: enabled=%t", enabled)
	return nil
}
