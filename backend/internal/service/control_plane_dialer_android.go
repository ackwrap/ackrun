//go:build android

package service

import (
	"context"
	"net"
	"sync/atomic"
	"syscall"
	"time"
)

func protectedAndroidDialer(timeout time.Duration) net.Dialer {
	return net.Dialer{
		Timeout: timeout,
		Control: func(_, _ string, raw syscall.RawConn) error {
			var protectErr error
			if err := raw.Control(func(fd uintptr) {
				protectErr = protectMobileControlSocket(int(fd))
			}); err != nil {
				return err
			}
			return protectErr
		},
	}
}

func controlPlaneDialer(timeout time.Duration) net.Dialer {
	dialer := protectedAndroidDialer(timeout)
	dialer.KeepAlive = 30 * time.Second
	if activeMobileVPNSession.Load() != nil || len(androidControlPlaneNameServers()) > 0 {
		dnsDialer := protectedAndroidDialer(4 * time.Second)
		dialer.Resolver = controlPlaneResolver(dnsDialer.DialContext)
	}
	return dialer
}

func controlPlaneResolver(dial func(context.Context, string, string) (net.Conn, error)) *net.Resolver {
	var next atomic.Uint64
	return &net.Resolver{
		PreferGo: true,
		Dial: func(ctx context.Context, network, address string) (net.Conn, error) {
			if servers := androidControlPlaneNameServers(); len(servers) > 0 {
				address = servers[(next.Add(1)-1)%uint64(len(servers))]
			}
			return dial(ctx, network, address)
		},
	}
}

func androidControlPlaneNameServers() []string {
	servers := activeMobileDNSServers()
	if len(servers) == 0 {
		return nil
	}
	endpoints := make([]string, 0, len(servers))
	for _, server := range servers {
		endpoints = append(endpoints, net.JoinHostPort(server, "53"))
	}
	return endpoints
}
