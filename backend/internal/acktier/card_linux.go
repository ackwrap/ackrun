//go:build linux && !android

package acktier

import (
	"errors"
	"net"
	"net/netip"
	"os"
	"slices"
	"syscall"

	"github.com/ackwrap/acktier/pkg/client"
	"github.com/ackwrap/acktier/pkg/types"
	"github.com/sagernet/netlink"
	"golang.org/x/sys/unix"
)

func prepareUnderlay(dialer net.Dialer) (net.Dialer, func() error, error) {
	// The backend supplies a marked dialer with the system's upstream resolvers.
	return dialer, func() error { return nil }, nil
}

type linuxPacketDevice struct {
	file        *os.File
	status      func() client.StatusResponse
	closeBypass func() error
}

func openStandalonePacketDevice(status func() client.StatusResponse) (client.PacketDevice, error) {
	const path = "/dev/net/tun"
	fd, err := unix.Open(path, unix.O_RDWR|unix.O_CLOEXEC|unix.O_NONBLOCK, 0)
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return nil, errors.New("/dev/net/tun was not found. Install kmod-tun on OpenWrt")
		}
		if errors.Is(err, os.ErrPermission) {
			return nil, errors.New("AckTier could not open the TUN interface. Check root or CAP_NET_ADMIN permissions")
		}
		return nil, errors.New("Unable to open Linux TUN device for AckTier")
	}
	request, err := unix.NewIfreq(InterfaceName)
	if err == nil {
		// Never attach to an administrator-owned persistent interface.
		request.SetUint16(unix.IFF_TUN | unix.IFF_NO_PI | unix.IFF_TUN_EXCL)
		err = unix.IoctlIfreq(fd, unix.TUNSETIFF, request)
	}
	if err != nil {
		_ = unix.Close(fd)
		if errors.Is(err, syscall.EBUSY) {
			return nil, errors.New("The AckTier interface name is already in use")
		}
		if errors.Is(err, os.ErrPermission) {
			return nil, errors.New("AckTier could not create the TUN interface. Check root or CAP_NET_ADMIN permissions")
		}
		return nil, errors.New("Could not create Linux TUN card for AckTier")
	}
	file := os.NewFile(uintptr(fd), path)
	iface, err := net.InterfaceByName(InterfaceName)
	if err != nil {
		return nil, errors.Join(errors.New("Could not locate the dedicated AckTier interface"), file.Close())
	}
	closeBypass, err := installMeshBypass(iface.Index)
	if err != nil {
		return nil, errors.Join(err, file.Close())
	}
	return &linuxPacketDevice{file: file, status: status, closeBypass: closeBypass}, nil
}

func (*linuxPacketDevice) Name() string { return InterfaceName }
func (*linuxPacketDevice) MTU() int     { return meshMTU }

func (d *linuxPacketDevice) Configure(ipv4, ipv6 netip.Prefix, _ []netip.Prefix) error {
	link, err := netlink.LinkByName(InterfaceName)
	if err != nil {
		return errors.New("Could not locate the dedicated AckTier interface")
	}
	if err := configureMeshRoutes(link, ipv4, ipv6, d.status); err != nil {
		// Leave no partially configured tunnel active after a failed update.
		return errors.Join(err, netlink.LinkSetDown(link))
	}
	return nil
}

func (d *linuxPacketDevice) ReadPacket(buffer []byte) (int, error) {
	return d.file.Read(buffer)
}

func (d *linuxPacketDevice) WritePacket(packet []byte) error {
	_, err := d.file.Write(packet)
	return err
}

func (d *linuxPacketDevice) Close() error {
	err := d.file.Close()
	if errors.Is(err, os.ErrClosed) {
		err = nil
	}
	return errors.Join(err, d.closeBypass())
}

func configureStandaloneCard(name string, self types.PeerNode) error {
	iface, err := net.InterfaceByName(name)
	if err != nil || iface.Flags&net.FlagUp == 0 || iface.MTU != meshMTU {
		return errors.New("The dedicated AckTier interface is not ready. Check TUN permissions")
	}
	addresses, err := iface.Addrs()
	if err != nil {
		return errors.New("Could not read addresses from the AckTier interface")
	}
	hasAddress := func(addr netip.Addr) bool {
		return slices.ContainsFunc(addresses, func(local net.Addr) bool {
			prefix, err := netip.ParsePrefix(local.String())
			return err == nil && prefix.Addr() == addr && prefix.Bits() == addr.BitLen()
		})
	}
	if !hasAddress(self.IPv4) {
		return errors.New("AckTier Independent Card Unconfigured Group Network IPv4 Address")
	}
	if self.IPv6.IsValid() && !hasAddress(self.IPv6) {
		return errors.New("AckTier Independent Card Unconfigured Group Network IPv6 Address")
	}
	return nil
}

func standaloneDeviceError(error) error { return nil }
