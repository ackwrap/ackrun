package service

import (
	"context"
	"net"
	"net/http"
	"time"

	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/sagernet/sing-box/adapter"
	C "github.com/sagernet/sing-box/constant"
	M "github.com/sagernet/sing/common/metadata"
	N "github.com/sagernet/sing/common/network"
)

type updateOutbounds struct {
	ctx context.Context
	pin func() (adapter.OutboundManager, func())
}

func (svc *SingboxService) updateOutbounds() (*updateOutbounds, error) {
	core, err := svc.checkupCore()
	if core == nil || err != nil {
		return nil, err
	}
	return &updateOutbounds{ctx: core.ctx, pin: func() (adapter.OutboundManager, func()) {
		manager, release, _ := core.PinProbeOutbounds()
		return manager, release
	}}, nil
}

// Resolve selectors under a fresh lease for every dial, including redirects.
// Background downloads must not hold a lease while waiting for the installer.
func (o *updateOutbounds) transport(mode string, proxy bool) *http.Transport {
	tr := directHTTPTransport()
	tr.ResponseHeaderTimeout = 20 * time.Second
	tr.DialContext = func(ctx context.Context, _ string, address string) (net.Conn, error) {
		if o.ctx.Err() != nil {
			return nil, ErrCoreNotReady
		}
		manager, release := o.pin()
		defer release()
		if manager == nil || o.ctx.Err() != nil {
			return nil, ErrCoreNotReady
		}
		var leaf adapter.Outbound
		if proxy {
			outbound, usable := selectCheckupOutbound(manager, mode)
			if !usable {
				return nil, ErrCoreNotReady
			}
			leaf = outbound
		} else {
			direct, _ := manager.Outbound("direct")
			leaf = unwrapOutbound(direct)
			if leaf == nil || leaf.Type() != C.TypeDirect {
				return nil, ErrCoreNotReady
			}
		}
		dial, stop := mergeProbeContext(ctx, o.ctx)
		defer stop()
		dial, cancel := context.WithTimeout(dial, 10*time.Second)
		defer cancel()
		return leaf.DialContext(dial, N.NetworkTCP, M.ParseSocksaddr(address))
	}
	return tr
}

func (svc *AppUpdateService) routeUpdateRequests(attempts []updateRequestAttempt, official string) ([]updateRequestAttempt, error) {
	if len(attempts) == 0 {
		return nil, ErrAppUpdateUnavailable
	}
	var out *updateOutbounds
	if svc.core != nil {
		var err error
		out, err = svc.core.updateOutbounds()
		if err != nil {
			return nil, err
		}
	}
	if out == nil {
		host := svc.updateTransport()
		for _, a := range attempts {
			a.client.Transport = host
		}
		return attempts, nil
	}
	mode := "rule"
	if svc.store != nil {
		mode = svc.store.GetProxyMode()
	}
	if out.ctx.Err() != nil {
		return nil, ErrCoreNotReady
	}
	direct := out.transport(mode, false)
	for i := range attempts {
		attempts[i].client.Transport = direct
		if attempts[i].url == official {
			attempts[i].name = "official_core_direct"
		} else {
			attempts[i].name = "core_direct_" + attempts[i].name
		}
	}
	if mode == "direct" {
		return attempts, nil
	}
	manager, release := out.pin()
	_, usable := selectCheckupOutbound(manager, mode)
	release()
	if !usable {
		return attempts, nil
	}
	client := *attempts[0].client
	client.Transport = out.transport(mode, true)
	proxy := updateRequestAttempt{name: "official_core_proxy", url: official, client: &client}
	if attempts[0].url == official {
		if official == svc.releaseAPIURL {
			proxy.client.Timeout = 15 * time.Second
		}
		logging.Info("app_update.route", "using core proxy for official request with core direct fallback")
		return append([]updateRequestAttempt{proxy}, attempts...), nil
	}
	// Accelerated downloads never fall back to a direct GitHub connection.
	if isGitHubFileURL(official) {
		attempts = append(attempts, proxy)
	}
	return attempts, nil
}
