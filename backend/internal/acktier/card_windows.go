package acktier

import (
	"context"
	"errors"
	"fmt"
	"net"
	"net/netip"
	"os"
	"strings"
	"syscall"

	"github.com/ackwrap/acktier/pkg/types"
	tun "github.com/sagernet/sing-tun"
	"github.com/sagernet/sing/common/control"
	"golang.org/x/sys/windows"
	"golang.zx2c4.com/wireguard/windows/tunnel/winipcfg"
)

const meshMTU = 1280

func openPlatformTUN(options tun.Options) (*sharedTUN, error) {
	raw, err := tun.New(options)
	if err != nil {
		return nil, err
	}
	return &sharedTUN{
		Tun:     raw,
		options: options,
		addAliases: func(addresses meshAddresses) (func() error, error) {
			return assignMeshAddresses(options.Name, addresses)
		},
	}, nil
}

func interfaceLUID(name string) (winipcfg.LUID, error) {
	iface, err := net.InterfaceByName(name)
	if err != nil {
		return 0, err
	}
	return winipcfg.LUIDFromIndex(uint32(iface.Index))
}

func assignMeshAddresses(name string, addresses meshAddresses) (func() error, error) {
	luid, err := interfaceLUID(name)
	if err != nil {
		return nil, fmt.Errorf("无法定位 sing-box 网卡: %w", err)
	}
	removeIPv4, err := addMeshAddress(luid, windows.AF_INET, addresses.ipv4)
	if err != nil {
		return nil, err
	}
	if !addresses.ipv6.IsValid() {
		return removeIPv4, nil
	}
	removeIPv6, err := addMeshAddress(luid, windows.AF_INET6, addresses.ipv6)
	if err != nil {
		return nil, errors.Join(err, removeIPv4())
	}
	return func() error { return errors.Join(removeIPv6(), removeIPv4()) }, nil
}

func addMeshAddress(luid winipcfg.LUID, family winipcfg.AddressFamily, prefix netip.Prefix) (func() error, error) {
	if err := luid.AddIPAddress(prefix); err != nil {
		return nil, fmt.Errorf("无法添加 AckTier 组网地址: %w", err)
	}
	originalMTU, err := capMeshMTU(luid, family)
	if err != nil {
		return nil, errors.Join(err, luid.DeleteIPAddress(prefix))
	}
	return func() error {
		var restoreErr error
		if originalMTU > meshMTU {
			current, err := luid.IPInterface(family)
			if err == nil && current.NLMTU == meshMTU {
				current.NLMTU = originalMTU
				err = current.Set()
			}
			restoreErr = err
		}
		removeErr := luid.DeleteIPAddress(prefix)
		if errors.Is(removeErr, os.ErrNotExist) || errors.Is(removeErr, windows.ERROR_NOT_FOUND) {
			removeErr = nil
		}
		return errors.Join(removeErr, restoreErr)
	}, nil
}

func capMeshMTU(luid winipcfg.LUID, family winipcfg.AddressFamily) (uint32, error) {
	row, err := luid.IPInterface(family)
	if err != nil {
		return 0, err
	}
	original := row.NLMTU
	if original > meshMTU {
		row.NLMTU = meshMTU
		err = row.Set()
	}
	return original, err
}

func configureStandaloneCard(name string, self types.PeerNode) error {
	luid, err := interfaceLUID(name)
	if err != nil {
		return errors.New("无法定位 AckTier 创建的独立网卡")
	}
	if !self.IPv4.Is4() {
		return errors.New("AckTier 控制服务没有分配有效组网地址")
	}
	if _, err := luid.IPAddress(self.IPv4); err != nil {
		return errors.New("AckTier 独立网卡未配置控制服务分配的 IPv4 地址")
	}
	if _, err := capMeshMTU(luid, windows.AF_INET); err != nil {
		return fmt.Errorf("无法设置 AckTier 独立网卡 IPv4 MTU: %w", err)
	}
	if !self.IPv6.IsValid() {
		return nil
	}
	// The SDK's Windows device can ignore netsh's IPv6 error. Ensure the
	// SDK-created adapter has the overlay's on-link prefix for IPv6 peers.
	prefix := netip.PrefixFrom(self.IPv6, types.OverlayIPv6Prefix.Bits())
	if prefix.Masked() != types.OverlayIPv6Prefix {
		return errors.New("AckTier 控制服务分配了无效的组网 IPv6 地址")
	}
	row, err := luid.IPAddress(self.IPv6)
	switch {
	case errors.Is(err, windows.ERROR_NOT_FOUND), errors.Is(err, os.ErrNotExist):
		err = luid.AddIPAddress(prefix)
	case err == nil && row.OnLinkPrefixLength != uint8(prefix.Bits()):
		row.OnLinkPrefixLength = uint8(prefix.Bits())
		err = row.Set()
	}
	if err != nil {
		return fmt.Errorf("无法配置 AckTier 独立网卡 IPv6 地址: %w", err)
	}
	if _, err := capMeshMTU(luid, windows.AF_INET6); err != nil {
		return fmt.Errorf("无法设置 AckTier 独立网卡 IPv6 MTU: %w", err)
	}
	return nil
}

func standaloneDeviceError(err error) error {
	var dllErr *syscall.DLLError
	if errors.As(err, &dllErr) {
		return errors.New("AckTier 无法加载 wintun.dll，请检查 Ackwrap 可执行文件目录")
	}
	if strings.Contains(err.Error(), "Wintun") {
		return errors.New("AckTier 无法创建 Wintun 网卡，请检查 Ackwrap 的管理员权限")
	}
	return nil
}

func underlayDNSServers(_ context.Context, iface *control.Interface) ([]netip.Addr, error) {
	luid, err := winipcfg.LUIDFromIndex(uint32(iface.Index))
	if err != nil {
		return nil, err
	}
	return luid.DNS()
}
