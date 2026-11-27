package service

import (
	"errors"
	"fmt"
	"net"
	"net/netip"
	"os"
	"runtime"

	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/paths"
	"github.com/sagernet/sing/common/json"
	"github.com/sagernet/sing/common/json/badoption"
)

// The system rule set survives the management process. Only an explicit opt
// out, network reset, or a confirmed manual core stop may remove it.
type localTrafficFirewall interface {
	Apply(config []byte, allowTunnel bool, lan []netip.Prefix) error
	IsInstalled() (bool, error)
	Remove() error
}

type LocalTrafficProtectionStatus struct {
	Supported bool   `json:"supported"`
	Enabled   bool   `json:"enabled"`
	CanEnable bool   `json:"can_enable"`
	Status    string `json:"status"`
}

func (svc *SingboxService) localTrafficProtectionMode() (string, error) {
	if svc.localTrafficFirewall == nil {
		return "", nil
	}
	data, err := os.ReadFile(svc.paths.LocalTrafficProtectionPath())
	if errors.Is(err, os.ErrNotExist) {
		return "", nil
	}
	mode := string(data)
	if err != nil || (mode != "armed\n" && mode != "paused\n") {
		return "armed\n", errors.New("Unable to read current traffic leakproof settings")
	}
	return mode, nil
}

func (svc *SingboxService) LocalTrafficProtection() LocalTrafficProtectionStatus {
	svc.lifecycleMu.Lock()
	defer svc.lifecycleMu.Unlock()
	return svc.localTrafficProtectionStatus()
}

func (svc *SingboxService) localTrafficProtectionStatus() LocalTrafficProtectionStatus {
	if svc.localTrafficFirewall == nil {
		return LocalTrafficProtectionStatus{Status: "unsupported"}
	}
	svc.mu.Lock()
	run := svc.readyEmbeddedRunLocked()
	svc.mu.Unlock()
	status := LocalTrafficProtectionStatus{
		Supported: true,
		Status:    "disabled",
	}
	if run != nil {
		state, err := parseActiveTUNState(run.config)
		status.CanEnable = err == nil && state.RouteManagingInbounds == 1 && !state.AutoRedirect
	}
	mode, err := svc.localTrafficProtectionMode()
	status.Enabled = mode != ""
	if err != nil {
		status.Status = "error"
	} else if status.Enabled {
		active, err := svc.localTrafficFirewall.IsInstalled()
		switch {
		case err != nil || (!active && (mode != "paused\n" || run != nil)):
			status.Status = "error"
		case !active:
			status.Status = "paused"
		case run == nil:
			status.Status = "blocking"
		default:
			status.Status = "protected"
		}
	}
	return status
}

func (svc *SingboxService) SetLocalTrafficProtection(enabled bool) (LocalTrafficProtectionStatus, error) {
	svc.lifecycleMu.Lock()
	defer svc.lifecycleMu.Unlock()
	if svc.localTrafficFirewall == nil {
		return LocalTrafficProtectionStatus{}, errors.New("The current platform does not support this traffic to prevent leakage")
	}
	if svc.closing.Load() {
		return LocalTrafficProtectionStatus{}, errors.New("Ackwrap is closing")
	}
	err := svc.withNetworkLifecycleLock(func() error {
		path := svc.paths.LocalTrafficProtectionPath()
		if !enabled {
			// Keep the enabled intent if removing the firewall fails. A
			// restarted daemon must not assume the user opted out.
			return disableLocalTrafficProtection(svc.paths, svc.localTrafficFirewall)
		}
		svc.mu.Lock()
		run := svc.readyEmbeddedRunLocked()
		svc.mu.Unlock()
		if run == nil {
			return errors.New("Start the TUN core with automatic route")
		}
		previousMode, err := svc.localTrafficProtectionMode()
		if err != nil {
			return err
		}
		if previousMode != "armed\n" {
			if err := writePrivateStateFile(path, []byte("armed\n")); err != nil {
				return errors.New("Could not save local traffic protection settings")
			}
		}
		err = svc.applyLocalTrafficProtection(run.config, true)
		if err != nil && previousMode == "" {
			// An unsuccessful transaction may have left protection in
			// place. Retain its intent unless absence can be verified.
			if active, checkErr := svc.localTrafficFirewall.IsInstalled(); checkErr == nil && !active {
				if removeErr := os.Remove(path); removeErr != nil && !errors.Is(removeErr, os.ErrNotExist) {
					err = errors.Join(err, errors.New("Unable to clear incomplete HID leak-proof settings"))
				}
			}
		}
		return err
	})
	if err != nil {
		logging.Error("network.local_protection", "The leak-proof configuration of the current traffic was not completed: %v", err)
		return LocalTrafficProtectionStatus{}, err
	}
	return svc.localTrafficProtectionStatus(), nil
}

func disableLocalTrafficProtection(p *paths.Paths, firewall localTrafficFirewall) error {
	if err := firewall.Remove(); err != nil {
		return fmt.Errorf("This post is part of our special coverage Syria Protests 2011. %w", err)
	}
	if err := os.Remove(p.LocalTrafficProtectionPath()); err != nil && !errors.Is(err, os.ErrNotExist) {
		return errors.New("Could not save the settings to disable local traffic protection")
	}
	logging.Info("network.local_protection", "We've shut down our traffic to prevent leakage.")
	return nil
}

// Callers serialize changes with the core lifecycle and with network cleanup.
func (svc *SingboxService) maintainLocalTrafficProtection(config []byte, allowTunnel bool) error {
	mode, err := svc.localTrafficProtectionMode()
	if err != nil || mode == "" {
		return err
	}
	if err := svc.applyLocalTrafficProtection(config, allowTunnel); err != nil {
		return err
	}
	if mode == "paused\n" {
		return writePrivateStateFile(svc.paths.LocalTrafficProtectionPath(), []byte("armed\n"))
	}
	return nil
}

func (svc *SingboxService) applyLocalTrafficProtection(config []byte, allowTunnel bool) error {
	state, err := parseActiveTUNState(config)
	if err != nil || state.RouteManagingInbounds != 1 || state.AutoRedirect {
		return errors.New("The current traffic-proof leak requires an automatic router-enabled TUN entry station")
	}
	fakeIPs, err := svc.deviceFakeIPCIDRsFrom(nil, state.FakeIPCIDRs)
	if err != nil {
		return fmt.Errorf("Unable to check FakeIP exception: %w", err)
	}
	if applied, err := readAppliedCoreConfig(svc.paths); err != nil {
		return errors.New("Could not check last applied configuration")
	} else if applied != nil {
		previous, err := configDeviceFakeIPCIDRs(applied.Data)
		if err != nil {
			return errors.New("Could not verify last applied FakeIP")
		}
		fakeIPs = appendUniqueStrings(fakeIPs, previous...)
	}
	networks, err := excludeDeviceFakeIPCIDRs(deviceLocalDestinationCIDRs(), fakeIPs)
	if err != nil {
		return err
	}
	lan := make([]netip.Prefix, 0, len(networks))
	for _, network := range networks {
		lan = append(lan, netip.MustParsePrefix(network))
	}
	if err := svc.localTrafficFirewall.Apply(config, allowTunnel, lan); err != nil {
		return fmt.Errorf("This is not possible to use the current traffic to prevent leakage: %w", err)
	}
	active, err := svc.localTrafficFirewall.IsInstalled()
	if err != nil || !active {
		return errors.New("Unable to verify log-block rules.")
	}
	logging.Info("network.local_protection", "Verifying this machine traffic block to allow verified TUN: %t", allowTunnel)
	return nil
}

func (svc *SingboxService) releaseLocalTrafficProtectionAfterStop() error {
	mode, err := svc.localTrafficProtectionMode()
	if err != nil || mode == "" {
		return err
	}
	return svc.withNetworkLifecycleLock(func() error {
		if err := svc.localTrafficFirewall.Remove(); err != nil {
			return fmt.Errorf("The core has stopped, but it has failed to stop: %w", err)
		}
		if err := writePrivateStateFile(svc.paths.LocalTrafficProtectionPath(), []byte("paused\n")); err != nil {
			return errors.New("Unable to record the leak-proof post-manual de-nuclear.")
		}
		logging.Info("network.local_protection", "We're suspending our protection after we're manual. Next launch will be restarted.")
		return nil
	})
}

func localTrafficTunnel(config []byte) (net.Interface, []netip.Prefix, error) {
	var options struct {
		Inbounds []struct {
			Type      string                           `json:"type"`
			Name      string                           `json:"interface_name"`
			AutoRoute bool                             `json:"auto_route"`
			Addresses badoption.Listable[netip.Prefix] `json:"address"`
		} `json:"inbounds"`
	}
	if err := json.Unmarshal(config, &options); err != nil {
		return net.Interface{}, nil, errors.New("Unable to read TUN configuration")
	}
	for _, inbound := range options.Inbounds {
		if inbound.Type != "tun" || !inbound.AutoRoute || len(inbound.Addresses) == 0 {
			continue
		}
		name := inbound.Name
		if runtime.GOOS == "darwin" && name == "tun0" {
			name = ""
		}
		interfaces, err := net.Interfaces()
		if err == nil {
			iface, found, err := findNativeTUNInterface(runtime.GOOS, name, inbound.Addresses, interfaces, func(iface net.Interface) ([]net.Addr, error) {
				return iface.Addrs()
			})
			if err == nil && found {
				return iface, inbound.Addresses, nil
			}
		}
		break
	}
	return net.Interface{}, nil, errors.New("No TUN interface was found to match the configuration of running")
}
