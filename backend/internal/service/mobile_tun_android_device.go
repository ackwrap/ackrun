//go:build android

package service

import (
	"errors"
	"os"

	tun "github.com/sagernet/sing-tun"
	"golang.org/x/sys/unix"
)

const mobileMuxSocketBufferBytes = 4 * 1024 * 1024

func openMobileHostTUNPipe(fd int) (mobilePacketPipe, error) {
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
	if err := unix.SetNonblock(duplicate, true); err != nil {
		return nil, errors.Join(err, unix.Close(duplicate))
	}
	return &osFilePacketPipe{file: os.NewFile(uintptr(duplicate), name)}, nil
}

func openMobileTUN(fd int, options *tun.Options) (tun.Tun, mobilePacketPipe, error) {
	if fd < 0 {
		return nil, nil, errors.New("The system VPN did not supply a TUN descriptor")
	}
	name, err := mobileTUNName(fd)
	if err != nil {
		return nil, nil, err
	}
	pair, err := unix.Socketpair(unix.AF_UNIX, unix.SOCK_DGRAM, 0)
	if err != nil {
		return nil, nil, err
	}
	muxFD, singFD := pair[0], pair[1]
	for _, sockFD := range pair {
		unix.CloseOnExec(sockFD)
		if err := unix.SetNonblock(sockFD, true); err != nil {
			return nil, nil, errors.Join(err, unix.Close(muxFD), unix.Close(singFD))
		}
		_ = unix.SetsockoptInt(sockFD, unix.SOL_SOCKET, unix.SO_RCVBUF, mobileMuxSocketBufferBytes)
		_ = unix.SetsockoptInt(sockFD, unix.SOL_SOCKET, unix.SO_SNDBUF, mobileMuxSocketBufferBytes)
	}
	options.Name = name
	options.FileDescriptor = singFD
	options.GSO = false
	options.EXP_ExternalConfiguration = true
	device, err := tun.New(*options)
	if err != nil {
		return nil, nil, errors.Join(err, unix.Close(muxFD), unix.Close(singFD))
	}
	return device, &osFilePacketPipe{file: os.NewFile(uintptr(muxFD), name+"-mux")}, nil
}
