package service

import (
	"encoding/json"
	"errors"
	"fmt"
	"slices"

	"github.com/ackwrap/ackrun/internal/logging"
)

type coreLaunchConfig struct {
	snapshot *coreConfigSnapshot
	network  activeTUNState
	// A verified transition guard must remain installed while a wider
	// persistent policy is in use. Only an explicit publication (or its
	// rollback) can authorize narrowing it after readiness.
	switchProtection bool
	published        bool
	retainDNSMasq    bool // explicit reload with a verified, unchanged dnsmasq target
}

// Preserve the selected legacy file before serving write APIs. On upgrades
// it is the only evidence of the previously selected config; the database is
// not evidence of what actually ran.
func (svc *SingboxService) PreserveSelectedCoreConfig() error {
	configFileMu.Lock()
	defer configFileMu.Unlock()
	applied, err := readAppliedCoreConfig(svc.paths)
	if err != nil || applied != nil {
		return err
	}
	if err := svc.recoverySnapshotRequired(); err != nil {
		return err
	}
	selected, err := svc.readSelectedCoreConfig()
	if errors.Is(err, ErrConfigFileNotFound) {
		return nil
	}
	if err != nil {
		return err
	}
	return writeAppliedCoreConfig(svc.paths, selected)
}

func (svc *SingboxService) prepareCoreLaunch(explicit bool) (*coreLaunchConfig, error) {
	configFileMu.Lock()
	applied, err := readAppliedCoreConfig(svc.paths)
	if !explicit && err == nil && applied == nil {
		err = svc.recoverySnapshotRequired()
	}
	if explicit || (err == nil && applied == nil) {
		var selected *coreConfigSnapshot
		selected, err = svc.readSelectedCoreConfig()
		if err == nil && (applied == nil || applied.BaseDigest != selected.BaseDigest) {
			applied = selected
		}
	}
	configFileMu.Unlock()
	if err != nil {
		return nil, err
	}
	return svc.checkCoreLaunch(applied)
}

func (svc *SingboxService) checkCoreLaunch(snapshot *coreConfigSnapshot) (*coreLaunchConfig, error) {
	if err := svc.adoptLegacyProtectedConfig(snapshot); err != nil {
		return nil, err
	}
	data, err := configureCoreRuntimeAPI(snapshot.Data, svc.runtimeAPISecret)
	if err != nil {
		return nil, err
	}
	snapshot.Data = data
	if snapshot.Manifest != nil {
		snapshot.Manifest.Digest = coreConfigDigest(data)
	}
	if err := checkEmbeddedConfig(svc.embeddedCore, data); err != nil {
		return nil, err
	}
	state, err := parseActiveTUNState(data)
	if err != nil {
		return nil, err
	}
	if snapshot.Manifest != nil {
		state.DeviceSources = snapshot.Manifest.Sources
	}
	plan := &coreLaunchConfig{snapshot: snapshot, network: state, switchProtection: snapshot.NarrowAfterStart}
	if _, err := svc.validateDeviceConfig(plan); err != nil {
		return nil, err
	}
	return plan, nil
}

func (svc *SingboxService) withNetworkLifecycleLock(action func() error) error {
	svc.networkLifecycleMu.Lock()
	defer svc.networkLifecycleMu.Unlock()
	release, err := acquireNetworkLifecycleFileLock(svc.paths.NetworkLifecycleLockPath())
	if err != nil {
		return err
	}
	defer release()
	return action()
}

// Widen before touching the old core. This gate is needed even when the
// old instance is up: an address missing in either config must not reach a
// transparent listener and take the default (possibly direct) path.
func (svc *SingboxService) stageCorePublication(plan *coreLaunchConfig) (prior []string, err error) {
	err = svc.withNetworkLifecycleLock(func() error {
		enabled, err := svc.validateDeviceConfig(plan)
		if err != nil {
			return err
		}
		if !enabled {
			return svc.verifyCoreProtection(plan)
		}
		prior, err = svc.deviceProtection.Sources()
		if err != nil {
			return err
		}
		if len(prior) == 0 {
			return errors.New("已开启的常驻防泄漏缺少持久范围，拒绝重载")
		}
		if slices.Equal(prior, plan.network.DeviceSources) {
			if err := svc.restoreDeviceProtection(plan.network.FakeIPCIDRs...); err != nil {
				return err
			}
			return svc.verifyCoreProtection(plan)
		}
		union := appendUniqueStrings(append([]string(nil), prior...), plan.network.DeviceSources...)
		union, err = normalizeDeviceSources(union)
		if err != nil {
			return fmt.Errorf("新旧保护范围无法合并，请分批应用设备变更: %w", err)
		}
		if svc.transitionGuard == nil {
			return errors.New("缺少切换防泄漏服务，拒绝改变设备保护范围")
		}
		if err := svc.protectCoreTransition(plan.network); err != nil {
			return err
		}
		excluded, fakeIPs, err := svc.coreProtectionParameters(plan.network)
		if err != nil {
			return err
		}
		if err := svc.deviceProtection.Apply(union, excluded, fakeIPs...); err != nil {
			return fmt.Errorf("扩大常驻防泄漏范围失败，保留原实例与切换防护: %w", err)
		}
		plan.switchProtection = true
		logging.Info("device_protection.apply", "切换前已保护新旧合计 %d 个设备范围", len(union))
		return nil
	})
	return prior, err
}

func (svc *SingboxService) verifyCoreProtection(plan *coreLaunchConfig) error {
	enabled, err := svc.validateDeviceConfig(plan)
	if err != nil || svc.deviceProtection == nil {
		return err
	}
	persisted, err := svc.deviceProtection.Sources()
	if err != nil {
		return err
	}
	if !enabled {
		if len(persisted) != 0 {
			return errors.New("存在未完成的设备防泄漏操作，请先在设置中处理")
		}
		return svc.deviceProtection.VerifyDisabled()
	}
	desired := plan.network.DeviceSources
	if !slices.Equal(persisted, desired) {
		if !plan.switchProtection {
			return errors.New("持久防泄漏范围与已应用配置不一致，已保留阻断；请重试重载配置")
		}
		for _, source := range desired {
			if !slices.Contains(persisted, source) {
				return errors.New("持久防泄漏未覆盖新配置，拒绝启动核心")
			}
		}
	}
	excluded, fakeIPs, err := svc.coreProtectionParameters(plan.network)
	if err != nil {
		return err
	}
	return svc.deviceProtection.Verify(persisted, excluded, fakeIPs...)
}

func (svc *SingboxService) coreProtectionParameters(state activeTUNState) (excluded, fakeIPs []string, err error) {
	excluded, err = deviceExcludedInterfaces(svc.store)
	if err != nil {
		return nil, nil, err
	}
	fakeIPs, err = svc.deviceFakeIPCIDRsFrom(nil, state.FakeIPCIDRs)
	return
}

// Readiness (including DNS and network ownership) precedes publication.
// Record the approved config before narrowing: after an interruption the
// wider boot policy is safe and only this revision may complete the switch.
func (svc *SingboxService) finishCoreLaunch(plan *coreLaunchConfig) error {
	return svc.withNetworkLifecycleLock(func() error {
		if err := svc.verifyCoreProtection(plan); err != nil {
			return err
		}
		configFileMu.Lock()
		defer configFileMu.Unlock()
		plan.snapshot.NarrowAfterStart = plan.switchProtection
		if err := writeAppliedCoreConfig(svc.paths, plan.snapshot); err != nil {
			return err
		}
		plan.published = true
		if plan.switchProtection {
			enabled, err := svc.validateDeviceConfig(plan)
			if err != nil {
				return err
			}
			if enabled {
				excluded, fakeIPs, err := svc.coreProtectionParameters(plan.network)
				if err != nil {
					return err
				}
				if err := svc.deviceProtection.Narrow(plan.network.DeviceSources, excluded, fakeIPs...); err != nil {
					return fmt.Errorf("新配置已就绪，但收窄设备防护失败；保留切换阻断: %w", err)
				}
				logging.Info("device_protection.apply", "核心就绪，已切换至 %d 个设备范围", len(plan.network.DeviceSources))
			}
			plan.snapshot.NarrowAfterStart = false
			if err := writeAppliedCoreConfig(svc.paths, plan.snapshot); err != nil {
				return err
			}
		}
		return nil
	})
}

func (svc *SingboxService) validateDeviceConfig(plan *coreLaunchConfig) (bool, error) {
	if svc.store == nil {
		return false, nil
	}
	settings, err := svc.store.GetGeneralSettings()
	if err != nil {
		return false, err
	}
	state := plan.network
	if !settings.DeviceProtectionEnabled {
		if state.DeviceMAC {
			return false, errors.New("MAC 设备绑定需要先开启常驻防泄漏保护")
		}
		return false, nil
	}
	if svc.deviceProtection == nil {
		return false, errors.New("当前平台不支持已开启的设备防泄漏")
	}
	if plan.snapshot.Manifest == nil {
		return false, errors.New("设备防泄漏需要经过校验的受管配置，请重新生成、保存并重载")
	}
	if len(state.DeviceSources) == 0 {
		return false, errors.New("防泄漏已开启，不能应用没有设备规则的配置；请先明确关闭保护")
	}
	cidrs, macs := splitDeviceSources(state.DeviceSources)
	slices.Sort(state.DeviceDNSCIDRs)
	if !state.AutoRedirect || !slices.Equal(state.DeviceDNSCIDRs, cidrs) || state.DeviceMAC != (len(macs) > 0) {
		return false, errors.New("配置的 TUN 或 DNS 入口未覆盖受保护设备")
	}
	excluded, err := deviceExcludedInterfaces(svc.store)
	if err != nil {
		return false, err
	}
	var config struct {
		Inbounds []struct {
			Type               string   `json:"type"`
			InterfaceName      string   `json:"interface_name"`
			ExcludedInterfaces []string `json:"exclude_interface"`
		} `json:"inbounds"`
	}
	if err := json.Unmarshal(plan.snapshot.Data, &config); err != nil {
		return false, err
	}
	for _, inbound := range config.Inbounds {
		if inbound.Type == "tun" {
			if inbound.InterfaceName != "tun0" {
				return false, errors.New("设备防泄漏仅支持受管 tun0 接口")
			}
			actual, err := normalizeExcludedInterfaces(inbound.ExcludedInterfaces)
			if err != nil {
				return false, err
			}
			if !slices.Equal(actual, excluded) {
				return false, errors.New("配置的接口排除与防泄漏策略不一致，请重新生成并重载")
			}
		}
	}
	return true, nil
}
