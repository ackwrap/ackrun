package service

import (
	"errors"
	"fmt"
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
		return errors.New("流量防泄漏已开启，请先关闭保护再切换到此模式")
	}
	return nil
}

func (svc *SingboxService) desiredProtectedSources() ([]string, error) {
	if svc.store == nil {
		return nil, errors.New("设备防泄漏设置存储不可用")
	}
	if svc.store.GetProxyMode() != "rule" || svc.store.GetInboundMode() == "mixed" {
		return nil, errors.New("设备防泄漏需要规则模式和 TUN 接管，请先关闭保护再切换模式")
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
		return nil, errors.New("请先配置并启用至少一条设备固定节点规则")
	}
	if len(cidrs) > 128 {
		return nil, errors.New("设备防泄漏最多支持 128 个地址范围")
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
				return errors.New("当前平台无法执行已开启的设备防泄漏保护")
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
		return errors.New("常驻防泄漏已开启，但缺少已安装的保护范围；请先核验防火墙并重新启用保护")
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
	logging.Info("device_protection.restore", "已恢复 %d 个地址范围的常驻防泄漏保护", len(persisted))
	return nil
}

func (svc *SettingsService) deviceProtectionStatus(settings *model.GeneralSettings) {
	settings.DeviceProtectionStatus = "disabled"
	if svc.singbox == nil || svc.singbox.deviceProtection == nil {
		if settings.DeviceProtectionEnabled {
			settings.DeviceProtectionStatus, settings.DeviceProtectionError = "error", "当前平台不支持已开启的设备防泄漏保护"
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
		err = errors.New("存在未完成的防泄漏操作，请重试启用或明确解除保护")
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
			logging.Error("device_protection.update", "更新设备防泄漏失败，目标状态: %t: %v", enabled, resultErr)
		}
	}()
	core := svc.singbox
	if core == nil || core.deviceProtection == nil {
		return errors.New("当前平台不支持设备防泄漏")
	}
	if core.IsRunning() {
		return errors.New("请先停止核心，再切换流量防泄漏")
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
			return errors.New("设备防泄漏需要规则模式和 TUN 接管")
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
			return fmt.Errorf("防护已安装但设置保存失败，保持阻断: %w", err)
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
	logging.Info("device_protection.update", "设备流量防泄漏开关: %t", enabled)
	return nil
}
