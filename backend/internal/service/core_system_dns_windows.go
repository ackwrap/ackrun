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
		return errors.New("Unable to locate DNS configuration for Windows TUN cards")
	}
	servers, err := luid.DNS()
	if err != nil {
		return errors.New("Unable to read DNS configuration for Windows TUN cards")
	}
	if !sameDNSServers(servers, d.servers) {
		return errors.New("Windows TUN card DNS does not match running configuration")
	}
	return nil
}
