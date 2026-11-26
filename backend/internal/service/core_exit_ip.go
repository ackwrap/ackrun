package service

import (
	"context"
	"errors"
	"net"
	"net/http"

	"github.com/ackwrap/ackrun/internal/model"
	box "github.com/sagernet/sing-box"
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
		return nil, exitIPProbeSetupError(ctx, "probe_start", "初始化临时探测实例失败", err)
	}
	gen := &ConfigGeneratorService{store: svc.store}
	config, tag, err := gen.exitIPProbeConfig(node)
	if err != nil {
		return nil, exitIPProbeSetupError(ctx, "probe_config", "无法生成临时探测配置，请检查节点、DNS 和前置代理", err)
	}

	// Keep the instance's service registry separate from the request registry.
	// The request still supplies the trust policy for the exit IP HTTP probe.
	probeCtx, cancel := context.WithCancel(ctx)
	defer cancel()
	instanceCtx, options, err := decodeEmbeddedOptions(singservice.ContextWithRegistry(probeCtx, singservice.NewRegistry()), config)
	if err != nil {
		return nil, exitIPProbeSetupError(ctx, "probe_config", "无法加载临时探测配置，请检查节点协议和拨号参数", err)
	}
	if err := checkEmbeddedOptions(options); err != nil {
		return nil, exitIPProbeSetupError(ctx, "probe_config", "临时探测不支持该节点的拨号参数", err)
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
		return nil, exitIPProbeSetupError(ctx, "probe_config", "无法初始化临时探测出站，请检查节点协议和拨号参数", err)
	}
	defer func() {
		cancel()
		if err := instance.Close(); err != nil {
			ip = nil
			returnErr = errors.Join(returnErr, newNodeExitIPFailure("core_api", "probe_close", "关闭临时探测实例失败", 0, 0, err))
		}
	}()
	if err := startExitIPProbe(instance, options); err != nil {
		return nil, exitIPProbeSetupError(probeCtx, "probe_start", "无法启动临时探测实例，请检查 DNS 和前置代理", err)
	}
	outbound, ok := instance.Outbound().Outbound(tag)
	if !ok {
		return nil, newNodeExitIPFailure("core_api", "probe_config", "临时探测实例缺少目标节点出站", 0, 0, nil)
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
		return newNodeExitIPFailure("timeout", "timeout", "sing-box 节点探测超时", http.StatusGatewayTimeout, 0, err)
	case context.Canceled:
		return err
	default:
		return newNodeExitIPFailure("core_api", reason, message, 0, 0, cause)
	}
}
