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
	file *os.File
}

func openStandalonePacketDevice() (client.PacketDevice, error) {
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
	return &linuxPacketDevice{file: os.NewFile(uintptr(fd), path)}, nil
}

func (*linuxPacketDevice) Name() string { return InterfaceName }
func (*linuxPacketDevice) MTU() int     { return meshMTU }

// Configure installs only the overlay addresses on this device. Peer subnet
// advertisements must not replace the router's own connected routes.
func (*linuxPacketDevice) Configure(ipv4, ipv6 netip.Prefix, _ []netip.Prefix) error {
	if ipv4.Masked() != types.OverlayIPv4Prefix || ipv6.IsValid() && ipv6.Masked() != types.OverlayIPv6Prefix {
		return errors.New("AckTier assigns invalid group address")
	}
	link, err := netlink.LinkByName(InterfaceName)
	if err != nil {
		return errors.New("Unable to locate AckTier independent web card")
	}
	if err := netlink.LinkSetMTU(link, meshMTU); err != nil {
		return errors.New("Unable to set MTU for AckTier standalone card")
	}
	for _, prefix := range []netip.Prefix{ipv4, ipv6} {
		if !prefix.IsValid() {
			continue
		}
		address, err := netlink.ParseAddr(prefix.String())
		if err != nil {
			return errors.New("Could not parse the AckTier mesh address")
		}
		if prefix.Addr().Is6() {
			address.Flags = unix.IFA_F_NODAD
		}
		if err := netlink.AddrAdd(link, address); err != nil && !errors.Is(err, os.ErrExist) {
			return errors.New("Unable to add AckTier Group Webcard address")
		}
	}
	if err := netlink.LinkSetUp(link); err != nil {
		return errors.New("Unable to enable AckTier independent webcard")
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
	if err := d.file.Close(); !errors.Is(err, os.ErrClosed) {
		return err
	}
	return nil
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
	hasOverlay := func(addr netip.Addr, network netip.Prefix) bool {
		return slices.ContainsFunc(addresses, func(local net.Addr) bool {
			prefix, err := netip.ParsePrefix(local.String())
			return err == nil && prefix.Addr() == addr && prefix.Masked() == network
		})
	}
	if !hasOverlay(self.IPv4, types.OverlayIPv4Prefix) {
		return errors.New("AckTier Independent Card Unconfigured Group Network IPv4 Address")
	}
	if self.IPv6.IsValid() && !hasOverlay(self.IPv6, types.OverlayIPv6Prefix) {
		return errors.New("AckTier Independent Card Unconfigured Group Network IPv6 Address")
	}
	return nil
}

func standaloneDeviceError(error) error { return nil }
