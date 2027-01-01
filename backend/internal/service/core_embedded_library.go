package service

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"os"
	"runtime"
	"sync/atomic"

	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/protocol/tsubasa"
	box "github.com/sagernet/sing-box"
	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/common/trafficcontrol"
	C "github.com/sagernet/sing-box/constant"
	"github.com/sagernet/sing-box/dns"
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
var _ adapter.RuntimeRuleManager = (*route.Router)(nil)
var _ adapter.RuntimeDNSRuleManager = (*dns.Router)(nil)

var errNativeMobileVPNRequired = errors.New("TUN requires a native VPN service on this platform")

type embeddedLibrary struct {
	ruleContent   *RouteRuleService
	mobileVPN     MobileVPN
	mobileSession *mobileVPNSession
}

type embeddedLibraryInstance struct {
	*box.Box
	ctx              context.Context
	nodeExposures    *boxapi.Service
	clashReads       http.Handler
	systemDNS        *desktopTUNDNS
	vpn              *mobilePlatform
	cachePath        string
	insightsRecorder atomic.Pointer[trafficInsightsRecorder]
}

func NewEmbeddedCore() EmbeddedCore { return embeddedLibrary{} }

func (embeddedLibrary) Version() string { return linkedCoreVersion() }

func linkedCoreVersion() string { return C.Version }

func decodeEmbeddedOptions(ctx context.Context, data []byte) (context.Context, option.Options, error) {
	// Use the same registry for decoding types and constructing outbounds.
	registry := include.OutboundRegistry()
	tsubasa.RegisterOutbound(registry)
	outbounds := embeddedOutboundRegistry{registry}
	var inbounds adapter.InboundRegistry = include.InboundRegistry()
	if runtime.GOOS == "windows" || runtime.GOOS == "linux" {
		inbounds = desktopTUNRegistry{inbounds}
	}
	dnsTransports := include.DNSTransportRegistry()
	if mobileOS() {
		dns.RegisterTransport(dnsTransports, C.DNSTypeUDP, newPacketTunnelUDP)
	}
	ctx = box.Context(ctx, inbounds, outbounds, include.EndpointRegistry(),
		dnsTransports, include.ServiceRegistry(), include.CertificateProviderRegistry())
	options, err := json.UnmarshalExtendedContext[option.Options](ctx, data)
	if err == nil && options.Experimental != nil && options.Experimental.ClashAPI != nil {
		// Older saved configurations can still reference the retired UI. Do
		// not serve it or let the core download it after upgrade cleanup.
		clash := options.Experimental.ClashAPI
		clash.ExternalUI = ""
		clash.ExternalUIDownloadURL = ""
		clash.ExternalUIDownloadDetour = ""
	}
	return ctx, options, err
}

// Match libbox's extension pressure monitor, but don't tear down active
// connections when reclaiming memory. Respect an explicitly configured service.
func (platform *mobilePlatform) configurePacketTunnelMemory(options *option.Options) {
	if !platform.hasPacketTunnelPath() {
		return
	}
	for _, svc := range options.Services {
		if svc.Type == C.TypeOOMKiller {
			return
		}
	}
	options.Services = append(options.Services, option.Service{
		Type:    C.TypeOOMKiller,
		Options: &option.OOMKillerServiceOptions{KillerDisabled: true},
	})
}

func (lib embeddedLibrary) New(ctx context.Context, data []byte, emit func(level, line string)) (EmbeddedCoreInstance, error) {
	ctx, options, err := decodeEmbeddedOptions(ctx, data)
	if err != nil {
		return nil, err
	}
	if err := configureDesktopTUNOptions(runtime.GOOS, options.Inbounds); err != nil {
		return nil, err
	}
	if err := configureAckTierTUNOptions(runtime.GOOS, options.Inbounds); err != nil {
		return nil, err
	}
	if err := checkEmbeddedOptions(options); err != nil {
		return nil, err
	}
	var platform *mobilePlatform
	if mobileOS() {
		if err := validateMobileTunnel(options.Inbounds); err != nil {
			return nil, err
		}
		if runtime.GOOS == "ios" {
			for _, inbound := range options.Inbounds {
				if tunOptions, ok := inbound.Options.(*option.TunInboundOptions); ok {
					tunOptions.Stack = "system"
				}
			}
		}
		platform = newMobilePlatform(lib.mobileVPN, lib.mobileSession)
		ctx = singservice.ContextWith[adapter.PlatformInterface](ctx, platform)
		platform.configureRoute(&options)
		platform.configurePacketTunnelMemory(&options)
	}
	if options.Route != nil {
		legacy := hasLegacyManagedRuleSets(options.Route)
		ctx = singservice.ContextWith[rule.RemoteRuleSetResolver](ctx,
			embeddedRuleSetResolver(lib.ruleContent, legacy))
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
		return nil, errors.New("Embedded core logs are collected by Ackwrap and not supported for writing log.output files")
	}
	// Attach after construction; Box.Options.PlatformLogWriter enables the
	// cache and traffic tracker even if neither is configured.
	options.Log.Output = os.DevNull
	options.Log.DisableColor = true
	instance, err := box.New(box.Options{Context: ctx, Options: options, LivePolicy: true})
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
		clashReads:    embeddedClashReads(ctx),
		systemDNS:     planDesktopTUNDNS(runtime.GOOS, options),
		vpn:           platform,
		cachePath:     ruleSetCachePath(options.Experimental),
	}, nil
}

func (instance *embeddedLibraryInstance) Start() error {
	if err := instance.Box.Start(); err != nil {
		return err
	}
	if traffic := singservice.PtrFromContext[trafficcontrol.Manager](instance.ctx); traffic != nil {
		recorder := newTrafficInsightsRecorder(traffic)
		if err := recorder.Start(); err != nil {
			logging.Error("traffic_insights.start", "subscribe traffic events failed: %v", err)
		} else {
			instance.insightsRecorder.Store(recorder)
		}
	}
	return nil
}

func (instance *embeddedLibraryInstance) Close() error {
	if recorder := instance.insightsRecorder.Swap(nil); recorder != nil {
		recorder.Close()
	}
	if instance.systemDNS != nil {
		instance.systemDNS.close()
	}
	err := instance.Box.Close()
	if instance.vpn != nil {
		err = errors.Join(err, instance.vpn.closeTunnel())
	}
	return err
}

func configureDesktopTUNOptions(platform string, inbounds []option.Inbound) error {
	if platform != "windows" && platform != "darwin" {
		return nil
	}
	for index, item := range inbounds {
		inbound, ok := item.Options.(*option.TunInboundOptions)
		if !ok {
			continue
		}
		if inbound.AutoRedirect {
			return fmt.Errorf("inbounds[%d].auto_redirect requires Linux nftables", index)
		}
		// Older generated desktop configs included Linux-only interface
		// exclusions, including the built-in easytier-tun default.
		if item.Tag == "tun-in" && inbound.InterfaceName == "tun0" && inbound.Stack == "system" && inbound.AutoRoute {
			inbound.ExcludeInterface = nil
		}
		if len(inbound.IncludeInterface)+len(inbound.ExcludeInterface) > 0 {
			return fmt.Errorf("inbounds[%d_Other Organiser The TUN interface filter needs Linux", index)
		}
		if len(inbound.IncludeMACAddress)+len(inbound.ExcludeMACAddress) > 0 {
			return fmt.Errorf("inbounds[%d_Other Organiser The TUN MAC address filter requires Linux nftables", index)
		}
		if len(inbound.IncludeUID)+len(inbound.ExcludeUID)+len(inbound.IncludeUIDRange)+len(inbound.ExcludeUIDRange) > 0 {
			return fmt.Errorf("inbounds[%d_Other Organiser The TUN UID filter requires Linux", index)
		}
		if platform != "darwin" {
			continue
		}
		// Older managed snapshots can still carry the generated tun0 name and
		// the originally ineffective strict_route default.
		if item.Tag == "tun-in" && inbound.InterfaceName == "tun0" {
			inbound.InterfaceName = ""
			inbound.StrictRoute = false
		}
		if inbound.InterfaceName != "" && !isAutoNamedTUN("darwin", inbound.InterfaceName) {
			return fmt.Errorf("inbounds[%d]. interface_name should leave space on MacOS or use utun plus numbers", index)
		}
		if inbound.StrictRoute {
			return fmt.Errorf("inbounds[%d...strict_route currently supports Windows and Linux", index)
		}
	}
	return nil
}

func checkEmbeddedOptions(options option.Options) error {
	if options.Experimental != nil && options.Experimental.Debug != nil {
		return errors.New("Embedded core does not allow influence over the entire Ackwrap process")
	}
	if len(options.NetworkNamespaces) > 0 || options.NTP != nil && options.NTP.WriteToSystem {
		return errors.New("Embedded core does not support custom network naming spaces or NTP writing system clocks")
	}
	for _, item := range options.Inbounds {
		if inbound, ok := item.Options.(*option.HTTPMixedInboundOptions); ok && inbound.SetSystemProxy {
			return errors.New("Do not take over system proxy settings from embedded core")
		}
	}
	for _, item := range options.Endpoints {
		switch endpoint := item.Options.(type) {
		case *option.TailscaleEndpointOptions:
			if endpoint.SSHServer != nil && endpoint.SSHServer.Enabled {
				return errors.New("The embedded core does not support Tailscale ssh_server")
			}
		case *option.OpenConnectEndpointOptions:
			if endpoint.CSD != nil && endpoint.CSD.WrapperPath != "" ||
				endpoint.HIP != nil && endpoint.HIP.WrapperPath != "" ||
				endpoint.TNCC != nil && endpoint.TNCC.WrapperPath != "" {
				return errors.New("The embedded core does not support OpenConnect external verification scripts (wrapper_path)")
			}
		}
		if dialer, ok := item.Options.(option.DialerOptionsWrapper); ok {
			dialOptions := dialer.TakeDialerOptions()
			if dialOptions.NetNs != "" || dialOptions.ProtectPath != "" {
				return errors.New("The embedded core does not support netns or protect_path on endpoints")
			}
		}
	}
	for _, item := range options.Outbounds {
		// NaiveProxy constructs TLS inside Cronet, bypassing the core's pin
		// verifier. Don't accept a configuration whose pins would be ignored.
		if naive, ok := item.Options.(*option.NaiveOutboundOptions); ok && naive.TLS != nil &&
			(len(naive.TLS.CertificateSHA256) > 0 || len(naive.TLS.CertificatePublicKeySHA256) > 0) {
			return errors.New("NaiveProxy does not support certificate pinning (tls.certificate_sha256 or tls.certificate_public_key_sha256)")
		}
		if dialer, ok := item.Options.(option.DialerOptionsWrapper); ok {
			dialOptions := dialer.TakeDialerOptions()
			if dialOptions.NetNs != "" || dialOptions.ProtectPath != "" {
				return errors.New("The embedded core does not support netns or protect_path on outbounds")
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
