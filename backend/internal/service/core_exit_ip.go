package service

import (
	"context"
	"errors"
	"net"
	"net/http"
	"runtime"

	"github.com/ackwrap/ackrun/internal/model"
	box "github.com/sagernet/sing-box"
	"github.com/sagernet/sing-box/adapter"
	C "github.com/sagernet/sing-box/constant"
	"github.com/sagernet/sing-box/experimental/clashapi"
	"github.com/sagernet/sing-box/option"
	singservice "github.com/sagernet/sing/service"
)

// ProbeNodeExitIP owns a short-lived instance independent of the managed core.
func (svc *SingboxService) ProbeNodeExitIP(ctx context.Context, node model.Node, ipv6 bool) (ip net.IP, returnErr error) {
	if svc.closing.Load() {
		return nil, nodeExitIPCoreUnavailable(ErrCoreNotReady)
	}
	if err := ctx.Err(); err != nil {
		return nil, exitIPProbeSetupError(ctx, "probe_start", "Failed to initialize temporary detection cases", err)
	}
	gen := &ConfigGeneratorService{store: svc.store}
	config, tag, err := gen.exitIPProbeConfig(node)
	if err != nil {
		return nil, exitIPProbeSetupError(ctx, "probe_config", "Could not generate the temporary probe configuration. Check the node, DNS, and upstream proxy", err)
	}

	// Keep the instance's service registry separate from the request registry.
	// The request still supplies the trust policy for the exit IP HTTP probe.
	probeCtx, cancel := context.WithCancel(ctx)
	defer cancel()
	instanceCtx, options, err := decodeEmbeddedOptions(singservice.ContextWithRegistry(probeCtx, singservice.NewRegistry()), config)
	if err != nil {
		return nil, exitIPProbeSetupError(ctx, "probe_config", "Could not load temporary detection configuration, check nodal protocol and dial parameters", err)
	}
	if err := checkEmbeddedOptions(options); err != nil {
		return nil, exitIPProbeSetupError(ctx, "probe_config", "The temporary probe does not support this node's dial parameters", err)
	}
	if mobileOS() {
		instanceCtx, options = svc.configureMobileProbeOptions(instanceCtx, options)
	}
	if len(options.Endpoints) > 0 {
		var release func()
		instanceCtx, release, err = svc.prepareExitIPWireGuard(instanceCtx, cancel, options.Endpoints)
		if err != nil {
			return nil, err
		}
		defer release()
	}
	options.Log = &option.LogOptions{Disabled: true}
	instance, err := box.New(box.Options{Context: instanceCtx, Options: options})
	if err != nil {
		return nil, exitIPProbeSetupError(ctx, "probe_config", "Could not initialize temporary detection stations, check nodal protocols and dial parameters", err)
	}
	defer func() {
		cancel()
		if err := instance.Close(); err != nil {
			ip = nil
			returnErr = errors.Join(returnErr, newNodeExitIPFailure("core_api", "probe_close", "Failed to close temporary detection instance", 0, 0, err))
		}
	}()
	if err := startExitIPProbe(instance, options); err != nil {
		return nil, exitIPProbeSetupError(probeCtx, "probe_start", "Could not start the temporary probe instance. Check DNS and the upstream proxy", err)
	}
	outbound, ok := instance.Outbound().Outbound(tag)
	if !ok {
		return nil, newNodeExitIPFailure("core_api", "probe_config", "Temporary detection cases missing target nodes exit stations", 0, 0, nil)
	}

	ip, failure := clashapi.ProbeOutboundExitIP(probeCtx, outbound, ipv6)
	if errors.Is(probeCtx.Err(), context.Canceled) {
		return nil, probeCtx.Err()
	}
	if failure != nil {
		return nil, describeCoreExitIPFailure(failure.Stage, failure.Reason, failure.Status, failure.UpstreamStatus)
	}
	return ip, nil
}

func (svc *SingboxService) configureMobileProbeOptions(ctx context.Context, options option.Options) (context.Context, option.Options) {
	platform := newMobilePlatform(svc.mobileVPN, svc.mobileSession)
	ctx = singservice.ContextWith[adapter.PlatformInterface](ctx, platform)
	if options.Route == nil {
		options.Route = new(option.RouteOptions)
	}
	if platform.UsePlatformAutoDetectInterfaceControl() {
		options.Route.AutoDetectInterface = true
	} else if runtime.GOOS == "ios" {
		options.Route.AutoDetectInterface = false
	}
	return ctx, options
}

func startExitIPProbe(instance *box.Box, options option.Options) error {
	// WireGuard completes its setup in PostStart and URLTest groups start
	// their member probes in Started. Only these need the later stages.
	if len(options.Endpoints) > 0 {
		return instance.Start()
	}
	for _, outbound := range options.Outbounds {
		if outbound.Type == C.TypeURLTest {
			return instance.Start()
		}
	}
	return instance.PreStart()
}

func exitIPProbeSetupError(ctx context.Context, reason, message string, cause error) error {
	switch err := ctx.Err(); err {
	case context.DeadlineExceeded:
		return newNodeExitIPFailure("timeout", "timeout", "sing-box node detection timeout", http.StatusGatewayTimeout, 0, err)
	case context.Canceled:
		return err
	default:
		return newNodeExitIPFailure("core_api", reason, message, 0, 0, cause)
	}
}
