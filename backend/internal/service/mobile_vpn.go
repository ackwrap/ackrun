package service

import (
	"context"
	"errors"
	"fmt"
	"net/netip"
	"runtime"
	"strings"
	"sync"
	"sync/atomic"

	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/option"
	tun "github.com/sagernet/sing-tun"
	"github.com/sagernet/sing/common/logger"
)

var (
	openMobileTUNDevice    func(int, *tun.Options) (tun.Tun, error)
	activeMobileVPNSession atomic.Pointer[mobileVPNSession]
)

type mobileVPNSession struct {
	host              MobileVPN
	tunnelMu          sync.Mutex
	open              atomic.Bool
	retaining         atomic.Bool
	dnsServers        atomic.Pointer[[]string]
	networkMonitors   sync.Map // *mobileNetworkMonitor -> struct{}, including temporary probes
	singboxActive     bool
	singboxSettings   MobileTunnelSettings
	singboxPipe       mobilePacketPipe
	acktierDev        *mobileAckTierDevice
	acktierIPv4       netip.Prefix
	acktierIPv6       netip.Prefix
	acktierRoutes     []netip.Prefix
	lastHostFD        int
	activeSettings    MobileTunnelSettings
	hasActiveSettings bool
	hostConn          atomic.Pointer[mobileHostEpoch]
	muxState          atomic.Pointer[mobileMuxSnapshot]
}

func newMobileVPNSession(host MobileVPN) *mobileVPNSession {
	if host == nil {
		return nil
	}
	return &mobileVPNSession{host: host, lastHostFD: -1}
}

func setActiveMobileVPNSession(session *mobileVPNSession) {
	activeMobileVPNSession.Store(session)
}

func clearActiveMobileVPNSession(session *mobileVPNSession) {
	if session == nil {
		return
	}
	activeMobileVPNSession.CompareAndSwap(session, nil)
}

func protectMobileControlSocket(fd int) error {
	session := activeMobileVPNSession.Load()
	if session == nil || !session.open.Load() {
		return nil
	}
	return session.host.Protect(fd)
}

func activeMobileDNSServers() []string {
	session := activeMobileVPNSession.Load()
	if session == nil {
		return nil
	}
	return session.upstreamDNSServers()
}

var ErrVPNNoTunnel = errors.New("proxy started without a system VPN tunnel")

// CheckMobileProxyTunnel distinguishes an active proxy from AckTier-only routes.
// A backend without a native VPN host does not own a system tunnel.
func (svc *SingboxService) CheckMobileProxyTunnel() error {
	s := svc.mobileSession
	if s == nil {
		return nil
	}
	s.tunnelMu.Lock()
	defer s.tunnelMu.Unlock()
	if !s.singboxActive || !s.open.Load() || !s.hasActiveSettings || s.activeSettings.SplitOnly {
		return ErrVPNNoTunnel
	}
	return nil
}

func (s *mobileVPNSession) openTunnel(settings MobileTunnelSettings) (int, error) {
	s.tunnelMu.Lock()
	defer s.tunnelMu.Unlock()
	prevActive, prevSettings := s.singboxActive, s.singboxSettings
	s.singboxActive = true
	s.singboxSettings = cloneTunnelSettings(settings)
	fd, err := s.reconcileTunnelLocked(true)
	if err != nil {
		s.singboxActive, s.singboxSettings = prevActive, prevSettings
		s.publishMuxSnapshotLocked()
		return 0, err
	}
	return fd, nil
}

func (s *mobileVPNSession) openSingboxInterface(settings MobileTunnelSettings, options *tun.Options) (tun.Tun, error) {
	s.tunnelMu.Lock()
	defer s.tunnelMu.Unlock()
	if s.singboxPipe != nil {
		_ = s.singboxPipe.Close()
		s.singboxPipe = nil
	}
	s.singboxActive = true
	s.singboxSettings = cloneTunnelSettings(settings)
	fd, err := s.reconcileTunnelLocked(true)
	if err != nil {
		s.singboxActive = false
		s.singboxSettings = MobileTunnelSettings{}
		s.publishMuxSnapshotLocked()
		return nil, err
	}
	var (
		device tun.Tun
		pipe   mobilePacketPipe
	)
	_, isPacketHost := s.host.(mobilePacketTunnelHost)
	switch {
	case openMobileTUNDevice != nil:
		device, err = openMobileTUNDevice(fd, options)
	case isPacketHost:
		device, pipe = newInMemorySingboxTUN(options.Name)
	default:
		device, pipe, err = openMobileTUN(fd, options)
	}
	if err != nil {
		s.singboxActive = false
		s.singboxSettings = MobileTunnelSettings{}
		var closeErr error
		if !s.retaining.Load() {
			_, closeErr = s.reconcileTunnelLocked(false)
		} else {
			s.publishMuxSnapshotLocked()
		}
		return nil, errors.Join(fmt.Errorf("open system VPN device: %w", err), closeErr)
	}
	s.singboxPipe = pipe
	s.publishMuxSnapshotLocked()
	if pipe != nil {
		go s.singboxReadLoop(pipe)
	}
	return device, nil
}

func (s *mobileVPNSession) closeTunnel(force bool) error {
	s.tunnelMu.Lock()
	defer s.tunnelMu.Unlock()
	if s.singboxPipe != nil {
		_ = s.singboxPipe.Close()
		s.singboxPipe = nil
	}
	s.singboxActive = false
	// A retained tunnel may be reused before the next monitor has a link.
	s.dnsServers.Store(nil)
	if !force && s.retaining.Load() {
		s.publishMuxSnapshotLocked()
		return nil
	}
	s.singboxSettings = MobileTunnelSettings{}
	_, err := s.reconcileTunnelLocked(false)
	return err
}

func (s *mobileVPNSession) storeNetworksDNS(networks []MobileNetwork) {
	servers := extractMobileDNSServers(networks)
	s.dnsServers.Store(&servers)
}

func (s *mobileVPNSession) upstreamDNSServers() []string {
	// AckTier can keep the VPN open after sing-box stops refreshing DNS.
	// In split-only mode read the physical network directly from the host.
	state := s.muxState.Load()
	open := s.open.Load()
	if open && state != nil && state.singboxActive {
		if cached := s.dnsServers.Load(); cached != nil && len(*cached) > 0 {
			return append([]string(nil), (*cached)...)
		}
	}
	source, ok := s.host.(mobileNetworkSource)
	if !ok {
		return nil
	}
	networks, err := source.MobileNetworks()
	if err != nil || len(networks) == 0 {
		return nil
	}
	if open && state != nil && state.acktierConfigured && !state.singboxActive {
		// Android orders physical links by preference. Don't round-robin
		// queries onto the previous network while it is still connected.
		for i, network := range networks {
			if !pendingMobileNetwork(network) {
				return extractMobileDNSServers(networks[i : i+1])
			}
		}
		return nil
	}
	return extractMobileDNSServers(networks)
}

func extractMobileDNSServers(networks []MobileNetwork) []string {
	seen := make(map[netip.Addr]struct{})
	var servers []string
	for _, network := range networks {
		for _, raw := range network.DNS {
			addr, err := netip.ParseAddr(strings.TrimSpace(raw))
			if err != nil {
				continue
			}
			addr = addr.Unmap()
			if !addr.IsValid() || addr.IsLoopback() || addr.IsUnspecified() {
				continue
			}
			if _, ok := seen[addr]; ok {
				continue
			}
			seen[addr] = struct{}{}
			servers = append(servers, addr.String())
		}
	}
	return servers
}

// MobileVPN owns the system VPN session. Open returns a borrowed descriptor;
// the core duplicates it before use. Close releases the host's tunnel.
type MobileVPN interface {
	Open(MobileTunnelSettings) (int, error)
	Protect(int) error
	Close() error
}

type MobileTunnelSettings struct {
	Addresses       []netip.Prefix `json:"addresses"`
	Routes          []netip.Prefix `json:"routes"`
	ExcludeRoutes   []netip.Prefix `json:"exclude_routes,omitempty"`
	DNS             []netip.Addr   `json:"dns,omitempty"`
	MTU             uint32         `json:"mtu"`
	IncludePackages []string       `json:"include_packages,omitempty"`
	ExcludePackages []string       `json:"exclude_packages,omitempty"`
	SplitOnly       bool           `json:"split_only,omitempty"`
}

func mobileOS() bool { return runtime.GOOS == "android" || runtime.GOOS == "ios" }

func validateMobileTunnel(inbounds []option.Inbound) error {
	count := 0
	for _, entry := range inbounds {
		inbound, ok := entry.Options.(*option.TunInboundOptions)
		if !ok {
			continue
		}
		count++
		if count > 1 {
			return errors.New("The system VPN supports one TUN inbound")
		}
		if !inbound.AutoRoute || len(inbound.Address) == 0 {
			return errors.New("The system VPN requires TUN addresses and auto_route")
		}
		if inbound.AutoRedirect || inbound.StrictRoute || inbound.NetNs != "" || inbound.Platform != nil ||
			len(inbound.IncludeUID)+len(inbound.ExcludeUID)+len(inbound.IncludeUIDRange)+len(inbound.ExcludeUIDRange)+
				len(inbound.IncludeAndroidUser)+len(inbound.IncludeInterface)+len(inbound.ExcludeInterface)+
				len(inbound.IncludeMACAddress)+len(inbound.ExcludeMACAddress) > 0 {
			return errors.New("This TUN configuration requires features unavailable in the mobile VPN")
		}
		if runtime.GOOS == "ios" && len(inbound.IncludePackage)+len(inbound.ExcludePackage) > 0 {
			return errors.New("Android package filters are unavailable on iOS")
		}
		if runtime.GOOS == "ios" && inbound.Stack != "" && inbound.Stack != "system" {
			return errors.New("iOS Packet Tunnel requires the system stack")
		}
	}
	return nil
}

func mobileTunnelSettings(options *tun.Options, packetTunnel bool) (MobileTunnelSettings, error) {
	routes, err := options.BuildAutoRouteRanges(true)
	if err != nil {
		return MobileTunnelSettings{}, err
	}
	if len(routes) == 0 {
		return MobileTunnelSettings{}, errors.New("The system VPN has no routes")
	}
	settings := MobileTunnelSettings{
		Addresses:       append(append([]netip.Prefix(nil), options.Inet4Address...), options.Inet6Address...),
		Routes:          routes,
		MTU:             options.MTU,
		IncludePackages: options.IncludePackage,
		ExcludePackages: options.ExcludePackage,
	}
	if packetTunnel {
		// As in sing-box for Apple, pass the original route lists to
		// NetworkExtension. Subtracting exclusions from /0 here would turn
		// the default route into a set of higher-priority specific routes.
		settings.Routes = nil
		addFamily := func(addresses, included, excluded []netip.Prefix, zero netip.Addr) {
			if len(addresses) == 0 {
				return
			}
			if options.AutoRoute && len(included) == 0 {
				settings.Routes = append(settings.Routes, netip.PrefixFrom(zero, 0))
			} else {
				settings.Routes = append(settings.Routes, included...)
			}
			settings.ExcludeRoutes = append(settings.ExcludeRoutes, excluded...)
		}
		addFamily(options.Inet4Address, options.Inet4RouteAddress, options.Inet4RouteExcludeAddress, netip.IPv4Unspecified())
		addFamily(options.Inet6Address, options.Inet6RouteAddress, options.Inet6RouteExcludeAddress, netip.IPv6Unspecified())
	}
	if options.DNSModeOrDefault() != tun.DNSModeDisabled {
		settings.DNS, err = options.DNSServerAddress()
	}
	return settings, err
}

type mobilePlatform struct {
	host      MobileVPN
	session   *mobileVPNSession
	active    atomic.Bool
	addresses atomic.Pointer[[]netip.Addr]
	network   adapter.NetworkManager
	monitor   *mobileNetworkMonitor
	needsIPv6 atomic.Bool
}

func newMobilePlatform(host MobileVPN, session *mobileVPNSession) *mobilePlatform {
	if host == nil && session != nil {
		host = session.host
	}
	if session == nil && host != nil {
		session = newMobileVPNSession(host)
	}
	return &mobilePlatform{host: host, session: session}
}

func (platform *mobilePlatform) vpnEnabled() bool {
	if platform.active.Load() {
		return true
	}
	return platform.session != nil && platform.session.open.Load()
}

func (platform *mobilePlatform) OpenInterface(options *tun.Options, _ option.TunPlatformOptions) (tun.Tun, error) {
	if platform.host == nil || platform.session == nil {
		return nil, errNativeMobileVPNRequired
	}
	settings, err := mobileTunnelSettings(options, platform.hasPacketTunnelPath())
	if err != nil {
		return nil, err
	}
	device, err := platform.session.openSingboxInterface(settings, options)
	if err != nil {
		return nil, err
	}
	platform.active.Store(true)
	addresses := make([]netip.Addr, 0, len(settings.Addresses))
	for _, prefix := range settings.Addresses {
		addresses = append(addresses, prefix.Addr())
	}
	platform.addresses.Store(&addresses)
	if options.InterfaceMonitor != nil {
		options.InterfaceMonitor.RegisterMyInterface(options.Name)
	}
	return device, nil
}

func (platform *mobilePlatform) closeTunnel() error {
	if platform.active.Swap(false) {
		if platform.session != nil {
			return platform.session.closeTunnel(false)
		}
		return platform.host.Close()
	}
	return nil
}

func (platform *mobilePlatform) UsePlatformAutoDetectInterfaceControl() bool {
	return platform.host != nil && runtime.GOOS == "android"
}

func (platform *mobilePlatform) AutoDetectInterfaceControl(fd int) error {
	if !platform.vpnEnabled() {
		return nil
	}
	return platform.host.Protect(fd)
}

func (*mobilePlatform) UsePlatformInterface() bool { return true }
func (platform *mobilePlatform) Initialize(network adapter.NetworkManager) error {
	platform.network = network
	return nil
}
func (*mobilePlatform) ProcessPlatformOptions(option.TunPlatformOptions) error { return nil }
func (*mobilePlatform) UsePlatformDefaultInterfaceMonitor() bool               { return true }
func (platform *mobilePlatform) CreateDefaultInterfaceMonitor(log logger.Logger) tun.DefaultInterfaceMonitor {
	if platform.host == nil {
		return nil
	}
	platform.monitor = &mobileNetworkMonitor{platform: platform, logger: log}
	return platform.monitor
}
func (platform *mobilePlatform) hasPacketTunnelPath() bool {
	return hasPacketTunnelPath(platform.host)
}

func hasPacketTunnelPath(host MobileVPN) bool {
	source, ok := host.(interface{ HasPacketTunnelPath() bool })
	return ok && source.HasPacketTunnelPath()
}

func (platform *mobilePlatform) UsePlatformNetworkInterfaces() bool {
	return platform.host != nil
}

func (platform *mobilePlatform) configureRoute(options *option.Options) {
	if options.Route == nil {
		options.Route = new(option.RouteOptions)
	}
	route := options.Route
	if platform.UsePlatformAutoDetectInterfaceControl() {
		route.AutoDetectInterface = true
	} else if runtime.GOOS == "ios" || platform.hasPacketTunnelPath() {
		// NetworkExtension routes provider sockets outside its own tunnel.
		// Keep NWPath for handovers, but don't pin default sockets to an
		// interface index or require a nonempty snapshot during a transition.
		// Explicit network policies still need libbox's interface selection.
		route.AutoDetectInterface = platform.hasPacketTunnelPath() && route.DefaultInterface == "" && needsInterfaceSelection(options)
	}
}

func needsInterfaceSelection(options *option.Options) bool {
	route := options.Route
	if route.DefaultNetworkStrategy != nil || len(route.DefaultNetworkType) > 0 || len(route.DefaultFallbackNetworkType) > 0 {
		return true
	}
	explicit := func(settings any) bool {
		wrapper, ok := settings.(option.DialerOptionsWrapper)
		if !ok {
			return false
		}
		d := wrapper.TakeDialerOptions()
		return d.NetworkStrategy != nil || len(d.NetworkType) > 0 || len(d.FallbackNetworkType) > 0
	}
	for _, outbound := range options.Outbounds {
		if explicit(outbound.Options) {
			return true
		}
	}
	if options.DNS != nil {
		for _, server := range options.DNS.Servers {
			if explicit(server.Options) {
				return true
			}
		}
	}
	return false
}

func (platform *mobilePlatform) NetworkInterfaces() ([]adapter.NetworkInterface, error) {
	if platform.monitor == nil {
		return nil, nil
	}
	return platform.monitor.interfaces(), nil
}
func (*mobilePlatform) UnderNetworkExtension() bool                       { return runtime.GOOS == "ios" }
func (*mobilePlatform) UnderAppStore() bool                               { return false }
func (*mobilePlatform) NetworkExtensionIncludeAllNetworks() bool          { return false }
func (*mobilePlatform) ClearDNSCache()                                    {}
func (*mobilePlatform) RequestPermissionForWIFIState() error              { return nil }
func (*mobilePlatform) ReadWIFIState(_ context.Context) adapter.WIFIState { return adapter.WIFIState{} }
func (*mobilePlatform) UsePlatformConnectionOwnerFinder() bool            { return true }
func (*mobilePlatform) FindConnectionOwner(*adapter.FindConnectionOwnerRequest) (*adapter.ConnectionOwner, error) {
	return nil, errors.ErrUnsupported
}
func (*mobilePlatform) UsePlatformWIFIMonitor() bool                 { return true }
func (*mobilePlatform) UsePlatformNotification() bool                { return false }
func (*mobilePlatform) SendNotification(*adapter.Notification) error { return errors.ErrUnsupported }
func (*mobilePlatform) CancelNotification(string, int32) error       { return errors.ErrUnsupported }
func (platform *mobilePlatform) MyInterfaceAddress() []netip.Addr {
	if addresses := platform.addresses.Load(); addresses != nil {
		return *addresses
	}
	return nil
}
func (*mobilePlatform) UsePlatformNeighborResolver() bool { return false }
func (*mobilePlatform) StartNeighborMonitor(adapter.NeighborUpdateListener) error {
	return errors.ErrUnsupported
}
func (*mobilePlatform) CloseNeighborMonitor(adapter.NeighborUpdateListener) error {
	return errors.ErrUnsupported
}
func (*mobilePlatform) UsePlatformShell() bool    { return false }
func (*mobilePlatform) CheckPlatformShell() error { return errors.ErrUnsupported }
func (*mobilePlatform) OpenShellSession(*adapter.PlatformUser, string, []string, string, int32, int32) (adapter.ShellSession, error) {
	return nil, errors.ErrUnsupported
}
func (*mobilePlatform) LookupUser(string) (*adapter.PlatformUser, error) {
	return nil, errors.ErrUnsupported
}
func (*mobilePlatform) LookupSFTPServer() (string, error)     { return "", errors.ErrUnsupported }
func (*mobilePlatform) ReadSystemSSHHostKey() ([]byte, error) { return nil, errors.ErrUnsupported }
func (*mobilePlatform) TailscaleHostname() string             { return "" }
func (*mobilePlatform) UsePlatformBridge() bool               { return false }
func (*mobilePlatform) CreateBridge(adapter.BridgeOptions) (adapter.BridgeSession, error) {
	return nil, errors.ErrUnsupported
}
