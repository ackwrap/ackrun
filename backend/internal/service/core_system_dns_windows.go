package service

import (
	"context"
	"errors"

	"golang.zx2c4.com/wireguard/windows/tunnel/winipcfg"
)

func activateDesktopTUNDNS(context.Context, *desktopTUNDNS) (func(), error) {
	// sing-tun owns Windows interface DNS and its WFP session.
	return nil, nil
}

func verifyDesktopTUNDNS(_ context.Context, d *desktopTUNDNS) error {
	iface, err := d.tunInterface()
	if err != nil {
		return err
	}
	luid, err := winipcfg.LUIDFromIndex(uint32(iface.Index))
	if err != nil {
		return errors.New("无法定位 Windows TUN 网卡的 DNS 配置")
	}
	servers, err := luid.DNS()
	if err != nil {
		return errors.New("无法读取 Windows TUN 网卡的 DNS 配置")
	}
	if !sameDNSServers(servers, d.servers) {
		return errors.New("Windows TUN 网卡 DNS 与运行配置不一致")
	}
	return nil
}
