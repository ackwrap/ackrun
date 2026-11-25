package service

import (
	"context"
	"net"
	"strings"

	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/experimental/clashapi"
)

func (svc *SingboxService) ProbeNodeExitIP(ctx context.Context, expectedTag, uid string, ipv6 bool) (net.IP, error) {
	svc.mu.Lock()
	run := svc.readyEmbeddedRunLocked()
	if svc.closing.Load() || run == nil {
		svc.mu.Unlock()
		return nil, nodeExitIPCoreUnavailable(ErrCoreNotReady)
	}
	core, ok := run.instance.(*embeddedLibraryInstance)
	if !ok {
		svc.mu.Unlock()
		return nil, nodeExitIPCoreUnavailable(errCoreRuntimeUnavailable)
	}
	outbound, err := loadedNodeOutbound(core.Outbound(), core.Endpoint(), expectedTag, uid)
	svc.mu.Unlock()
	if err != nil {
		return nil, err
	}

	// Inherit the caller's deadline and the old HTTP path's trust policy,
	// not arbitrary values from the instance context. Stop/reload also
	// cancels this probe without holding the lifecycle lock while dialing.
	probeCtx, cancel := context.WithCancel(ctx)
	stop := context.AfterFunc(core.ctx, cancel)
	defer cancel()
	defer stop()
	if core.ctx.Err() != nil {
		return nil, nodeExitIPCoreUnavailable(ErrCoreNotReady)
	}
	ip, failure := clashapi.ProbeOutboundExitIP(probeCtx, outbound, ipv6)

	svc.mu.Lock()
	defer svc.mu.Unlock()
	if svc.closing.Load() || svc.readyEmbeddedRunLocked() != run {
		return nil, nodeExitIPCoreUnavailable(ErrCoreNotReady)
	}
	if failure != nil {
		// Preserve the existing diagnostic status in the Ackwrap response.
		return nil, describeCoreExitIPFailure(failure.Stage, failure.Reason, failure.Status, failure.UpstreamStatus)
	}
	return ip, nil
}

func loadedNodeOutbound(outbounds adapter.OutboundManager, endpoints adapter.EndpointManager, expectedTag, uid string) (adapter.Outbound, error) {
	if expectedTag != "" {
		if outbound, ok := outbounds.Outbound(expectedTag); ok {
			return outbound, nil
		}
	}
	// As with Clash /proxies, a full UID suffix can identify a renamed
	// node without reloading. WireGuard and other endpoints also qualify.
	suffix := "-" + uid
	var matched string
	consider := func(tag string) bool {
		if uid == "" || !strings.HasSuffix(tag, suffix) {
			return true
		}
		if matched != "" && matched != tag {
			return false
		}
		matched = tag
		return true
	}
	ambiguous := func() error {
		return newNodeExitIPFailure("active_outbound", "multiple_matches", "活动配置中存在多个匹配节点 UID 的 outbound，请重新生成并应用配置", 0, 0, nil)
	}
	for _, outbound := range outbounds.Outbounds() {
		if !consider(outbound.Tag()) {
			return nil, ambiguous()
		}
	}
	for _, endpoint := range endpoints.Endpoints() {
		if !consider(endpoint.Tag()) {
			return nil, ambiguous()
		}
	}
	if matched != "" {
		if outbound, ok := outbounds.Outbound(matched); ok {
			return outbound, nil
		}
	}
	return nil, newNodeExitIPFailure("active_outbound", "node_not_loaded", "目标节点未载入活动配置，请重新生成并应用配置", 0, 0, nil)
}
