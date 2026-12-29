package service

import (
	"context"
	"net"
	"runtime"
	"strings"
	"time"

	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/sagernet/sing-box/adapter"
	C "github.com/sagernet/sing-box/constant"
	"github.com/sagernet/sing-box/log"
	"github.com/sagernet/sing-box/option"
	"github.com/sagernet/sing-box/protocol/tun"
	singservice "github.com/sagernet/sing/service"
)

// Box.Start closes its scope on error and discards that Close result. A second
// Close cannot tell us whether the TUN device and its routes were released.
// Observe the original TUN cleanup through the inbound registry instead.
type desktopTUNRegistry struct{ adapter.InboundRegistry }

func (r desktopTUNRegistry) Create(ctx context.Context, router adapter.Router, logger log.ContextLogger, tag, kind string, options any) (adapter.Inbound, error) {
	in, err := r.InboundRegistry.Create(ctx, router, logger, tag, kind, options)
	if err != nil || kind != C.TypeTun {
		return in, err
	}
	device, ok := in.(*tun.Inbound)
	opts, known := options.(*option.TunInboundOptions)
	if !ok || !known || opts == nil {
		return in, nil
	}
	return &observedTUN{
		Inbound: device, logger: logger, name: opts.InterfaceName,
		network: singservice.FromContext[adapter.NetworkManager](ctx), autoRoute: opts.AutoRoute,
	}, nil
}

type observedTUN struct {
	*tun.Inbound
	logger        log.ContextLogger
	name          string
	network       adapter.NetworkManager
	autoRoute     bool
	owner         *adapter.Scope
	openAttempted bool
	closed        bool
}

func (in *observedTUN) Start(stage adapter.StartStage, parent *adapter.Scope) error {
	if in.owner == nil {
		in.owner = adapter.NewScope(parent.Context(), in.logger)
		parent.Add(func() error {
			err := in.owner.Close()
			in.closed = err == nil
			return err
		})
	}
	if runtime.GOOS == "windows" && stage == adapter.StartStateInitialize && in.autoRoute && in.network != nil && in.network.AutoDetectInterface() {
		// Windows can announce the adapter before publishing its default route.
		// Let the existing monitor settle before WireGuard and NTP bind. A LAN
		// with no default route must still be able to start after the grace period.
		if err := waitForDesktopRoute(parent.Context(), func() bool {
			return in.network.DefaultNetworkInterface() != nil
		}, 3*time.Second); err != nil {
			return err
		}
	}
	if stage == adapter.StartStateStart {
		in.openAttempted = true
	}
	return in.Inbound.Start(stage, in.owner)
}

func waitForDesktopRoute(ctx context.Context, ready func() bool, grace time.Duration) error {
	if ready() {
		return nil
	}
	logging.Info("core.start", "Waiting briefly for the Windows default route before TUN startup")
	tick := time.NewTicker(100 * time.Millisecond)
	defer tick.Stop()
	timer := time.NewTimer(grace)
	defer timer.Stop()
	for {
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-tick.C:
			if ready() {
				return nil
			}
		case <-timer.C:
			logging.Info("core.start", "No default route yet, continuing with network monitoring")
			return nil
		}
	}
}

// Called only after Start and Close have both returned. A failed constructor
// might not have registered a cleanup, so also check that every named adapter
// it tried to open has disappeared. Do not remove or rename any adapter.
func (instance *embeddedLibraryInstance) startupTUNReleased() bool {
	return tunInboundsReleased(instance.Inbound().Inbounds(), net.Interfaces)
}

func tunInboundsReleased(inbounds []adapter.Inbound, interfaces func() ([]net.Interface, error)) bool {
	seen := false
	var all []net.Interface
	for _, inbound := range inbounds {
		if inbound.Type() != C.TypeTun {
			continue
		}
		in, ok := inbound.(*observedTUN)
		if !ok || (in.owner != nil && !in.closed) {
			return false
		}
		seen = true
		if !in.openAttempted {
			continue
		}
		if in.name == "" {
			return false
		}
		if all == nil {
			var err error
			all, err = interfaces()
			if err != nil {
				return false
			}
		}
		for _, nic := range all {
			if strings.EqualFold(nic.Name, in.name) {
				return false
			}
		}
	}
	return seen
}

// Windows can remove the adapter asynchronously. Recheck under lifecycleMu
// without calling Close again or dropping ownership on a real cleanup failure.
func (svc *SingboxService) recheckFailedStartup() {
	svc.mu.Lock()
	defer svc.mu.Unlock()
	run := svc.embeddedRun
	if !svc.stopping || run == nil || !run.checkTUNRelease {
		return
	}
	if observer, ok := run.instance.(interface{ startupTUNReleased() bool }); ok && observer.startupTUNReleased() {
		run.releaseLease()
		svc.embeddedRun = nil
		svc.stopping = false
		svc.retryStartup = true
		logging.Info("core.start", "Previous TUN release confirmed, allowing recovery")
	}
}
