package service

import (
	"context"
	"encoding/json"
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
)

func TestCoreExitIPFailureDetails(t *testing.T) {
	for _, tc := range []struct {
		stage, reason, wantStage, wantReason, message string
		status, upstream                              int
	}{
		{"outbound_connect", "tls_handshake", "outbound_connect", "tls_handshake", "TLS 握手失败", 502, 0},
		{"http_status", "upstream_http_status", "http_status", "upstream_http_status", "HTTP 403", 502, 403},
		{"invalid_response", "", "invalid_response", "invalid_response", "响应格式无效", 502, 0},
		{"address_family", "address_family", "address_family", "address_family", "地址族", 502, 0},
		{"timeout", "timeout", "timeout", "timeout", "检测超时", 504, 0},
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
	expectedTag := buildNodeOutboundTags(nodes)[node.UID]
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
	svc.SetCoreExitIPProbe(func(_ context.Context, tag, uid string, ipv6 bool) (net.IP, error) {
		if tag != expectedTag || uid != node.UID || ipv6 {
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

func TestLoadedNodeOutboundMatch(t *testing.T) {
	instance, err := NewEmbeddedCore().New(t.Context(), []byte(`{
		"outbounds":[
			{"type":"direct","tag":"Original-1234567890abcdef"},
			{"type":"direct","tag":"A-aaaaaaaaaaaaaaaa"},
			{"type":"direct","tag":"B-aaaaaaaaaaaaaaaa"},
			{"type":"direct","tag":"Other-87654321"}
		]
	}`), nil)
	if err != nil {
		t.Fatal(err)
	}
	defer instance.Close()
	core := instance.(*embeddedLibraryInstance)
	for _, tc := range []struct{ tag, uid, want, reason string }{
		{"Renamed-1234567890abcdef", "1234567890abcdef", "Original-1234567890abcdef", ""},
		{"A-aaaaaaaaaaaaaaaa", "aaaaaaaaaaaaaaaa", "A-aaaaaaaaaaaaaaaa", ""},
		{"Renamed-aaaaaaaaaaaaaaaa", "aaaaaaaaaaaaaaaa", "", "multiple_matches"},
		{"Renamed-8765432187654321", "8765432187654321", "", "node_not_loaded"},
	} {
		t.Run(tc.tag, func(t *testing.T) {
			outbound, err := loadedNodeOutbound(core.Outbound(), core.Endpoint(), tc.tag, tc.uid)
			if tc.reason != "" {
				details := ExitIPFailureDetails(err)
				if outbound != nil || details == nil || details.Stage != "active_outbound" || details.Reason != tc.reason {
					t.Fatalf("active outbound = %v, details = %+v, want %s", outbound, details, tc.reason)
				}
			} else if err != nil || outbound == nil || outbound.Tag() != tc.want {
				t.Fatalf("active outbound = %v, error = %v, want %q", outbound, err, tc.want)
			}
		})
	}
}
