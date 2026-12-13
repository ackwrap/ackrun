//go:build windows || (darwin && !ios)

package acktier

import (
	"context"
	"errors"
	"net"
	"net/netip"
	"syscall"
	"time"

	"github.com/ackwrap/acktier/pkg/client"
	tun "github.com/sagernet/sing-tun"
	"github.com/sagernet/sing/common/control"
	"github.com/sagernet/sing/common/logger"
)

func openStandalonePacketDevice(func() client.StatusResponse) (client.PacketDevice, error) {
	return nil, nil
}

func prepareUnderlay(dialer net.Dialer) (net.Dialer, func() error, error) {
	log := logger.NOP()
	monitor, err := tun.NewNetworkUpdateMonitor(log)
	if err != nil {
		return net.Dialer{}, nil, errors.New("AckTier cannot monitor system network interfaces")
	}
	defaultRoute, err := tun.NewDefaultInterfaceMonitor(monitor, log, tun.DefaultInterfaceMonitorOptions{
		InterfaceFinder: new(control.DefaultInterfaceFinder),
	})
	if err != nil {
		return net.Dialer{}, nil, errors.Join(errors.New("AckTier cannot find system default netcards"), monitor.Close())
	}
	closeMonitor := func() error { return errors.Join(defaultRoute.Close(), monitor.Close()) }
	if err := monitor.Start(); err != nil {
		return net.Dialer{}, nil, errors.Join(errors.New("AckTier cannot initiate system network monitoring"), closeMonitor())
	}
	if err := defaultRoute.Start(); err != nil {
		return net.Dialer{}, nil, errors.Join(errors.New("AckTier cannot find system default netcards"), closeMonitor())
	}
	dialer.Control = func(network, address string, conn syscall.RawConn) error {
		endpoint, _ := netip.ParseAddrPort(address)
		if endpoint.Addr().IsLoopback() {
			return nil
		}
		if iface := defaultRoute.DefaultInterface(); iface != nil {
			return control.BindToInterface(nil, iface.Name, iface.Index)(network, address, conn)
		}
		// A local-only LAN can be reachable without a default route.
		return nil
	}
	dnsDialer := &net.Dialer{Timeout: 3 * time.Second, Control: dialer.Control}
	dialer.Resolver = &net.Resolver{PreferGo: true, Dial: func(ctx context.Context, network, address string) (net.Conn, error) {
		iface := defaultRoute.DefaultInterface()
		if iface == nil {
			return dnsDialer.DialContext(ctx, network, address)
		}
		servers, err := underlayDNSServers(ctx, iface)
		if err != nil {
			return nil, err
		}
		for _, server := range servers {
			conn, err := dnsDialer.DialContext(ctx, network, netip.AddrPortFrom(server, 53).String())
			if err == nil {
				return conn, nil
			}
		}
		return nil, tun.ErrNoRoute
	}}
	return dialer, closeMonitor, nil
}
