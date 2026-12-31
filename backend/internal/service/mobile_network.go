package service

import (
	"net"
	"net/netip"
	"reflect"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/sagernet/sing-box/adapter"
	C "github.com/sagernet/sing-box/constant"
	tun "github.com/sagernet/sing-tun"
	"github.com/sagernet/sing/common/control"
	"github.com/sagernet/sing/common/logger"
	"github.com/sagernet/sing/common/x/list"
)

type MobileNetwork struct {
	Name        string         `json:"name"`
	Index       int            `json:"index"`
	Addresses   []netip.Prefix `json:"addresses"`
	DNS         []string       `json:"dns"`
	Gateways    []netip.Addr   `json:"gateways"`
	NAT64Prefix netip.Prefix   `json:"nat64_prefix,omitempty"`
	Transport   string         `json:"transport"`
	Metered     bool           `json:"metered"`
}

type mobileNetworkSource interface {
	MobileNetworks() ([]MobileNetwork, error)
}

type mobileNetworkMonitor struct {
	platform    *mobilePlatform
	logger      logger.Logger
	mu          sync.Mutex
	snapshot    []adapter.NetworkInterface
	nat64Prefix netip.Prefix
	callbacks   list.List[tun.DefaultInterfaceUpdateCallback]
	tunnel      string
	changed     chan struct{}
	stop        chan struct{}
	done        chan struct{}
}

// NotifyMobileNetworkChanged wakes both the running core and any concurrent
// probes. Never read a snapshot or reset connections on a native callback.
func NotifyMobileNetworkChanged() {
	session := activeMobileVPNSession.Load()
	if session == nil {
		return
	}
	session.networkMonitors.Range(func(key, _ any) bool {
		select {
		case key.(*mobileNetworkMonitor).changed <- struct{}{}:
		default:
		}
		return true
	})
}

func (m *mobileNetworkMonitor) Start() error {
	m.stop, m.done = make(chan struct{}), make(chan struct{})
	if m.platform.session != nil && m.platform.host != nil {
		m.changed = make(chan struct{}, 1)
		m.platform.session.networkMonitors.Store(m, struct{}{})
	}
	m.refresh()
	go func() {
		defer close(m.done)
		timer := time.NewTicker(3 * time.Second)
		defer timer.Stop()
		for {
			select {
			case <-m.stop:
				return
			case <-m.changed:
				m.refresh()
			case <-timer.C:
				m.refresh()
			}
		}
	}()
	return nil
}

func (m *mobileNetworkMonitor) Close() error {
	if m.changed != nil {
		m.platform.session.networkMonitors.Delete(m)
	}
	close(m.stop)
	<-m.done
	return nil
}

func (m *mobileNetworkMonitor) refresh() {
	networks, err := m.readNetworks()
	var prefix netip.Prefix
	if m.platform.UsePlatformNetworkInterfaces() && !m.platform.hasPacketTunnelPath() {
		if err == nil && len(networks) > 0 && pendingMobileNetwork(networks[0]) {
			// Keep the interface until the kernel publishes its replacement,
			// but stop translating addresses with the previous link's prefix.
			m.mu.Lock()
			m.nat64Prefix = netip.Prefix{}
			m.platform.needsIPv6.Store(false)
			m.mu.Unlock()
		}
		// Like SFA's DefaultNetworkMonitor, wait briefly for Android to
		// publish the preferred link and its real kernel index. An empty
		// list is a loss event and must take effect immediately.
		for attempt := 1; attempt < 10 && err == nil && len(networks) != 0 && pendingMobileNetwork(networks[0]); attempt++ {
			select {
			case <-m.stop:
				return
			case <-time.After(100 * time.Millisecond):
				networks, err = m.readNetworks()
			}
		}
		// Only the preferred physical link can supply the translator. A
		// secondary network may still be usable while this one is pending.
		if err == nil && len(networks) != 0 && !pendingMobileNetwork(networks[0]) {
			prefix = networks[0].NAT64Prefix
		}
		if err == nil && slices.ContainsFunc(networks, pendingMobileNetwork) {
			networks = slices.DeleteFunc(slices.Clone(networks), pendingMobileNetwork)
			if len(networks) == 0 {
				// A still-present network with no index is not a loss event.
				// Keep the last good path until the next callback or poll.
				return
			}
		}
	}
	if err != nil {
		m.logger.Warn("read mobile network: ", err)
		return
	}
	if m.platform != nil && m.platform.session != nil {
		m.platform.session.storeNetworksDNS(networks)
	}
	snapshot := make([]adapter.NetworkInterface, 0, len(networks))
	for _, network := range networks {
		kind := C.InterfaceTypeOther
		switch network.Transport {
		case "wifi":
			kind = C.InterfaceTypeWIFI
		case "cellular":
			kind = C.InterfaceTypeCellular
		case "ethernet":
			kind = C.InterfaceTypeEthernet
		}
		snapshot = append(snapshot, adapter.NetworkInterface{
			Interface: control.Interface{
				Name: network.Name, Index: network.Index, Flags: net.FlagUp,
				Addresses: network.Addresses,
			},
			DNSServers: network.DNS, Gateways: network.Gateways, Type: kind, Expensive: network.Metered,
		})
	}
	m.mu.Lock()
	if prefix == m.nat64Prefix && reflect.DeepEqual(snapshot, m.snapshot) {
		m.mu.Unlock()
		return
	}
	m.snapshot = snapshot
	m.nat64Prefix = prefix
	m.platform.needsIPv6.Store(false)
	callbacks := m.callbacks.Array()
	m.mu.Unlock()
	if err := m.platform.network.UpdateInterfaces(); err != nil {
		m.logger.Warn("update mobile interfaces: ", err)
	}
	current := m.DefaultInterface()
	for _, callback := range callbacks {
		callback(current, 0)
	}
}

func pendingMobileNetwork(network MobileNetwork) bool { return network.Index <= 0 }

func (m *mobileNetworkMonitor) readNetworks() ([]MobileNetwork, error) {
	if source, ok := m.platform.host.(mobileNetworkSource); ok {
		networks, err := source.MobileNetworks()
		if networks != nil || err != nil {
			return networks, err
		}
	}
	// Hosts without a path callback can still expose their usable addresses.
	interfaces, err := net.Interfaces()
	if err != nil {
		return nil, err
	}
	var networks []MobileNetwork
	for _, iface := range interfaces {
		if iface.Flags&net.FlagUp == 0 || iface.Flags&net.FlagLoopback != 0 || strings.HasPrefix(iface.Name, "utun") {
			continue
		}
		addrs, err := iface.Addrs()
		if err != nil {
			continue
		}
		network := MobileNetwork{Name: iface.Name, Index: iface.Index}
		for _, addr := range addrs {
			if prefix, err := netip.ParsePrefix(addr.String()); err == nil && !prefix.Addr().IsLinkLocalUnicast() {
				network.Addresses = append(network.Addresses, prefix)
			}
		}
		if len(network.Addresses) > 0 {
			networks = append(networks, network)
		}
	}
	return networks, nil
}

func (m *mobileNetworkMonitor) interfaces() []adapter.NetworkInterface {
	m.mu.Lock()
	defer m.mu.Unlock()
	return slices.Clone(m.snapshot)
}

func (m *mobileNetworkMonitor) DefaultInterface() *control.Interface {
	m.mu.Lock()
	defer m.mu.Unlock()
	if len(m.snapshot) == 0 {
		if m.platform != nil && m.platform.hasPacketTunnelPath() {
			// NWPath can briefly report no physical interface, including when
			// the provider installs its own routes. nil pauses sing-box and
			// rejects every dial before Darwin can use the provider's default path.
			return &control.Interface{Index: 0}
		}
		return nil
	}
	iface := m.snapshot[0].Interface
	return &iface
}

func (m *mobileNetworkMonitor) RegisterCallback(callback tun.DefaultInterfaceUpdateCallback) *list.Element[tun.DefaultInterfaceUpdateCallback] {
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.callbacks.PushBack(callback)
}

func (m *mobileNetworkMonitor) UnregisterCallback(element *list.Element[tun.DefaultInterfaceUpdateCallback]) {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.callbacks.Remove(element)
}

func (m *mobileNetworkMonitor) RegisterMyInterface(name string) {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.tunnel = name
}

func (m *mobileNetworkMonitor) MyInterfaces() []string {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.tunnel == "" {
		return nil
	}
	return []string{m.tunnel}
}

func (*mobileNetworkMonitor) OverrideAndroidVPN() bool { return false }
func (m *mobileNetworkMonitor) AndroidVPNEnabled() bool {
	return m.platform.vpnEnabled()
}
