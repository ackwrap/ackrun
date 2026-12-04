//go:build !android && !ios

package service

import tun "github.com/sagernet/sing-tun"

func openMobileTUN(int, *tun.Options) (tun.Tun, error) {
	return nil, errNativeMobileVPNRequired
}
