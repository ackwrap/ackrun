package embeddedssr

import (
	"context"

	box "github.com/sagernet/sing-box"
	"github.com/sagernet/sing-box/adapter/outbound"
	C "github.com/sagernet/sing-box/constant"
	"github.com/sagernet/sing-box/include"
	"github.com/sagernet/sing-box/option"
	"github.com/sagernet/sing/common/json"
)

// New decodes the configuration and constructs a sing-box instance with the
// Ackwrap SSR outbound. The caller owns starting and closing the instance.
func New(ctx context.Context, config []byte) (*box.Box, error) {
	registry := include.OutboundRegistry()
	outbound.Register(registry, C.TypeShadowsocksR, newSSROutbound)
	return newBox(ctx, config, registry)
}

func newBox(ctx context.Context, config []byte, registry *outbound.Registry) (*box.Box, error) {
	ctx = box.Context(ctx, include.InboundRegistry(), registry, include.EndpointRegistry(),
		include.DNSTransportRegistry(), include.ServiceRegistry(), include.CertificateProviderRegistry())
	options, err := json.UnmarshalExtendedContext[option.Options](ctx, config)
	if err != nil {
		return nil, err
	}
	return box.New(box.Options{Context: ctx, Options: options})
}
