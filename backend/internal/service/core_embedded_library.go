package service

import (
	"context"
	"errors"
	"net/http"
	"os"

	"github.com/ackwrap/ackrun/internal/acktier"
	box "github.com/sagernet/sing-box"
	"github.com/sagernet/sing-box/adapter"
	C "github.com/sagernet/sing-box/constant"
	"github.com/sagernet/sing-box/experimental/clashapi"
	"github.com/sagernet/sing-box/include"
	"github.com/sagernet/sing-box/log"
	"github.com/sagernet/sing-box/option"
	"github.com/sagernet/sing-box/route"
	"github.com/sagernet/sing-box/route/rule"
	boxapi "github.com/sagernet/sing-box/service/api"
	"github.com/sagernet/sing/common/json"
	singservice "github.com/sagernet/sing/service"
)

// Keep the management API contract: a stock sing-box build must not compile
// as the Ackwrap library because it does not serve the patched runtime APIs.
var _ adapter.RuntimeRouteManager = (*route.Router)(nil)

type embeddedLibrary struct {
	ruleContent *RouteRuleService
	ackTier     *acktier.Manager
}

type embeddedLibraryInstance struct {
	*box.Box
	ctx           context.Context
	nodeExposures *boxapi.Service
	clashReads    http.Handler
}

func NewEmbeddedCore() EmbeddedCore { return embeddedLibrary{} }

func (embeddedLibrary) Version() string { return linkedCoreVersion() }

func linkedCoreVersion() string { return C.Version }

func (lib embeddedLibrary) New(ctx context.Context, data []byte, emit func(level, line string)) (EmbeddedCoreInstance, error) {
	// Use the same registry for decoding types and constructing outbounds.
	outbounds := embeddedOutboundRegistry{include.OutboundRegistry()}
	ctx = box.Context(ctx, include.InboundRegistry(), outbounds, include.EndpointRegistry(),
		include.DNSTransportRegistry(), include.ServiceRegistry(), include.CertificateProviderRegistry())
	options, err := json.UnmarshalExtendedContext[option.Options](ctx, data)
	if err != nil {
		return nil, err
	}
	if err := checkEmbeddedOptions(options); err != nil {
		return nil, err
	}
	ctx = withAckTierTUNFactory(ctx, lib.ackTier, options.Inbounds)
	if options.Route != nil {
		ctx = singservice.ContextWith[rule.RemoteRuleSetResolver](ctx,
			embeddedRuleSetResolver(lib.ruleContent, hasLegacyManagedRuleSets(options.Route)))
	}
	// The management read routes do not need an external controller. Keep
	// their tracker and handler available for configurations with none.
	if options.Experimental == nil {
		options.Experimental = new(option.ExperimentalOptions)
	}
	if options.Experimental.ClashAPI == nil {
		options.Experimental.ClashAPI = new(option.ClashAPIOptions)
	}
	if options.Log == nil {
		options.Log = &option.LogOptions{Level: "info"}
	}
	if options.Log.Output != "" && options.Log.Output != "stdout" && options.Log.Output != "stderr" {
		return nil, errors.New("内嵌核心的日志由 Ackwrap 收集，不支持写入 log.output 文件")
	}
	// Attach after construction; Box.Options.PlatformLogWriter enables the
	// cache and traffic tracker even if neither is configured.
	options.Log.Output = os.DevNull
	options.Log.DisableColor = true
	instance, err := box.New(box.Options{Context: ctx, Options: options})
	if err != nil {
		return nil, err
	}
	if emit != nil {
		factory := instance.LogFactory()
		factory.AttachPlatformWriter(embeddedLogWriter{level: factory.Level(), emit: emit})
	}
	return &embeddedLibraryInstance{
		Box:           instance,
		ctx:           ctx,
		nodeExposures: embeddedNodeExposureController(ctx, options.Services),
		clashReads:    clashapi.EmbeddedReadHandler(ctx),
	}, nil
}

func checkEmbeddedOptions(options option.Options) error {
	if options.Experimental != nil && options.Experimental.Debug != nil {
		return errors.New("内嵌核心不允许影响整个 Ackwrap 进程的 experimental.debug")
	}
	if len(options.NetworkNamespaces) > 0 || options.NTP != nil && options.NTP.WriteToSystem {
		return errors.New("内嵌核心不支持自定义网络命名空间或 NTP 写入系统时钟")
	}
	for _, item := range options.Inbounds {
		if inbound, ok := item.Options.(*option.HTTPMixedInboundOptions); ok && inbound.SetSystemProxy {
			return errors.New("内嵌核心不接管系统代理设置")
		}
	}
	for _, item := range options.Endpoints {
		switch endpoint := item.Options.(type) {
		case *option.TailscaleEndpointOptions:
			if endpoint.SSHServer != nil && endpoint.SSHServer.Enabled {
				return errors.New("内嵌核心不支持 Tailscale ssh_server")
			}
		case *option.OpenConnectEndpointOptions:
			if endpoint.CSD != nil && endpoint.CSD.WrapperPath != "" ||
				endpoint.HIP != nil && endpoint.HIP.WrapperPath != "" ||
				endpoint.TNCC != nil && endpoint.TNCC.WrapperPath != "" {
				return errors.New("内嵌核心不支持 OpenConnect 外部校验脚本（wrapper_path）")
			}
		}
		if dialer, ok := item.Options.(option.DialerOptionsWrapper); ok {
			dialOptions := dialer.TakeDialerOptions()
			if dialOptions.NetNs != "" || dialOptions.ProtectPath != "" {
				return errors.New("内嵌核心不支持端点 netns 或 protect_path")
			}
		}
	}
	for _, item := range options.Outbounds {
		// NaiveProxy constructs TLS inside Cronet, bypassing the core's pin
		// verifier. Don't accept a configuration whose pins would be ignored.
		if naive, ok := item.Options.(*option.NaiveOutboundOptions); ok && naive.TLS != nil &&
			(len(naive.TLS.CertificateSHA256) > 0 || len(naive.TLS.CertificatePublicKeySHA256) > 0) {
			return errors.New("NaiveProxy 出站不支持证书固定（tls.certificate_sha256 / tls.certificate_public_key_sha256）")
		}
		if dialer, ok := item.Options.(option.DialerOptionsWrapper); ok {
			dialOptions := dialer.TakeDialerOptions()
			if dialOptions.NetNs != "" || dialOptions.ProtectPath != "" {
				return errors.New("内嵌核心不支持出站 netns 或 protect_path")
			}
		}
	}
	return nil
}

type embeddedLogWriter struct {
	level log.Level
	emit  func(level, line string)
}

func (writer embeddedLogWriter) WriteMessage(level log.Level, message string) {
	if level > writer.level {
		return
	}
	writer.emit(log.FormatLevel(level), message)
}
