//go:build windows

package acktier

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

	"github.com/ackwrap/ackrun/internal/logging"
)

var (
	_ tun.WinTun          = (*sharedTUN)(nil)
	_ client.PacketDevice = (*meshDevice)(nil)
)

// sharedTUN owns the device and reads its receive queue through the sing-box
// stack. AckTier reads its own queue and writes replies to the same device.
type sharedTUN struct {
	tun.WinTun
	options    tun.Options
	manager    *Manager
	addAliases func(meshAddresses) (func() error, error)
	mesh       atomic.Pointer[meshDevice]
	close      sync.Once
	closeErr   error
}

func newMeshDevice(name string, mtu int) *meshDevice {
	return &meshDevice{
		name:     name,
		mtu:      mtu,
		incoming: make(chan []byte, 256),
		closed:   make(chan struct{}),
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
		mesh := s.mesh.Load()
		if mesh == nil {
			return packet, release, nil
		}
		src, dst := packetAddresses(packet)
		if !types.IsOverlayAddr(dst) {
			return packet, release, nil
		}
		mesh.enqueue(packet, src)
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

func (s *sharedTUN) Start() error {
	if err := s.WinTun.Start(); err != nil {
		return err
	}
	if s.manager != nil {
		s.manager.sharedStarted(s)
	}
	return nil
}

func (s *sharedTUN) Close() error {
	s.close.Do(func() {
		if s.manager == nil {
			s.closeErr = s.WinTun.Close()
		} else {
			s.closeErr = s.manager.closeShared(s)
		}
	})
	return s.closeErr
}

type meshAddresses struct {
	ipv4 netip.Prefix
	ipv6 netip.Prefix
}

func (a *meshAddresses) containsLocal(ip netip.Addr) bool {
	return a != nil && ip.IsValid() && (ip == a.ipv4.Addr() || ip == a.ipv6.Addr())
}

type meshDevice struct {
	name      string
	mtu       int
	outputMu  sync.RWMutex
	output    io.Writer
	incoming  chan []byte
	closed    chan struct{}
	close     sync.Once
	addresses atomic.Pointer[meshAddresses]
}

func (d *meshDevice) Name() string { return d.name }
func (d *meshDevice) MTU() int     { return d.mtu }

func (d *meshDevice) Configure(ipv4, ipv6 netip.Prefix, _ []netip.Prefix) error {
	if ipv4.Masked() != types.OverlayIPv4Prefix {
		return errors.New("AckTier assigned an invalid overlay IPv4 address")
	}
	if ipv6.IsValid() && ipv6.Masked() != types.OverlayIPv6Prefix {
		return errors.New("AckTier assigned an invalid overlay IPv6 address")
	}
	next := meshAddresses{ipv4: ipv4, ipv6: ipv6}
	if !d.addresses.CompareAndSwap(nil, &next) && *d.addresses.Load() != next {
		_ = d.Close()
		logging.Error("core.acktier", "AckTier 组网地址已改变，请重新启动组网")
		return errors.New("AckTier assigned a different address to the running TUN")
	}
	return nil
}

func (d *meshDevice) enqueue(packet []byte, source netip.Addr) {
	if !d.addresses.Load().containsLocal(source) || len(d.incoming) == cap(d.incoming) {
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
	_, destination := packetAddresses(packet)
	if !d.addresses.Load().containsLocal(destination) {
		return nil
	}
	d.outputMu.RLock()
	defer d.outputMu.RUnlock()
	select {
	case <-d.closed:
		return io.ErrClosedPipe
	default:
	}
	if d.output == nil {
		return io.ErrClosedPipe
	}
	n, err := d.output.Write(packet)
	if err == nil && n != len(packet) {
		return io.ErrShortWrite
	}
	return err
}

func (d *meshDevice) connect(output io.Writer) error {
	d.outputMu.Lock()
	defer d.outputMu.Unlock()
	select {
	case <-d.closed:
		return io.ErrClosedPipe
	default:
		d.output = output
		return nil
	}
}

func (d *meshDevice) disconnect() {
	d.outputMu.Lock()
	defer d.outputMu.Unlock()
	d.output = nil
}

// AckTier owns only its logical device. Closing it leaves the shared NIC
// available to sing-box.
func (d *meshDevice) Close() error {
	d.close.Do(func() {
		close(d.closed)
		d.disconnect()
	})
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
