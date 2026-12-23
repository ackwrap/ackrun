//go:build linux && !android

package service

import (
	"context"
	"errors"
	"net"
	"net/http"
	"net/netip"
	"syscall"
	"time"

	"github.com/ackwrap/ackrun/internal/logging"
)

var errUpdateFakeIP = errors.New("update DNS returned a FakeIP address without a usable alternative")

func (svc *AppUpdateService) updateTransport() *http.Transport {
	pools, err := protectedFakeIPCIDRs(svc.store, svc.paths, nil)
	if err != nil {
		logging.Info("app_update.dns", "using standard FakeIP ranges because configured ranges are unavailable")
		pools, _ = normalizeDeviceFakeIPCIDRs()
	}
	transport := directHTTPTransport()
	transport.DialContext = updateDialContext(controlPlaneDialer(30*time.Second), pools, controlPlaneNameServers)
	return transport
}

func updateDialContext(dialer net.Dialer, pools []string, servers func() []string) func(context.Context, string, string) (net.Conn, error) {
	var prefixes []netip.Prefix
	for _, pool := range pools {
		if prefix, err := netip.ParsePrefix(pool); err == nil {
			prefixes = append(prefixes, prefix)
		}
	}

	mark := dialer.Control
	// Control sees each resolved address before connect. Reject virtual answers
	// without losing the socket mark or net.Dialer's dual-stack fallback.
	dialer.Control = func(network, address string, raw syscall.RawConn) error {
		if addr, err := netip.ParseAddrPort(address); err == nil {
			for _, prefix := range prefixes {
				if prefix.Contains(addr.Addr().Unmap()) {
					return errUpdateFakeIP
				}
			}
		}
		return mark(network, address, raw)
	}
	return func(ctx context.Context, network, address string) (net.Conn, error) {
		ctx, cancel := context.WithTimeout(ctx, dialer.Timeout)
		defer cancel()
		conn, err := dialer.DialContext(ctx, network, address)
		if !errors.Is(err, errUpdateFakeIP) {
			return conn, err
		}

		// The normal resolver rotates individual A and AAAA queries. Retry
		// both families together on each configured upstream, never public DNS.
		logging.Info("app_update.dns", "ignoring FakeIP answer and retrying configured DNS upstreams")
		dns := markedControlPlaneDialer(4 * time.Second)
		for _, server := range servers() {
			if err := ctx.Err(); err != nil {
				return nil, err
			}
			retry := dialer
			retry.Resolver = &net.Resolver{
				PreferGo: true,
				Dial: func(ctx context.Context, network, _ string) (net.Conn, error) {
					return dns.DialContext(ctx, network, server)
				},
			}
			conn, err = retry.DialContext(ctx, network, address)
			if err == nil {
				logging.Info("app_update.dns", "connected using an alternative DNS answer")
				return conn, nil
			}
			var dnsErr *net.DNSError
			if !errors.Is(err, errUpdateFakeIP) && !errors.As(err, &dnsErr) {
				return nil, err
			}
		}
		return nil, errUpdateFakeIP
	}
}
