package application

import (
	"bytes"
	"encoding/json"
	"fmt"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strconv"
	"sync/atomic"
	"testing"

	"github.com/ackwrap/ackrun/internal/model"
	"github.com/sagernet/sing-box/common/srs"
	C "github.com/sagernet/sing-box/constant"
	"github.com/sagernet/sing-box/option"
)

func TestEmbeddedRuleSetsStartAndReloadWithoutAckwrapHTTP(t *testing.T) {
	f := newEmbeddedBridgeFixture(t)
	var legacyHits, thirdPartyHits, subscriptionHits atomic.Int32
	loopback := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/third-party.json" && r.Header.Get("X-Fixture-Client") == "external" {
			thirdPartyHits.Add(1)
			_, _ = fmt.Fprint(w, `{"version":3,"rules":[{"domain":["third-party.invalid"]}]}`)
			return
		}
		legacyHits.Add(1)
		w.WriteHeader(http.StatusForbidden)
	}))
	defer loopback.Close()
	t.Setenv("ACKWRAP_LISTEN_ADDR", loopback.Listener.Addr().String())
	t.Setenv("ACKWRAP_API_TOKEN", bridgeAdminToken)
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		subscriptionHits.Add(1)
		_, _ = fmt.Fprint(w, "payload:\n  - '+.subscription.invalid'\n")
	}))
	defer upstream.Close()

	require := func(err error) {
		t.Helper()
		if err != nil {
			t.Fatal(err)
		}
	}
	mixed, clash := reserveEmbeddedTestPort(t), reserveEmbeddedTestPort(t)
	require(f.app.store.SetExperimentalSettings(&model.ExperimentalSettings{
		ClashAPIEnabled: true, ClashAPIPort: strconv.Itoa(clash.Addr().(*net.TCPAddr).Port),
	}))
	require(f.app.store.SetInboundMode("mixed"))
	require(f.app.store.SetProxyMode("rule"))
	require(f.app.store.SetNTPSettings(&model.NTPSettings{}))
	require(f.app.store.SetDNSGlobalSettings(&model.DNSGlobalSettings{Enabled: false}))
	sub, err := f.app.store.CreateRouteRuleSubscription(&model.RouteRuleSubscriptionRequest{
		Name: "Fixture subscription", Enabled: true, Tag: "fixture-subscription", Format: "clash", URL: upstream.URL + "/rules.yaml",
	})
	require(err)
	const geoTag = "geosite-embedded-fixture"
	_, err = f.app.store.CreateRouteRule(&model.RouteRuleRequest{
		Name: "Fixture Geo", Enabled: true, RuleType: "geosite", Values: []string{geoTag}, Outbound: "block",
	})
	require(err)
	geoDir := filepath.Join(f.paths.RulesDir, "geo")
	require(os.MkdirAll(geoDir, 0755))
	var geo bytes.Buffer
	require(srs.Write(&geo, option.PlainRuleSet{Rules: []option.HeadlessRule{{
		Type: C.RuleTypeDefault, DefaultOptions: option.DefaultHeadlessRule{Domain: []string{"geo-fixture.invalid"}},
	}}}, C.RuleSetVersionCurrent))
	require(os.WriteFile(filepath.Join(geoDir, geoTag+".srs"), geo.Bytes(), 0600))

	subPath := fmt.Sprintf("/rules/subscriptions/%d/content", sub.ID)
	geoPath := "/rules/geo/rule-sets/" + geoTag + "/content"
	generated := f.api(http.MethodPost, "/config/generate", model.ConfigGenerateRequest{
		DefaultOutbound: "direct", InboundListen: "127.0.0.1", InboundPort: mixed.Addr().(*net.TCPAddr).Port,
	}, bridgeAdminToken, http.StatusOK)
	var result model.ConfigGenerateResponse
	require(json.Unmarshal(generated, &result))
	if !result.Valid {
		t.Fatalf("configuration did not validate: %s", result.Error)
	}
	if _, active, err := f.paths.ActiveConfigPath(); err != nil || active {
		t.Fatalf("generation changed active config: %v", err)
	}
	f.api(http.MethodPost, "/config/apply", model.ConfigApplyRequest{FileName: "config.json"}, bridgeAdminToken, http.StatusOK)
	if f.app.singbox.IsRunning() || subscriptionHits.Load() != 0 || legacyHits.Load() != 0 {
		t.Fatal("generation or save started the core or fetched rule content")
	}
	saved, err := os.ReadFile(f.paths.ConfigPath)
	require(err)
	if !bytes.Contains(saved, []byte("ackwrap://rules/api/v1"+subPath)) ||
		!bytes.Contains(saved, []byte("ackwrap://rules/api/v1"+geoPath)) ||
		bytes.Contains(saved, []byte("access_token")) || bytes.Contains(saved, []byte(bridgeAdminToken)) {
		t.Fatal("generated rule references must not depend on an API listener or token")
	}

	require(mixed.Close())
	require(clash.Close())
	f.api(http.MethodPost, "/core/start", nil, bridgeAdminToken, http.StatusOK)
	if subscriptionHits.Load() != 1 || legacyHits.Load() != 0 {
		t.Fatalf("startup did not get subscription directly: upstream=%d loopback=%d", subscriptionHits.Load(), legacyHits.Load())
	}
	f.api(http.MethodGet, subPath, nil, "", http.StatusUnauthorized)
	f.api(http.MethodGet, geoPath, nil, "", http.StatusUnauthorized)
	subBody := f.api(http.MethodGet, subPath+"?access_token="+bridgeAdminToken, nil, "", http.StatusOK)
	if !json.Valid(subBody) || !bytes.Contains(subBody, []byte("subscription.invalid")) {
		t.Fatal("external endpoint did not return the converted subscription")
	}
	if body := f.api(http.MethodGet, geoPath, nil, bridgeAdminToken, http.StatusOK); !bytes.Equal(body, geo.Bytes()) {
		t.Fatal("external endpoint did not return the same Geo SRS")
	}

	// Reuse the generated config with prepared legacy references and its
	// original API secret. No Ackwrap HTTP server is available at that port.
	var legacy map[string]any
	require(json.Unmarshal(saved, &legacy))
	route := legacy["route"].(map[string]any)
	for _, raw := range route["rule_set"].([]any) {
		ruleSet := raw.(map[string]any)
		switch ruleSet["tag"] {
		case sub.Tag:
			ruleSet["url"] = loopback.URL + "/api/v1" + subPath + "?access_token=fixture-old"
		case geoTag:
			ruleSet["url"] = loopback.URL + "/api/v1" + geoPath + "?access_token=fixture-old"
		}
	}
	legacy["http_clients"] = append(legacy["http_clients"].([]any), map[string]any{
		"tag": "fixture-external", "headers": map[string]string{"X-Fixture-Client": "external"},
	})
	route["rule_set"] = append(route["rule_set"].([]any), map[string]any{
		"type": "remote", "tag": "third-party", "url": loopback.URL + "/third-party.json", "http_client": "fixture-external",
	})
	f.config(legacy)
	before, err := os.ReadFile(f.paths.ConfigPath)
	require(err)
	f.api(http.MethodPost, "/core/reload-config", nil, bridgeAdminToken, http.StatusOK)
	after, err := os.ReadFile(f.paths.ConfigPath)
	require(err)
	if !bytes.Equal(before, after) || legacyHits.Load() != 0 || thirdPartyHits.Load() != 1 || subscriptionHits.Load() != 1 {
		t.Fatalf("legacy config changed or used the wrong content path: loopback=%d third-party=%d upstream=%d",
			legacyHits.Load(), thirdPartyHits.Load(), subscriptionHits.Load())
	}
	f.api(http.MethodPost, "/core/stop", nil, bridgeAdminToken, http.StatusOK)
}
