package service

import (
	"errors"
	"net"
	"os"

	tun "github.com/sagernet/sing-tun"
	"golang.org/x/sys/unix"
)

// Packet Tunnel exposes packets through NEPacketTunnelFlow. The Swift host
// supplies the other end of a datagram socket with a Darwin AF header.
type packetFlowTUN struct {
	*os.File
	name string
}

func (device *packetFlowTUN) Name() (string, error) { return device.name, nil }
func (*packetFlowTUN) Start() error                 { return nil }
func (*packetFlowTUN) UpdateRouteOptions(tun.Options) error {
	return errors.ErrUnsupported
}

func openMobileTUN(fd int, options *tun.Options) (tun.Tun, error) {
	addresses := append(append(options.Inet4Address[:0:0], options.Inet4Address...), options.Inet6Address...)
	interfaces, err := net.Interfaces()
	if err != nil {
		return nil, err
	}
	iface, found, err := findNativeTUNInterface("darwin", "", addresses, interfaces, func(iface net.Interface) ([]net.Addr, error) {
		return iface.Addrs()
	})
	if err != nil {
		return nil, err
	}
	if !found {
		return nil, errors.New("Could not find the configured Packet Tunnel interface")
	}
	duplicate, err := unix.FcntlInt(uintptr(fd), unix.F_DUPFD_CLOEXEC, 3)
	if err != nil {
		return nil, err
	}
	if err := unix.SetNonblock(duplicate, true); err != nil {
		return nil, errors.Join(err, unix.Close(duplicate))
	}
	options.Name = iface.Name
	return &packetFlowTUN{File: os.NewFile(uintptr(duplicate), iface.Name), name: iface.Name}, nil
}
