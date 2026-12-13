//go:build !android && !ios

package service

import tun "github.com/sagernet/sing-tun"

func openMobileHostTUNPipe(int) (mobilePacketPipe, error) {
	return nil, nil
}

func openMobileTUN(int, *tun.Options) (tun.Tun, mobilePacketPipe, error) {
	return nil, nil, errNativeMobileVPNRequired
}
