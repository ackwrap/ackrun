package mobilehost

import (
	"encoding/json"
	"errors"
	"net/netip"
	"runtime"

	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/service"
	"go4.org/netipx"
)

// A conservative budget for Android's repeated LinkProperties Binder parcels.
// Apply it after merging AckTier, without changing the portable configuration.
const androidRouteBudget = 256

func MarshalTunnelSettings(settings service.MobileTunnelSettings) ([]byte, error) {
	if runtime.GOOS != "android" || len(settings.Routes) <= androidRouteBudget {
		return json.Marshal(settings)
	}
	return marshalCompactAndroidTunnel(settings)
}

type androidTunnel struct {
	service.MobileTunnelSettings
	ExcludeRoutes []netip.Prefix `json:"exclude_routes,omitempty"`
}

func marshalCompactAndroidTunnel(settings service.MobileTunnelSettings) ([]byte, error) {
	out := androidTunnel{MobileTunnelSettings: settings}
	out.Routes = nil
	// Choose the shorter exact representation per family. In particular, never
	// discard a manual exclusion or turn an AckTier-only split tunnel into /0.
	for _, addr := range []netip.Addr{netip.IPv4Unspecified(), netip.IPv6Unspecified()} {
		var routes netipx.IPSetBuilder
		for _, prefix := range settings.Routes {
			if prefix.Addr().Is4() == addr.Is4() {
				routes.AddPrefix(prefix)
			}
		}
		included, err := routes.IPSet()
		if err != nil {
			return nil, err
		}
		prefixes := included.Prefixes()
		if len(prefixes) > 1 && !settings.SplitOnly {
			all := netip.PrefixFrom(addr, 0)
			var holes netipx.IPSetBuilder
			holes.AddPrefix(all)
			holes.RemoveSet(included)
			excluded, err := holes.IPSet()
			if err != nil {
				return nil, err
			}
			if gaps := excluded.Prefixes(); len(gaps)+1 < len(prefixes) {
				out.ExcludeRoutes = append(out.ExcludeRoutes, gaps...)
				prefixes = []netip.Prefix{all}
			}
		}
		out.Routes = append(out.Routes, prefixes...)
	}
	total := len(out.Routes) + len(out.ExcludeRoutes)
	if total > androidRouteBudget {
		return nil, errors.New("Too many Android VPN routes; regenerate the configuration or reduce custom routes")
	}
	logging.Info("mobile.vpn", "compacted Android VPN routes from %d to %d (%d exclusions)", len(settings.Routes), total, len(out.ExcludeRoutes))
	return json.Marshal(out)
}
