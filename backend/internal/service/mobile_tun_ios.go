package service

import (
	"errors"
	"net"
	"os"
	"sync"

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

type darwinAFPacketPipe struct {
	file                  *os.File
	readMu, writeMu       sync.Mutex
	readFrame, writeFrame []byte
}

func (p *darwinAFPacketPipe) ReadPacket(buf []byte) (int, error) {
	p.readMu.Lock()
	defer p.readMu.Unlock()
	if cap(p.readFrame) < len(buf)+4 {
		p.readFrame = make([]byte, len(buf)+4)
	}
	frame := p.readFrame[:len(buf)+4]
	for {
		n, err := p.file.Read(frame)
		if n > 4 {
			return copy(buf, frame[4:n]), err
		}
		if err != nil {
			return 0, err
		}
	}
}

func (p *darwinAFPacketPipe) WritePacket(pkt []byte) error {
	if len(pkt) == 0 {
		return nil
	}
	var family uint32
	switch pkt[0] >> 4 {
	case 4:
		family = unix.AF_INET
	case 6:
		family = unix.AF_INET6
	default:
		return nil
	}
	p.writeMu.Lock()
	defer p.writeMu.Unlock()
	if cap(p.writeFrame) < len(pkt)+4 {
		p.writeFrame = make([]byte, len(pkt)+4)
	}
	frame := p.writeFrame[:len(pkt)+4]
	frame[2] = byte(family >> 8)
	frame[3] = byte(family)
	copy(frame[4:], pkt)
	_, err := p.file.Write(frame)
	return err
}

func (p *darwinAFPacketPipe) Close() error {
	err := p.file.Close()
	if errors.Is(err, os.ErrClosed) {
		return nil
	}
	return err
}

func openMobileHostTUNPipe(fd int) (mobilePacketPipe, error) {
	if fd < 0 {
		return nil, errors.New("The system VPN did not supply a TUN descriptor")
	}
	duplicate, err := unix.FcntlInt(uintptr(fd), unix.F_DUPFD_CLOEXEC, 3)
	if err != nil {
		return nil, err
	}
	if err := unix.SetNonblock(duplicate, true); err != nil {
		return nil, errors.Join(err, unix.Close(duplicate))
	}
	return &darwinAFPacketPipe{file: os.NewFile(uintptr(duplicate), "utun")}, nil
}

func openMobileTUN(fd int, options *tun.Options) (tun.Tun, mobilePacketPipe, error) {
	if fd < 0 {
		return nil, nil, errors.New("The system VPN did not supply a TUN descriptor")
	}
	addresses := append(append(options.Inet4Address[:0:0], options.Inet4Address...), options.Inet6Address...)
	interfaces, err := net.Interfaces()
	if err != nil {
		return nil, nil, err
	}
	iface, found, err := findNativeTUNInterface("darwin", "", addresses, interfaces, func(iface net.Interface) ([]net.Addr, error) {
		return iface.Addrs()
	})
	if err != nil {
		return nil, nil, err
	}
	if !found {
		return nil, nil, errors.New("Could not find the configured Packet Tunnel interface")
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
		for _, size := range []int{4 * 1024 * 1024, 512 * 1024} {
			if unix.SetsockoptInt(sockFD, unix.SOL_SOCKET, unix.SO_RCVBUF, size) == nil {
				break
			}
		}
		for _, size := range []int{4 * 1024 * 1024, 512 * 1024} {
			if unix.SetsockoptInt(sockFD, unix.SOL_SOCKET, unix.SO_SNDBUF, size) == nil {
				break
			}
		}
	}
	options.Name = iface.Name
	return &packetFlowTUN{File: os.NewFile(uintptr(singFD), iface.Name), name: iface.Name},
		&darwinAFPacketPipe{file: os.NewFile(uintptr(muxFD), iface.Name+"-mux")},
		nil
}
