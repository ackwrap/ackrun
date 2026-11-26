package sharedtun

import (
	"bytes"
	"errors"
	"io"
	"net/netip"
	"sync"
	"sync/atomic"

	"github.com/ackwrap/acktier/pkg/client"
	"github.com/ackwrap/acktier/pkg/types"
	tun "github.com/sagernet/sing-tun"
)

var (
	_ tun.WinTun          = (*sharedTUN)(nil)
	_ client.PacketDevice = (*meshDevice)(nil)
)

// sharedTUN owns the device and reads its receive queue through the sing-box
// stack. AckTier reads its own queue and writes replies to the same device.
type sharedTUN struct {
	tun.WinTun
	mesh     *meshDevice
	close    sync.Once
	closeErr error
}

func newSharedTUN(device tun.WinTun, name string, mtu int) *sharedTUN {
	return &sharedTUN{
		WinTun: device,
		mesh: &meshDevice{
			name:     name,
			mtu:      mtu,
			output:   device,
			incoming: make(chan []byte, 256),
			closed:   make(chan struct{}),
		},
	}
}

// ReadPacket is the only reader of the shared device. The WinTun release
// callback belongs to the caller on the sing-box path. On the AckTier path we
// copy before returning the buffer to Wintun.
func (s *sharedTUN) ReadPacket() ([]byte, func(), error) {
	for {
		packet, release, err := s.WinTun.ReadPacket()
		if err != nil {
			return nil, nil, err
		}
		src, dst := packetAddresses(packet)
		if !types.IsOverlayAddr(dst) {
			return packet, release, nil
		}
		s.mesh.enqueue(packet, src)
		release()
	}
}

func (s *sharedTUN) Read(buffer []byte) (int, error) {
	packet, release, err := s.ReadPacket()
	if err != nil {
		return 0, err
	}
	defer release()
	if len(packet) > len(buffer) {
		return 0, io.ErrShortBuffer
	}
	return copy(buffer, packet), nil
}

func (s *sharedTUN) Close() error {
	s.close.Do(func() {
		_ = s.mesh.Close()
		s.closeErr = s.WinTun.Close()
	})
	return s.closeErr
}

// The experiment routes peer IPs. The eventual Windows owner will use these
// assigned addresses when configuring the shared interface.
type meshAddresses struct {
	ipv4 netip.Addr
	ipv6 netip.Addr
}

type meshDevice struct {
	name      string
	mtu       int
	output    io.Writer
	incoming  chan []byte
	closed    chan struct{}
	close     sync.Once
	addresses atomic.Pointer[meshAddresses]
}

func (d *meshDevice) Name() string { return d.name }
func (d *meshDevice) MTU() int     { return d.mtu }

func (d *meshDevice) Configure(ipv4, ipv6 netip.Prefix, _ []netip.Prefix) error {
	if !ipv4.Addr().Is4() || !types.IsOverlayAddr(ipv4.Addr()) {
		return errors.New("AckTier assigned an invalid overlay IPv4 address")
	}
	if ipv6.IsValid() && (!ipv6.Addr().Is6() || !types.IsOverlayAddr(ipv6.Addr())) {
		return errors.New("AckTier assigned an invalid overlay IPv6 address")
	}
	d.addresses.Store(&meshAddresses{ipv4: ipv4.Addr(), ipv6: ipv6.Addr()})
	return nil
}

func (d *meshDevice) enqueue(packet []byte, source netip.Addr) {
	addresses := d.addresses.Load()
	if addresses == nil || !source.IsValid() || (source != addresses.ipv4 && source != addresses.ipv6) {
		return
	}
	select {
	case <-d.closed:
		return
	default:
	}
	select {
	case <-d.closed:
	case d.incoming <- bytes.Clone(packet):
	default:
		// A slow mesh consumer must not block the sing-box reader.
	}
}

func (d *meshDevice) ReadPacket(buffer []byte) (int, error) {
	select {
	case <-d.closed:
		return 0, io.EOF
	default:
	}
	select {
	case <-d.closed:
		return 0, io.EOF
	case packet := <-d.incoming:
		if len(packet) > len(buffer) {
			return 0, io.ErrShortBuffer
		}
		return copy(buffer, packet), nil
	}
}

func (d *meshDevice) WritePacket(packet []byte) error {
	select {
	case <-d.closed:
		return io.ErrClosedPipe
	default:
	}
	n, err := d.output.Write(packet)
	if err == nil && n != len(packet) {
		return io.ErrShortWrite
	}
	return err
}

// AckTier owns only its logical device. Closing it leaves the shared NIC
// available to sing-box.
func (d *meshDevice) Close() error {
	d.close.Do(func() { close(d.closed) })
	return nil
}

func packetAddresses(packet []byte) (netip.Addr, netip.Addr) {
	if len(packet) > 0 {
		switch packet[0] >> 4 {
		case 4:
			if len(packet) >= 20 {
				return netip.AddrFrom4([4]byte(packet[12:16])), netip.AddrFrom4([4]byte(packet[16:20]))
			}
		case 6:
			if len(packet) >= 40 {
				return netip.AddrFrom16([16]byte(packet[8:24])), netip.AddrFrom16([16]byte(packet[24:40]))
			}
		}
	}
	return netip.Addr{}, netip.Addr{}
}
