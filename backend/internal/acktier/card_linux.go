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
			return nil, errors.New("找不到 /dev/net/tun，OpenWrt 需要安装 kmod-tun")
		}
		if errors.Is(err, os.ErrPermission) {
			return nil, errors.New("AckTier 无法打开 TUN 网卡，请检查 root 或 CAP_NET_ADMIN 权限")
		}
		return nil, errors.New("无法打开 AckTier 的 Linux TUN 设备")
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
			return nil, errors.New("AckTier 网卡名称已被占用，请先检查同名网卡")
		}
		if errors.Is(err, os.ErrPermission) {
			return nil, errors.New("AckTier 无法创建 TUN 网卡，请检查 root 或 CAP_NET_ADMIN 权限")
		}
		return nil, errors.New("无法创建 AckTier 的 Linux TUN 网卡")
	}
	return &linuxPacketDevice{file: os.NewFile(uintptr(fd), path)}, nil
}

func (*linuxPacketDevice) Name() string { return InterfaceName }
func (*linuxPacketDevice) MTU() int     { return meshMTU }

// Configure installs only the overlay addresses on this device. Peer subnet
// advertisements must not replace the router's own connected routes.
func (*linuxPacketDevice) Configure(ipv4, ipv6 netip.Prefix, _ []netip.Prefix) error {
	if ipv4.Masked() != types.OverlayIPv4Prefix || ipv6.IsValid() && ipv6.Masked() != types.OverlayIPv6Prefix {
		return errors.New("AckTier 分配了无效的组网地址")
	}
	link, err := netlink.LinkByName(InterfaceName)
	if err != nil {
		return errors.New("无法定位 AckTier 独立网卡")
	}
	if err := netlink.LinkSetMTU(link, meshMTU); err != nil {
		return errors.New("无法设置 AckTier 独立网卡的 MTU")
	}
	for _, prefix := range []netip.Prefix{ipv4, ipv6} {
		if !prefix.IsValid() {
			continue
		}
		address, err := netlink.ParseAddr(prefix.String())
		if err != nil {
			return errors.New("无法解析 AckTier 组网地址")
		}
		if prefix.Addr().Is6() {
			address.Flags = unix.IFA_F_NODAD
		}
		if err := netlink.AddrAdd(link, address); err != nil && !errors.Is(err, os.ErrExist) {
			return errors.New("无法添加 AckTier 组网网卡地址")
		}
	}
	if err := netlink.LinkSetUp(link); err != nil {
		return errors.New("无法启用 AckTier 独立网卡")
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
		return errors.New("AckTier 独立网卡未就绪，请检查 TUN 权限")
	}
	addresses, err := iface.Addrs()
	if err != nil {
		return errors.New("无法读取 AckTier 独立网卡地址")
	}
	hasOverlay := func(addr netip.Addr, network netip.Prefix) bool {
		return slices.ContainsFunc(addresses, func(local net.Addr) bool {
			prefix, err := netip.ParsePrefix(local.String())
			return err == nil && prefix.Addr() == addr && prefix.Masked() == network
		})
	}
	if !hasOverlay(self.IPv4, types.OverlayIPv4Prefix) {
		return errors.New("AckTier 独立网卡未配置组网 IPv4 地址")
	}
	if self.IPv6.IsValid() && !hasOverlay(self.IPv6, types.OverlayIPv6Prefix) {
		return errors.New("AckTier 独立网卡未配置组网 IPv6 地址")
	}
	return nil
}

func standaloneDeviceError(error) error { return nil }
