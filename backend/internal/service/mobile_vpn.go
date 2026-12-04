package service

import (
	"context"
	"errors"
	"fmt"
	"net/netip"
	"runtime"
	"sync/atomic"

	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/option"
	tun "github.com/sagernet/sing-tun"
	"github.com/sagernet/sing/common/logger"
)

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
	DNS             []netip.Addr   `json:"dns,omitempty"`
	MTU             uint32         `json:"mtu"`
	IncludePackages []string       `json:"include_packages,omitempty"`
	ExcludePackages []string       `json:"exclude_packages,omitempty"`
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

func mobileTunnelSettings(options *tun.Options) (MobileTunnelSettings, error) {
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
	if options.DNSModeOrDefault() != tun.DNSModeDisabled {
		settings.DNS, err = options.DNSServerAddress()
	}
	return settings, err
}

type mobilePlatform struct {
	host      MobileVPN
	active    atomic.Bool
	addresses atomic.Pointer[[]netip.Addr]
	network   adapter.NetworkManager
	monitor   *mobileNetworkMonitor
}

func (platform *mobilePlatform) OpenInterface(options *tun.Options, _ option.TunPlatformOptions) (tun.Tun, error) {
	if platform.host == nil {
		return nil, errNativeMobileVPNRequired
	}
	settings, err := mobileTunnelSettings(options)
	if err != nil {
		return nil, err
	}
	fd, err := platform.host.Open(settings)
	if err != nil {
		return nil, err
	}
	platform.active.Store(true)
	device, err := openMobileTUN(fd, options)
	if err != nil {
		return nil, errors.Join(fmt.Errorf("open system VPN device: %w", err), platform.closeTunnel())
	}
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
		return platform.host.Close()
	}
	return nil
}

func (platform *mobilePlatform) UsePlatformAutoDetectInterfaceControl() bool {
	return platform.host != nil && runtime.GOOS == "android"
}

func (platform *mobilePlatform) AutoDetectInterfaceControl(fd int) error {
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
func (platform *mobilePlatform) UsePlatformNetworkInterfaces() bool { return platform.host != nil }
func (platform *mobilePlatform) NetworkInterfaces() ([]adapter.NetworkInterface, error) {
	if platform.monitor == nil {
		return nil, nil
	}
	return platform.monitor.interfaces(), nil
}
func (*mobilePlatform) UnderNetworkExtension() bool                       { return runtime.GOOS == "ios" }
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
