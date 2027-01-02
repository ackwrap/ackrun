package service

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"slices"
	"strings"

	"github.com/ackwrap/ackrun/internal/logging"
)

type coreLaunchConfig struct {
	publication *policyPublication
	snapshot    *coreConfigSnapshot
	runtimeData []byte
	network     activeTUNState
	blockIPv6   bool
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
	if err != nil {
		return err
	}
	if applied != nil {
		if applied.Manifest == nil {
			if err := svc.adoptLegacyProtectedConfig(applied); err != nil {
				return err
			}
			if applied.Manifest != nil {
				return writeAppliedCoreConfig(svc.paths, applied)
			}
		}
		return nil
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
	// A managed file saved before its first approval is only a candidate.
	// A legacy file has no manifest and still goes through exact verification.
	if selected.Manifest != nil && len(selected.Manifest.Sources) > 0 {
		return ErrConfigConfirmation
	}
	// Capture the verified legacy binding before the first editor write,
	// including upgrades where the core is intentionally stopped.
	if err := svc.adoptLegacyProtectedConfig(selected); err != nil {
		if saveErr := writeAppliedCoreConfig(svc.paths, selected); saveErr != nil {
			return errors.Join(err, saveErr)
		}
		return err
	}
	return writeAppliedCoreConfig(svc.paths, selected)
}

// A manual start may use a newly saved, verified selection. Never substitute
// a preview, publish a change of device policy, or roll back a newer automatic
// update based on the same saved file. Recovery uses prepareCoreLaunch(false).
func (svc *SingboxService) prepareManualLaunch() (*coreLaunchConfig, error) {
	configFileMu.Lock()
	before, err := readAppliedCoreConfig(svc.paths)
	if err == nil && before == nil {
		err = svc.recoverySnapshotRequired()
	}
	var selected *coreConfigSnapshot
	if err == nil {
		selected, err = svc.readSelectedCoreConfig()
		if before != nil && errors.Is(err, ErrConfigFileNotFound) {
			selected, err = before, nil
		}
	}
	configFileMu.Unlock()
	if err != nil {
		return nil, err
	}
	if before != nil && selected.BaseDigest == before.BaseDigest {
		return svc.checkCoreLaunch(before)
	}
	if selected.invalidSelection {
		return nil, errors.New("The selected configuration no longer matches its saved policy. Regenerate and save it or explicitly reload the file")
	}
	if before != nil && selected.Manifest == nil {
		return svc.checkCoreLaunch(before)
	}
	plan, err := svc.checkCoreLaunch(selected)
	if err != nil || selected.Manifest == nil {
		return plan, err
	}
	changes, err := publicationChanges(before, selected, true)
	if err != nil {
		return nil, err
	}
	if changes != (DeviceConfigChanges{}) {
		return nil, ErrConfigConfirmation
	}
	logging.Info("core.start", "Starting verified saved configuration")
	return plan, nil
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
		if err == nil && !explicit && selected.Manifest != nil && len(selected.Manifest.Sources) > 0 {
			err = ErrConfigConfirmation
		}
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
	data, err = svc.configureOpenWrtIPv6TUNRoutes(snapshot)
	if err != nil {
		return nil, err
	}
	data, err = svc.platformRuleConfig(data)
	if err != nil {
		return nil, err
	}
	return svc.validateCoreLaunch(snapshot, data)
}

// Drop the old generated listener only in the runtime copy, including when
// restoring an applied snapshot. Before manifests, the generator explicitly
// emitted both disabled CORS options alongside the mode. Only a dashboard
// with a nonempty secret could use its wildcard listener.
func withoutGeneratedClashListener(data []byte, managed bool) ([]byte, error) {
	if !bytes.Contains(data, []byte(`"external_controller"`)) {
		return data, nil
	}
	config, err := decodeRuleDocument(data)
	if err != nil {
		return nil, err
	}
	experimental, _ := config["experimental"].(map[string]any)
	clash, _ := experimental["clash_api"].(map[string]any)
	controller, _ := clash["external_controller"].(string)
	if controller == "" {
		return data, nil
	}
	if !managed {
		origins, ok := clash["access_control_allow_origin"].([]any)
		mode, _ := clash["default_mode"].(string)
		panel, _ := clash["external_ui"].(string)
		secret, _ := clash["secret"].(string)
		dashboard := strings.HasPrefix(controller, "0.0.0.0:") && strings.TrimSpace(panel) != "" && strings.TrimSpace(secret) != ""
		if !ok || len(origins) != 0 || clash["access_control_allow_private_network"] != false ||
			mode == "" || (!strings.HasPrefix(controller, "127.0.0.1:") && !dashboard) {
			return data, nil
		}
	}
	delete(clash, "external_controller")
	delete(clash, "secret")
	delete(clash, "access_control_allow_origin")
	delete(clash, "access_control_allow_private_network")
	return json.Marshal(config)
}

func (svc *SingboxService) validateCoreLaunch(snapshot *coreConfigSnapshot, data []byte) (*coreLaunchConfig, error) {
	data, err := withoutGeneratedClashListener(data, snapshot.Manifest != nil && !snapshot.Manifest.Legacy)
	if err != nil {
		return nil, err
	}
	data, state, err := runtimeTUNConfig(data, systemTUNIPv6)
	if err != nil {
		return nil, err
	}
	if err := checkEmbeddedConfig(svc.embeddedCore, data); err != nil {
		return nil, err
	}
	if !state.Enabled && svc.mobileVPN != nil {
		return nil, errors.New("Select a TUN configuration to connect the system VPN")
	}
	if mobileOS() {
		if state.Enabled && svc.mobileVPN == nil {
			return nil, errNativeMobileVPNRequired
		}
		// Android/iOS own routes through the authorized VPN, not Linux iproute2.
		state.ManagesRoutes = false
	}
	if snapshot.Manifest != nil {
		state.DeviceSources = snapshot.Manifest.Sources
	}
	plan := &coreLaunchConfig{snapshot: snapshot, runtimeData: data, network: state, switchProtection: snapshot.NarrowAfterStart}
	// A rollback can supply already adapted runtime bytes. Compare with
	// the portable source so it retains the guard, while an explicitly
	// IPv4-only custom profile keeps its existing behavior.
	if state.needsIPv6FallbackCheck() {
		portable, err := parseActiveTUNState(snapshot.Data)
		if err != nil {
			return nil, err
		}
		plan.blockIPv6 = portable.ExpectedIPv6
	}
	if _, err := svc.validateDeviceConfig(plan); err != nil {
		return nil, err
	}
	return plan, nil
}

func (svc *SingboxService) withNetworkLifecycleLock(action func() error) error {
	svc.networkLifecycleMu.Lock()
	defer svc.networkLifecycleMu.Unlock()
	if svc.paths != nil && svc.paths.DataDir != "" {
		release, err := acquireNetworkLifecycleFileLock(svc.paths.NetworkLifecycleLockPath())
		if err != nil {
			return err
		}
		defer release()
	}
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
			return errors.New("Opened Permanent Leaks Without Last Range Refusal to Reload")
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
			return fmt.Errorf("The old and new areas of protection cannot be merged. %w", err)
		}
		if svc.transitionGuard == nil {
			return errors.New("Lack of leak-proofing services and refusal to change the scope of equipment protection")
		}
		if err := svc.protectCoreTransition(plan.network); err != nil {
			return err
		}
		excluded, fakeIPs, err := svc.coreProtectionParameters(plan.network)
		if err != nil {
			return err
		}
		if err := svc.deviceProtection.Apply(union, excluded, fakeIPs...); err != nil {
			return fmt.Errorf("The extension of the permanent leak protection has failed to preserve the original example and switch protection: %w", err)
		}
		plan.switchProtection = true
		logging.Info("device_protection.apply", "Old and new totals protected before switching %d  Scope of equipment", len(union))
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
			return errors.New("There are incomplete equipment leak-proof operations, please process them in settings first")
		}
		return svc.deviceProtection.VerifyDisabled()
	}
	desired := plan.network.DeviceSources
	if !slices.Equal(persisted, desired) {
		if !plan.switchProtection {
			return errors.New("Enduring leak range inconsistent with the applied configuration; blockage retained; please retry reload configuration")
		}
		for _, source := range desired {
			if !slices.Contains(persisted, source) {
				return errors.New("Protracted leaks did not cover the new configuration and refused to activate the core")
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
		if plan.blockIPv6 {
			if err := svc.ipv6Guard.verify(); err != nil {
				return err
			}
		}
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
					return fmt.Errorf("Could not narrow device protection after applying the new configuration. The transition was aborted: %w", err)
				}
				logging.Info("device_protection.apply", "Core ready. Switched to %d  Scope of equipment", len(plan.network.DeviceSources))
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
			return false, errors.New("MAC device binding requires permanent leak protection first.")
		}
		return false, nil
	}
	if svc.deviceProtection == nil {
		return false, errors.New("The current platform does not support leakproofing of open devices")
	}
	if plan.snapshot.Manifest == nil {
		return false, errors.New("Device protection requires a verified managed configuration. Regenerate, save, and reload it")
	}
	if len(state.DeviceSources) == 0 {
		return false, errors.New("The configuration requires device rules while protection is enabled. Disable protection before applying it")
	}
	cidrs, macs := splitDeviceSources(state.DeviceSources)
	slices.Sort(state.DeviceDNSCIDRs)
	if !state.AutoRedirect || !slices.Equal(state.DeviceDNSCIDRs, cidrs) || state.DeviceMAC != (len(macs) > 0) {
		return false, errors.New("The configured TUN or DNS entry does not cover protected devices")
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
				return false, errors.New("Device protection requires the managed tun0 interface")
			}
			actual, err := normalizeExcludedInterfaces(inbound.ExcludedInterfaces)
			if err != nil {
				return false, err
			}
			if !slices.Equal(actual, excluded) {
				return false, errors.New("The configured interface exclusions do not match the device protection policy. Regenerate and reload the configuration")
			}
		}
	}
	return true, nil
}
