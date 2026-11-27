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
		return "armed\n", errors.New("无法读取本机流量防泄露设置")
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
		return LocalTrafficProtectionStatus{}, errors.New("当前平台不支持本机流量防泄露")
	}
	if svc.closing.Load() {
		return LocalTrafficProtectionStatus{}, errors.New("Ackwrap 正在关闭")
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
			return errors.New("请先启动带自动路由的 TUN 核心")
		}
		previousMode, err := svc.localTrafficProtectionMode()
		if err != nil {
			return err
		}
		if previousMode != "armed\n" {
			if err := writePrivateStateFile(path, []byte("armed\n")); err != nil {
				return errors.New("无法保存本机防泄露设置")
			}
		}
		err = svc.applyLocalTrafficProtection(run.config, true)
		if err != nil && previousMode == "" {
			// An unsuccessful transaction may have left protection in
			// place. Retain its intent unless absence can be verified.
			if active, checkErr := svc.localTrafficFirewall.IsInstalled(); checkErr == nil && !active {
				if removeErr := os.Remove(path); removeErr != nil && !errors.Is(removeErr, os.ErrNotExist) {
					err = errors.Join(err, errors.New("无法清除未完成的本机防泄露设置"))
				}
			}
		}
		return err
	})
	if err != nil {
		logging.Error("network.local_protection", "本机流量防泄露设置未完成: %v", err)
		return LocalTrafficProtectionStatus{}, err
	}
	return svc.localTrafficProtectionStatus(), nil
}

func disableLocalTrafficProtection(p *paths.Paths, firewall localTrafficFirewall) error {
	if err := firewall.Remove(); err != nil {
		return fmt.Errorf("解除本机阻断失败: %w", err)
	}
	if err := os.Remove(p.LocalTrafficProtectionPath()); err != nil && !errors.Is(err, os.ErrNotExist) {
		return errors.New("无法保存关闭本机防泄露的设置")
	}
	logging.Info("network.local_protection", "已关闭本机流量防泄露")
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
		return errors.New("本机流量防泄露需要一个启用自动路由的 TUN 入站")
	}
	fakeIPs, err := svc.deviceFakeIPCIDRsFrom(nil, state.FakeIPCIDRs)
	if err != nil {
		return fmt.Errorf("无法核对 FakeIP 例外: %w", err)
	}
	if applied, err := readAppliedCoreConfig(svc.paths); err != nil {
		return errors.New("无法核对上次应用的配置")
	} else if applied != nil {
		previous, err := configDeviceFakeIPCIDRs(applied.Data)
		if err != nil {
			return errors.New("无法核对上次应用的 FakeIP")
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
		return fmt.Errorf("无法应用本机流量防泄露: %w", err)
	}
	active, err := svc.localTrafficFirewall.IsInstalled()
	if err != nil || !active {
		return errors.New("无法核验本机流量阻断规则")
	}
	logging.Info("network.local_protection", "已核验本机流量阻断，允许已核验 TUN: %t", allowTunnel)
	return nil
}

func (svc *SingboxService) releaseLocalTrafficProtectionAfterStop() error {
	mode, err := svc.localTrafficProtectionMode()
	if err != nil || mode == "" {
		return err
	}
	return svc.withNetworkLifecycleLock(func() error {
		if err := svc.localTrafficFirewall.Remove(); err != nil {
			return fmt.Errorf("核心已停止，但解除本机阻断失败: %w", err)
		}
		if err := writePrivateStateFile(svc.paths.LocalTrafficProtectionPath(), []byte("paused\n")); err != nil {
			return errors.New("无法记录手动停核后的防泄露状态")
		}
		logging.Info("network.local_protection", "手动停核后暂停本机保护，下次启动将重新启用")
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
		return net.Interface{}, nil, errors.New("无法读取 TUN 配置")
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
	return net.Interface{}, nil, errors.New("未找到与运行配置一致的 TUN 接口")
}
