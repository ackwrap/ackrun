package service

import (
	"context"
	"encoding/json"
	"fmt"
	"net"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"

	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/store"
	"github.com/ackwrap/ackrun/internal/traceroute"
	"github.com/sagernet/sing-box/option"
)

func TestCoreExitIPFailureDetails(t *testing.T) {
	for _, tc := range []struct {
		stage, reason, wantStage, wantReason, message string
		status, upstream                              int
	}{
		{"outbound_connect", "tls_handshake", "outbound_connect", "tls_handshake", "TLS handshake failed", 502, 0},
		{"http_status", "upstream_http_status", "http_status", "upstream_http_status", "HTTP 403", 502, 403},
		{"invalid_response", "", "invalid_response", "invalid_response", "invalid response format", 502, 0},
		{"address_family", "address_family", "address_family", "address_family", "address family", 502, 0},
		{"timeout", "timeout", "timeout", "timeout", "timed out", 504, 0},
	} {
		t.Run(tc.stage, func(t *testing.T) {
			err := describeCoreExitIPFailure(tc.stage, tc.reason, tc.status, tc.upstream)
			details := ExitIPFailureDetails(err)
			want := model.NodeExitIPErrorDetails{Stage: tc.wantStage, Reason: tc.wantReason, CoreStatus: tc.status, UpstreamStatus: tc.upstream}
			if details == nil || *details != want || !strings.Contains(err.Error(), tc.message) {
				t.Fatalf("probe failure = %+v, %v; want %+v", details, err, want)
			}
		})
	}
}

func TestExitIPReturnsNodeMetadataAndGeoFallback(t *testing.T) {
	db, err := store.Open(filepath.Join(t.TempDir(), "ackwrap.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	subscription, err := db.CreateSubscription(&model.SubscriptionRequest{Name: "exit-check", URL: "https://example.invalid/subscription"})
	if err != nil {
		t.Fatal(err)
	}
	if err := db.ReplaceSubscriptionNodes(subscription.ID, []model.ParsedNode{{
		Name: "Target", Type: "socks", Server: "203.0.113.11", ServerPort: 1080,
		RawJSON: `{"type":"socks","server":"203.0.113.11","server_port":1080}`,
	}}); err != nil {
		t.Fatal(err)
	}
	nodes, err := db.ListEnabledNodes()
	if err != nil || len(nodes) != 1 {
		t.Fatalf("enabled nodes: %d, %v", len(nodes), err)
	}
	node := nodes[0]
	if err := db.SetNodeEnabled(node.UID, false); err != nil {
		t.Fatal(err)
	}
	var geoFails atomic.Bool
	geoServer := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		if geoFails.Load() {
			writer.WriteHeader(http.StatusServiceUnavailable)
			return
		}
		if request.URL.Query().Get("q") != "203.0.113.11" {
			t.Errorf("Geo query target = %q", request.URL.Query().Get("q"))
		}
		_ = json.NewEncoder(writer).Encode(map[string]any{
			"location": map[string]any{"country_code": "SG", "country": "Singapore", "city": "Singapore"},
			"company":  map[string]any{"name": "Example ISP"},
		})
	}))
	defer geoServer.Close()
	t.Setenv("NEXTTRACE_MINI_IPAPIIS_BASE", geoServer.URL)

	svc := NewNodeService(db)
	svc.SetCoreExitIPProbe(func(_ context.Context, target model.Node, ipv6 bool) (net.IP, error) {
		if target.UID != node.UID || target.Enabled || target.RawJSON != node.RawJSON || ipv6 {
			t.Fatal("unexpected outbound probe arguments")
		}
		return net.ParseIP("203.0.113.11"), nil
	})
	response, err := svc.ExitIP(t.Context(), node.UID, "")
	if err != nil {
		t.Fatal(err)
	}
	if response == nil || !response.Matched || response.GeoProvider != "ipapi.is" {
		t.Fatalf("response = %+v", response)
	}
	if response.Geo == nil || response.Geo.Country != "新加坡" || response.Geo.Source != "ipapi.is" {
		t.Fatalf("Geo response = %+v", response.Geo)
	}
	geoFails.Store(true)
	svc.localGeoLookup = func(ip net.IP) (traceroute.GeoData, error) {
		if ip.String() != "203.0.113.11" {
			t.Fatalf("local Geo query target = %s", ip)
		}
		return traceroute.GeoData{Country: "新加坡", Source: "geoip.db（本地回退）"}, nil
	}
	response, err = svc.ExitIP(t.Context(), node.UID, "")
	if err != nil {
		t.Fatal(err)
	}
	if response.Geo == nil || response.Geo.Source != "geoip.db（本地回退）" || response.GeoError != "" {
		t.Fatalf("local fallback response = %+v", response)
	}
}

func TestExitIPProbeConfigIncludesOnlyRequiredNodesAndDNS(t *testing.T) {
	db, err := store.Open(filepath.Join(t.TempDir(), "ackwrap.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	sub, err := db.CreateSubscription(&model.SubscriptionRequest{Name: "probe-chain", URL: "https://example.invalid/probe-chain"})
	if err != nil {
		t.Fatal(err)
	}
	upstream := model.ParsedNode{
		Name: "Upstream", Type: "wireguard", Server: "192.0.2.2", ServerPort: 51820,
		RawJSON: `{"type":"wireguard","address":["10.0.0.2/32"],"system":true,"listen_port":1234,"private_key":"AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE=","peers":[{"address":"192.0.2.2","port":51820,"public_key":"AgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgI=","allowed_ips":["0.0.0.0/0"]}]}`,
	}
	upstreamUID := store.StableNodeUID(upstream)
	target := model.ParsedNode{
		Name: "Target", Type: "http", Server: "target.example.invalid", ServerPort: 8443,
		RawJSON: fmt.Sprintf(`{"type":"http","server":"target.example.invalid","server_port":8443,"domain_resolver":"probe-resolver","_ackwrap_chain":{"detour":"group:upstream","identity":"synthetic","groups":[{"id":"group:upstream","type":"selector","outbounds":["node:%s"],"default":"node:%s"}]}}`, upstreamUID, upstreamUID),
	}
	targetUID := store.StableNodeUID(target)
	if err := db.ReplaceSubscriptionNodes(sub.ID, []model.ParsedNode{upstream, target, {
		Name: "Unrelated", Type: "http", Server: "192.0.2.3", ServerPort: 80, RawJSON: "{}",
	}}); err != nil {
		t.Fatal(err)
	}
	if err := db.SetNodeEnabled(upstreamUID, false); err != nil {
		t.Fatal(err)
	}
	dns := NewDNSService(db, nil)
	if _, err := dns.CreateDNSServer(&model.DNSServerRequest{
		Tag: "probe-bootstrap", Enabled: true, ServerType: "udp", Address: "192.0.2.53",
	}); err != nil {
		t.Fatal(err)
	}
	if _, err := dns.CreateDNSServer(&model.DNSServerRequest{
		Tag: "probe-resolver", Enabled: true, ServerType: "https",
		Address: "https://dns-probe.example.invalid/dns-query", AddressResolver: "probe-bootstrap",
	}); err != nil {
		t.Fatal(err)
	}
	if _, err := dns.CreateDNSServer(&model.DNSServerRequest{
		Tag: "unrelated", Enabled: true, ServerType: "https", Address: "https://other.example.invalid/dns-query",
	}); err != nil {
		t.Fatal(err)
	}
	nodes, err := db.ListNodesByUIDs([]string{targetUID})
	if err != nil || len(nodes) != 1 {
		t.Fatalf("stored target: %d, %v", len(nodes), err)
	}
	gen := &ConfigGeneratorService{store: db}
	data, probeTag, err := gen.exitIPProbeConfig(nodes[0])
	if err != nil {
		t.Fatal(err)
	}
	_, config, err := decodeEmbeddedOptions(t.Context(), data)
	if err != nil {
		t.Fatal(err)
	}
	if len(config.Inbounds) != 0 || len(config.Services) != 0 || config.Experimental != nil {
		t.Fatal("isolated probe config includes managed core listeners or services")
	}
	if len(config.Outbounds) != 4 || len(config.Endpoints) != 1 || config.Outbounds[2].Tag != probeTag {
		t.Fatalf("unexpected probe config counts: outbounds %d, endpoints %d", len(config.Outbounds), len(config.Endpoints))
	}
	httpConfig := config.Outbounds[2].Options.(*option.HTTPOutboundOptions)
	group := config.Outbounds[3].Options.(*option.SelectorOutboundOptions)
	endpoint := config.Endpoints[0]
	wg := endpoint.Options.(*option.WireGuardEndpointOptions)
	if httpConfig.Detour != config.Outbounds[3].Tag || group.Default != endpoint.Tag ||
		len(group.Outbounds) != 1 || group.Outbounds[0] != endpoint.Tag || wg.System || wg.ListenPort != 0 {
		t.Fatal("probe did not isolate the disabled WireGuard detour")
	}
	resolverTags := map[string]bool{}
	for _, server := range config.DNS.Servers {
		resolverTags[server.Tag] = true
	}
	if httpConfig.DomainResolver.Server != "probe-resolver" || !resolverTags["probe-resolver"] ||
		!resolverTags["probe-bootstrap"] || resolverTags["unrelated"] {
		t.Fatal("probe did not preserve the named resolver and its bootstrap dependency")
	}
}
