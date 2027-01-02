package service

import (
	"bytes"
	"errors"
	"io"
	"net/netip"
	"os"
	"slices"
	"sync"
	"sync/atomic"

	"github.com/ackwrap/acktier/pkg/client"
	tun "github.com/sagernet/sing-tun"
	"go4.org/netipx"

	"github.com/ackwrap/ackrun/internal/acktier"
)

const (
	mobileAckTierDeviceMTU = 9000
	mobileAckTierSplitMTU  = 1280
	mobileAckTierQueueSize = 512
	mobileMaxPacketSize    = 65535
)

type mobilePacketPipe interface {
	ReadPacket(buf []byte) (int, error)
	WritePacket(pkt []byte) error
	Close() error
}

// mobilePacketTunnelHost may be implemented by MobileVPN test doubles on any OS
// to exercise L3 packet multiplexing without platform kernel TUN descriptors.
type mobilePacketTunnelHost interface {
	OpenPacketPipe(fd int) (mobilePacketPipe, error)
}

// The VPN host owns the real TUN. The core exchanges IP packets with the
// mux over a datagram socket, which cannot handle TUN device ioctls.
type packetFlowTUN struct {
	*os.File
	mtu uint32
}

func newPacketFlowTUN(fd int, options *tun.Options) *packetFlowTUN {
	return &packetFlowTUN{File: os.NewFile(uintptr(fd), options.Name), mtu: options.MTU}
}

func (device *packetFlowTUN) Name() (string, error) { return device.File.Name(), nil }
func (*packetFlowTUN) Start() error                 { return nil }
func (*packetFlowTUN) UpdateRouteOptions(tun.Options) error {
	return errors.ErrUnsupported
}

type osFilePacketPipe struct {
	file *os.File
}

func (p *osFilePacketPipe) ReadPacket(buf []byte) (int, error) {
	return p.file.Read(buf)
}

func (p *osFilePacketPipe) WritePacket(pkt []byte) error {
	_, err := p.file.Write(pkt)
	return err
}

func (p *osFilePacketPipe) Close() error {
	err := p.file.Close()
	if errors.Is(err, os.ErrClosed) {
		return nil
	}
	return err
}

type mobileHostEpoch struct {
	pipe   mobilePacketPipe
	closed atomic.Bool
}

func (e *mobileHostEpoch) close() error {
	if e == nil || !e.closed.CompareAndSwap(false, true) || e.pipe == nil {
		return nil
	}
	return e.pipe.Close()
}

type mobileMuxSnapshot struct {
	singboxActive     bool
	singboxPipe       mobilePacketPipe
	acktierDev        *mobileAckTierDevice
	acktierConfigured bool
	selfIPv4          netip.Addr
	selfIPv6          netip.Addr
	acktierRoutes     []netip.Prefix
}

func (snap *mobileMuxSnapshot) matchesAckTier(dst netip.Addr) bool {
	if snap == nil || snap.acktierDev == nil || !snap.acktierConfigured || !dst.IsValid() {
		return false
	}
	dst = dst.Unmap()
	if snap.selfIPv4.IsValid() && dst == snap.selfIPv4 {
		return true
	}
	if snap.selfIPv6.IsValid() && dst == snap.selfIPv6 {
		return true
	}
	for _, prefix := range snap.acktierRoutes {
		if prefix.Contains(dst) {
			return true
		}
	}
	return false
}

type mobileAckTierDevice struct {
	session   *mobileVPNSession
	rx        chan []byte
	closed    atomic.Bool
	closedCh  chan struct{}
	closeOnce sync.Once
}

func (d *mobileAckTierDevice) Name() string { return acktier.InterfaceName }
func (d *mobileAckTierDevice) MTU() int     { return mobileAckTierDeviceMTU }

func (d *mobileAckTierDevice) Configure(ipv4 netip.Prefix, ipv6 netip.Prefix, routes []netip.Prefix) error {
	if d.closed.Load() {
		return io.ErrClosedPipe
	}
	return d.session.configureAckTierDevice(d, ipv4, ipv6, routes)
}

func (d *mobileAckTierDevice) ReadPacket(buf []byte) (int, error) {
	select {
	case <-d.closedCh:
		return 0, io.EOF
	default:
	}
	select {
	case <-d.closedCh:
		return 0, io.EOF
	case pkt := <-d.rx:
		return copy(buf, pkt), nil
	}
}

func (d *mobileAckTierDevice) WritePacket(pkt []byte) error {
	if d.closed.Load() {
		return io.EOF
	}
	if len(pkt) == 0 {
		return nil
	}
	return d.session.writeToHost(pkt)
}

func (d *mobileAckTierDevice) Close() error {
	d.markClosed()
	return d.session.detachAckTierDevice(d)
}

func (d *mobileAckTierDevice) markClosed() {
	d.closeOnce.Do(func() {
		d.closed.Store(true)
		close(d.closedCh)
	})
}

func (d *mobileAckTierDevice) deliver(pkt []byte) {
	if d.closed.Load() || len(pkt) == 0 {
		return
	}
	cloned := bytes.Clone(pkt)
	select {
	case <-d.closedCh:
	case d.rx <- cloned:
	default:
	}
}

func (s *mobileVPNSession) newAckTierPacketDevice() (client.PacketDevice, error) {
	if s == nil || s.host == nil {
		return nil, errNativeMobileVPNRequired
	}
	s.tunnelMu.Lock()
	defer s.tunnelMu.Unlock()
	if s.acktierDev != nil {
		s.acktierDev.markClosed()
	}
	dev := &mobileAckTierDevice{
		session:  s,
		rx:       make(chan []byte, mobileAckTierQueueSize),
		closedCh: make(chan struct{}),
	}
	s.acktierDev = dev
	s.acktierIPv4 = netip.Prefix{}
	s.acktierIPv6 = netip.Prefix{}
	s.acktierRoutes = nil
	s.publishMuxSnapshotLocked()
	return dev, nil
}

func normalizeAckTierHostIPv4(p netip.Prefix) netip.Prefix {
	if !p.IsValid() {
		return netip.Prefix{}
	}
	addr := p.Addr().Unmap()
	if !addr.Is4() {
		return netip.Prefix{}
	}
	return netip.PrefixFrom(addr, 32)
}

func normalizeAckTierHostIPv6(p netip.Prefix) netip.Prefix {
	if !p.IsValid() {
		return netip.Prefix{}
	}
	addr := p.Addr()
	if !addr.Is6() || addr.Is4In6() {
		return netip.Prefix{}
	}
	return netip.PrefixFrom(addr, 128)
}

func normalizeAckTierRoutes(routes []netip.Prefix) []netip.Prefix {
	if len(routes) == 0 {
		return nil
	}
	out := make([]netip.Prefix, 0, len(routes))
	for _, r := range routes {
		if !r.IsValid() || r.Bits() <= 0 {
			continue
		}
		addr := r.Addr().Unmap()
		bits := r.Bits()
		if addr.Is4() && r.Addr().Is4In6() {
			if bits >= 96 {
				bits -= 96
			} else {
				continue
			}
			if bits <= 0 {
				continue
			}
		}
		masked := netip.PrefixFrom(addr, bits).Masked()
		if !slices.Contains(out, masked) {
			out = append(out, masked)
		}
	}
	return out
}

func (s *mobileVPNSession) configureAckTierDevice(dev *mobileAckTierDevice, ipv4, ipv6 netip.Prefix, routes []netip.Prefix) error {
	s.tunnelMu.Lock()
	defer s.tunnelMu.Unlock()
	if s.acktierDev != dev {
		return io.ErrClosedPipe
	}
	normV4 := normalizeAckTierHostIPv4(ipv4)
	normV6 := normalizeAckTierHostIPv6(ipv6)
	var normRoutes []netip.Prefix
	if normV4.IsValid() || normV6.IsValid() {
		normRoutes = normalizeAckTierRoutes(routes)
	}
	prevV4, prevV6, prevRoutes := s.acktierIPv4, s.acktierIPv6, s.acktierRoutes
	s.acktierIPv4 = normV4
	s.acktierIPv6 = normV6
	s.acktierRoutes = normRoutes
	if _, err := s.reconcileTunnelLocked(false); err != nil {
		s.acktierIPv4, s.acktierIPv6, s.acktierRoutes = prevV4, prevV6, prevRoutes
		s.publishMuxSnapshotLocked()
		return err
	}
	return nil
}

func (s *mobileVPNSession) detachAckTierDevice(dev *mobileAckTierDevice) error {
	s.tunnelMu.Lock()
	defer s.tunnelMu.Unlock()
	if s.acktierDev != dev {
		return nil
	}
	s.acktierDev = nil
	s.acktierIPv4 = netip.Prefix{}
	s.acktierIPv6 = netip.Prefix{}
	s.acktierRoutes = nil
	if !s.singboxActive && s.retaining.Load() {
		s.publishMuxSnapshotLocked()
		return nil
	}
	_, err := s.reconcileTunnelLocked(false)
	return err
}

func (s *mobileVPNSession) acktierConfiguredLocked() bool {
	return s.acktierDev != nil && (s.acktierIPv4.IsValid() || s.acktierIPv6.IsValid())
}

func (s *mobileVPNSession) synthesizeTunnelSettingsLocked() (MobileTunnelSettings, bool) {
	ackActive := s.acktierConfiguredLocked()
	switch {
	case !s.singboxActive && !ackActive:
		return MobileTunnelSettings{}, false
	case s.singboxActive && !ackActive:
		return cloneTunnelSettings(s.singboxSettings), true
	case s.singboxActive && ackActive:
		merged := cloneTunnelSettings(s.singboxSettings)
		merged.SplitOnly = false
		for _, hostPrefix := range []netip.Prefix{s.acktierIPv4, s.acktierIPv6} {
			if hostPrefix.IsValid() && !slices.Contains(merged.Addresses, hostPrefix) {
				merged.Addresses = append(merged.Addresses, hostPrefix)
			}
		}
		for _, route := range s.acktierRoutes {
			if route.IsValid() && route.Bits() > 0 && !slices.Contains(merged.Routes, route) {
				merged.Routes = append(merged.Routes, route)
			}
		}
		for _, hostPrefix := range []netip.Prefix{s.acktierIPv4, s.acktierIPv6} {
			if hostPrefix.IsValid() && !slices.Contains(merged.Routes, hostPrefix) {
				merged.Routes = append(merged.Routes, hostPrefix)
			}
		}
		return merged, true
	default: // ONLY AckTier active
		var addrs []netip.Prefix
		for _, hostPrefix := range []netip.Prefix{s.acktierIPv4, s.acktierIPv6} {
			if hostPrefix.IsValid() {
				addrs = append(addrs, hostPrefix)
			}
		}
		routes := slices.Clone(s.acktierRoutes)
		if len(routes) == 0 {
			routes = slices.Clone(addrs)
		}
		return MobileTunnelSettings{
			Addresses: addrs,
			Routes:    routes,
			DNS:       nil,
			MTU:       mobileAckTierSplitMTU,
			SplitOnly: true,
		}, true
	}
}

func cloneTunnelSettings(in MobileTunnelSettings) MobileTunnelSettings {
	return MobileTunnelSettings{
		Addresses:       slices.Clone(in.Addresses),
		Routes:          slices.Clone(in.Routes),
		ExcludeRoutes:   slices.Clone(in.ExcludeRoutes),
		DNS:             slices.Clone(in.DNS),
		MTU:             in.MTU,
		IncludePackages: slices.Clone(in.IncludePackages),
		ExcludePackages: slices.Clone(in.ExcludePackages),
		SplitOnly:       in.SplitOnly,
	}
}

func tunnelSettingsEqual(a, b MobileTunnelSettings) bool {
	return a.MTU == b.MTU &&
		a.SplitOnly == b.SplitOnly &&
		slices.Equal(a.Addresses, b.Addresses) &&
		slices.Equal(a.Routes, b.Routes) &&
		slices.Equal(a.ExcludeRoutes, b.ExcludeRoutes) &&
		slices.Equal(a.DNS, b.DNS) &&
		slices.Equal(a.IncludePackages, b.IncludePackages) &&
		slices.Equal(a.ExcludePackages, b.ExcludePackages)
}

func (s *mobileVPNSession) publishMuxSnapshotLocked() {
	ackConfigured := s.acktierConfiguredLocked()
	snap := &mobileMuxSnapshot{
		singboxActive:     s.singboxActive,
		singboxPipe:       s.singboxPipe,
		acktierDev:        s.acktierDev,
		acktierConfigured: ackConfigured,
	}
	if ackConfigured {
		if s.acktierIPv4.IsValid() {
			snap.selfIPv4 = s.acktierIPv4.Addr()
		}
		if s.acktierIPv6.IsValid() {
			snap.selfIPv6 = s.acktierIPv6.Addr()
		}
		snap.acktierRoutes = slices.Clone(s.acktierRoutes)
	}
	s.muxState.Store(snap)
}

func (s *mobileVPNSession) openHostPipeLocked(fd int) (mobilePacketPipe, error) {
	if packetHost, ok := s.host.(mobilePacketTunnelHost); ok {
		return packetHost.OpenPacketPipe(fd)
	}
	return openMobileHostTUNPipe(fd)
}

func (s *mobileVPNSession) replaceHostPipeLocked(pipe mobilePacketPipe) {
	var next *mobileHostEpoch
	if pipe != nil {
		next = &mobileHostEpoch{pipe: pipe}
	}
	prev := s.hostConn.Swap(next)
	if prev != nil {
		_ = prev.close()
	}
	if next != nil {
		go s.hostReadLoop(next)
	}
}

func (s *mobileVPNSession) closeHostTunnelLocked() error {
	s.replaceHostPipeLocked(nil)
	s.lastHostFD = -1
	s.activeSettings = MobileTunnelSettings{}
	s.hasActiveSettings = false
	s.publishMuxSnapshotLocked()
	if !s.open.Swap(false) {
		return nil
	}
	s.dnsServers.Store(nil)
	return s.host.Close()
}

func (s *mobileVPNSession) reconcileTunnelLocked(forceOpen bool) (int, error) {
	desired, active := s.synthesizeTunnelSettingsLocked()
	if !active {
		return -1, s.closeHostTunnelLocked()
	}
	if len(desired.ExcludeRoutes) > 0 && s.acktierConfiguredLocked() {
		// A mesh subnet can be inside a proxy bypass range. Keep the
		// remainder excluded, and restore the original exclusions on detach.
		var excluded netipx.IPSetBuilder
		for _, prefix := range desired.ExcludeRoutes {
			excluded.AddPrefix(prefix)
		}
		for _, prefix := range s.acktierRoutes {
			excluded.RemovePrefix(prefix)
		}
		for _, host := range []netip.Prefix{s.acktierIPv4, s.acktierIPv6} {
			if host.IsValid() {
				excluded.RemovePrefix(host)
			}
		}
		remainder, err := excluded.IPSet()
		if err != nil {
			return -1, err
		}
		desired.ExcludeRoutes = remainder.Prefixes()
	}

	if !forceOpen && s.open.Load() && s.hasActiveSettings && tunnelSettingsEqual(desired, s.activeSettings) {
		s.publishMuxSnapshotLocked()
		return s.lastHostFD, nil
	}

	fd, err := s.host.Open(desired)
	if err != nil {
		return -1, err
	}
	s.open.Store(true)
	needNewPipe := s.hostConn.Load() == nil || fd != s.lastHostFD || !s.hasActiveSettings || !tunnelSettingsEqual(desired, s.activeSettings)
	if needNewPipe {
		pipe, err := s.openHostPipeLocked(fd)
		if err != nil {
			// Open may already have replaced the OS tunnel. Restore the
			// previous consumer's settings before the caller rolls back.
			if s.hasActiveSettings {
				restored, restoreErr := s.host.Open(cloneTunnelSettings(s.activeSettings))
				if restoreErr == nil {
					var old mobilePacketPipe
					old, restoreErr = s.openHostPipeLocked(restored)
					if restoreErr == nil {
						s.lastHostFD = restored
						s.replaceHostPipeLocked(old)
						return -1, err
					}
				}
				err = errors.Join(err, restoreErr)
			}
			return -1, errors.Join(err, s.closeHostTunnelLocked())
		}
		s.replaceHostPipeLocked(pipe)
	}
	s.lastHostFD = fd
	s.activeSettings = cloneTunnelSettings(desired)
	s.hasActiveSettings = true
	s.publishMuxSnapshotLocked()
	return fd, nil
}

func (s *mobileVPNSession) hostReadLoop(epoch *mobileHostEpoch) {
	buf := make([]byte, mobileMaxPacketSize)
	for !epoch.closed.Load() {
		n, err := epoch.pipe.ReadPacket(buf)
		if n > 0 {
			s.routeInboundPacket(buf[:n])
		}
		if err != nil {
			return
		}
	}
}

func (s *mobileVPNSession) singboxReadLoop(pipe mobilePacketPipe) {
	buf := make([]byte, mobileMaxPacketSize)
	for {
		n, err := pipe.ReadPacket(buf)
		if n > 0 {
			_ = s.writeToHost(buf[:n])
		}
		if err != nil {
			return
		}
	}
}

func (s *mobileVPNSession) writeToHost(pkt []byte) error {
	epoch := s.hostConn.Load()
	if epoch == nil || epoch.closed.Load() || epoch.pipe == nil {
		return io.ErrClosedPipe
	}
	return epoch.pipe.WritePacket(pkt)
}

func (s *mobileVPNSession) routeInboundPacket(pkt []byte) {
	dst, ok := extractPacketDstIP(pkt)
	if !ok {
		return
	}
	snap := s.muxState.Load()
	if snap == nil {
		return
	}
	if snap.acktierDev != nil && snap.acktierConfigured {
		if !snap.singboxActive || snap.matchesAckTier(dst) {
			snap.acktierDev.deliver(pkt)
			return
		}
	}
	if snap.singboxActive && snap.singboxPipe != nil {
		_ = snap.singboxPipe.WritePacket(pkt)
	}
}

func extractPacketDstIP(pkt []byte) (netip.Addr, bool) {
	if len(pkt) < 20 {
		return netip.Addr{}, false
	}
	switch pkt[0] >> 4 {
	case 4:
		ihl := int(pkt[0]&0x0f) * 4
		if ihl < 20 || len(pkt) < ihl {
			return netip.Addr{}, false
		}
		return netip.AddrFrom4([4]byte(pkt[16:20])), true
	case 6:
		if len(pkt) < 40 {
			return netip.Addr{}, false
		}
		return netip.AddrFrom16([16]byte(pkt[24:40])), true
	default:
		return netip.Addr{}, false
	}
}

type inMemoryPacketQueue struct {
	ch        chan []byte
	closed    atomic.Bool
	closedCh  chan struct{}
	closeOnce sync.Once
}

func newInMemoryPacketQueue(size int) *inMemoryPacketQueue {
	return &inMemoryPacketQueue{
		ch:       make(chan []byte, size),
		closedCh: make(chan struct{}),
	}
}

func (q *inMemoryPacketQueue) write(pkt []byte) error {
	if q.closed.Load() {
		return os.ErrClosed
	}
	cloned := bytes.Clone(pkt)
	select {
	case <-q.closedCh:
		return os.ErrClosed
	case q.ch <- cloned:
		return nil
	}
}

func (q *inMemoryPacketQueue) read(buf []byte) (int, error) {
	select {
	case <-q.closedCh:
		return 0, io.EOF
	default:
	}
	select {
	case <-q.closedCh:
		return 0, io.EOF
	case pkt := <-q.ch:
		return copy(buf, pkt), nil
	}
}

func (q *inMemoryPacketQueue) close() {
	q.closeOnce.Do(func() {
		q.closed.Store(true)
		close(q.closedCh)
	})
}

type inMemorySingboxTUN struct {
	name string
	rx   *inMemoryPacketQueue
	tx   *inMemoryPacketQueue
}

func (t *inMemorySingboxTUN) Read(p []byte) (int, error)  { return t.rx.read(p) }
func (t *inMemorySingboxTUN) Write(p []byte) (int, error) { return len(p), t.tx.write(p) }
func (t *inMemorySingboxTUN) Name() (string, error)       { return t.name, nil }
func (t *inMemorySingboxTUN) Start() error                { return nil }
func (t *inMemorySingboxTUN) UpdateRouteOptions(tun.Options) error {
	return nil
}
func (t *inMemorySingboxTUN) Close() error {
	t.rx.close()
	t.tx.close()
	return nil
}

type inMemoryMuxSingboxPipe struct {
	toSingbox   *inMemoryPacketQueue
	fromSingbox *inMemoryPacketQueue
}

func (p *inMemoryMuxSingboxPipe) ReadPacket(buf []byte) (int, error) {
	return p.fromSingbox.read(buf)
}

func (p *inMemoryMuxSingboxPipe) WritePacket(pkt []byte) error {
	return p.toSingbox.write(pkt)
}

func (p *inMemoryMuxSingboxPipe) Close() error {
	p.toSingbox.close()
	p.fromSingbox.close()
	return nil
}

func newInMemorySingboxTUN(name string) (tun.Tun, mobilePacketPipe) {
	if name == "" {
		name = "tun0"
	}
	toSing := newInMemoryPacketQueue(mobileAckTierQueueSize)
	fromSing := newInMemoryPacketQueue(mobileAckTierQueueSize)
	return &inMemorySingboxTUN{name: name, rx: toSing, tx: fromSing},
		&inMemoryMuxSingboxPipe{toSingbox: toSing, fromSingbox: fromSing}
}
