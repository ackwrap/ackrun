//go:build android

package service

import (
	"errors"

	tun "github.com/sagernet/sing-tun"
	"golang.org/x/sys/unix"
)

func openMobileTUN(fd int, options *tun.Options) (tun.Tun, error) {
	if fd < 0 {
		return nil, errors.New("The system VPN did not supply a TUN descriptor")
	}
	name, err := mobileTUNName(fd)
	if err != nil {
		return nil, err
	}
	duplicate, err := unix.FcntlInt(uintptr(fd), unix.F_DUPFD_CLOEXEC, 3)
	if err != nil {
		return nil, err
	}
	options.Name = name
	options.FileDescriptor = duplicate
	options.EXP_ExternalConfiguration = true
	device, err := tun.New(*options)
	if err != nil {
		return nil, errors.Join(err, unix.Close(duplicate))
	}
	return device, nil
}
