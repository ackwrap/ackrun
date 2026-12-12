package service

import (
	"bytes"
	"context"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/ackwrap/ackrun/internal/model"
	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/common/srs"
	"github.com/sagernet/sing-box/option"
	boxjson "github.com/sagernet/sing/common/json"
)

func TestPlatformSubscriptionProcessCache(t *testing.T) {
	const source = `{"version":3,"rules":[{"type":"logical","mode":"or","rules":[
		{"process_name":"desktop-app"},{"domain":"keep.invalid"}]}]}`
	decoded, err := boxjson.UnmarshalExtended[option.PlainRuleSetCompat]([]byte(source))
	if err != nil {
		t.Fatal(err)
	}
	var binary bytes.Buffer
	if err := srs.Write(&binary, decoded.Options, decoded.Version); err != nil {
		t.Fatal(err)
	}
	for format, data := range map[string][]byte{"source": []byte(source), "binary": binary.Bytes()} {
		t.Run(format, func(t *testing.T) {
			svc, db := geoSourceTestService(t)
			upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				_, _ = w.Write(data)
			}))
			defer upstream.Close()
			sub, err := db.CreateRouteRuleSubscription(&model.RouteRuleSubscriptionRequest{
				Name: "Fixture", Enabled: true, Tag: "fixture", Format: format, URL: upstream.URL,
			})
			if err != nil {
				t.Fatal(err)
			}
			config := func(url string) []byte {
				return fmt.Appendf(nil, `{"experimental":{"cache_file":{"enabled":true,"path":%q}},
					"route":{"rules":[{"rule_set":"fixture","action":"reject"}],
					"rule_set":[{"tag":"fixture","type":"remote","format":%q,"url":%q}]}}`,
					filepath.Join(svc.paths.DataDir, "cache.db"), format, url)
			}
			desktop := routeRuleSubscriptionContentURL(embeddedRuleSetBaseURL, sub.ID)
			_, options, err := decodeEmbeddedOptions(t.Context(), config(desktop))
			if err != nil {
				t.Fatal(err)
			}
			configurePlatformSubscriptions(options.Route, false)
			router := options.Route.RuleSet[0].RemoteOptions.URL
			for i, url := range []string{desktop, router, desktop} {
				set, stop := startEmbeddedTestRuleSet(t, svc, config(url), "fixture", nil)
				if set.Metadata().ContainsProcessRule != (i != 1) || !set.Match(&adapter.InboundContext{Domain: "keep.invalid"}) {
					t.Fatalf("wrong process or domain policy on load %d", i)
				}
				stop()
			}
			cached, _, err := svc.SubscriptionContent(t.Context(), sub.ID)
			if err != nil || !bytes.Equal(cached, data) {
				t.Fatalf("the shared subscription was modified: %v", err)
			}
		})
	}
}

func TestEmbeddedRuleSetResolverOnlyHandlesManagedRefs(t *testing.T) {
	var legacyRoute option.RouteOptions
	legacyRoute.Rules = []option.Rule{{Type: "default", DefaultOptions: option.DefaultRule{
		RawDefaultRule: option.RawDefaultRule{Inbound: []string{"tun-in"}, ProcessName: []string{"ackwrap", "ackwrap.exe"}},
	}}}
	legacyURL := "http://127.0.0.1:27080/api/v1/rules/subscriptions/3/content?access_token=old"
	for _, test := range []struct {
		name, tag, url string
		managed        bool
		options        option.RemoteRuleSet
		handles, fails bool
	}{
		{name: "internal", url: routeRuleSubscriptionContentURL(embeddedRuleSetBaseURL, 3), handles: true},
		{name: "pre-client legacy", url: legacyURL, managed: hasLegacyManagedRuleSets(&legacyRoute), handles: true},
		{name: "same path unmanaged", url: legacyURL},
		{name: "same path external origin", url: "https://third-party.invalid/api/v1/rules/subscriptions/3/content", managed: true},
		{name: "other loopback rule", url: "http://127.0.0.1:27080/third-party.json", managed: true},
		{name: "explicit request options", url: legacyURL, managed: true, options: option.RemoteRuleSet{HTTPClient: &option.HTTPClientOptions{Tag: "custom"}}},
		{name: "legacy Geo tag mismatch", tag: "other", url: "http://127.0.0.1:27080/api/v1/rules/geo/rule-sets/geosite-cn/content", managed: true},
		{name: "internal token rejected", url: routeRuleSubscriptionContentURL(embeddedRuleSetBaseURL, 3) + "?access_token=no", fails: true},
		{name: "unknown internal path", url: "ackwrap://rules/unrecognized", fails: true},
	} {
		t.Run(test.name, func(t *testing.T) {
			load, err := embeddedRuleSetResolver(nil, test.managed)(test.tag, test.url, test.options)
			if (err != nil) != test.fails || (load != nil) != test.handles {
				t.Fatalf("handled=%t error=%v", load != nil, err)
			}
		})
	}
}

func TestEmbeddedRuleSetRefreshUsesCurrentCacheAndKeepsValidRules(t *testing.T) {
	svc, db := geoSourceTestService(t)
	var content atomic.Value
	var block atomic.Bool
	waiting, canceled, release := make(chan struct{}, 1), make(chan struct{}, 1), make(chan struct{})
	const initial = `{"version":3,"rules":[{"domain":["initial.invalid"]}]}`
	const updated = `{"version":3,"rules":[{"domain":["updated.invalid"]}]}`
	content.Store(initial)
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if block.Load() {
			select {
			case waiting <- struct{}{}:
			default:
			}
			select {
			case <-r.Context().Done():
				select {
				case canceled <- struct{}{}:
				default:
				}
			case <-release:
			}
			return
		}
		_, _ = fmt.Fprint(w, content.Load().(string))
	}))
	defer upstream.Close()
	defer close(release)
	sub, err := db.CreateRouteRuleSubscription(&model.RouteRuleSubscriptionRequest{
		Name: "Fixture", Enabled: true, Tag: "fixture", Format: "source", URL: upstream.URL,
	})
	if err != nil {
		t.Fatal(err)
	}
	config := fmt.Appendf(nil, `{
		"experimental":{"cache_file":{"enabled":true,"path":%q}},
		"outbounds":[{"type":"direct","tag":"direct"}],
		"route":{"final":"direct","rules":[{"rule_set":"fixture","action":"reject"}],
			"rule_set":[{"tag":"fixture","type":"remote","format":"source","update_interval":"100ms","url":%q}]}
	}`, filepath.Join(svc.paths.DataDir, "core-cache.db"), routeRuleSubscriptionContentURL(embeddedRuleSetBaseURL, sub.ID))
	failures := make(chan struct{}, 1)
	start := func() (adapter.RuleSet, func()) {
		t.Helper()
		return startEmbeddedTestRuleSet(t, svc, config, "fixture", func(_, line string) {
			if strings.Contains(line, "fetch rule-set fixture:") {
				select {
				case failures <- struct{}{}:
				default:
				}
			}
		})
	}
	rules, stop := start()
	defer stop()
	if !rules.Match(&adapter.InboundContext{Domain: "initial.invalid"}) {
		t.Fatal("initial subscription was not loaded")
	}
	old, err := db.GetRouteRuleSubscription(sub.ID)
	if err != nil || old == nil || old.CachedPath == "" {
		t.Fatalf("no initial subscription cache: %v", err)
	}
	content.Store(updated)
	svc.runRuleSubscriptionSync(sub.ID)
	if _, err := os.Stat(old.CachedPath); !os.IsNotExist(err) {
		t.Fatalf("sync did not replace the cache file: %v", err)
	}
	waitRuleSetMatch(t, rules, "updated.invalid")
	if rules.Match(&adapter.InboundContext{Domain: "initial.invalid"}) {
		t.Fatal("old rule was not replaced")
	}

	// Ackwrap persists the downloaded JSON, but sing-box rejects the
	// unsupported version and must not replace its last valid rules/cache.
	content.Store(`{"version":255,"rules":[]}`)
	svc.runRuleSubscriptionSync(sub.ID)
	select {
	case <-failures:
	case <-time.After(5 * time.Second):
		t.Fatal("periodic refresh did not reject invalid content")
	}
	if !rules.Match(&adapter.InboundContext{Domain: "updated.invalid"}) {
		t.Fatal("failed refresh discarded valid rules")
	}
	stop()
	restarted, stopRestarted := start()
	defer stopRestarted()
	if !restarted.Match(&adapter.InboundContext{Domain: "updated.invalid"}) {
		t.Fatal("start did not restore the core's last valid rule-set cache")
	}
	bad, err := db.GetRouteRuleSubscription(sub.ID)
	if err != nil || bad == nil || bad.CachedPath == "" {
		t.Fatalf("unexpected subscription cache: %v", err)
	}
	block.Store(true)
	if err := os.Remove(bad.CachedPath); err != nil {
		t.Fatal(err)
	}
	select {
	case <-waiting:
	case <-time.After(5 * time.Second):
		t.Fatal("refresh did not try to refill the missing subscription cache")
	}
	stopRestarted()
	select {
	case <-canceled:
	case <-time.After(5 * time.Second):
		t.Fatal("closing the instance did not cancel its upstream rule request")
	}
}

func TestEmbeddedRuleSetLoadsRetainedGeoSnapshot(t *testing.T) {
	svc, _ := geoSourceTestService(t)
	var old model.GeoAsset
	for i := 20; i <= 22; i++ {
		asset := model.GeoAsset{Type: "geosite", Source: model.GeoSourceLoyalsoldier}
		data := bytes.ReplaceAll(geoTestSiteDAT(), []byte("exact.example"), fmt.Appendf(nil, "geo%d.example", i))
		path, err := svc.cacheGeoDatabase(&asset, data)
		if err != nil {
			t.Fatal(err)
		}
		asset.LocalPath = path
		stamp := time.Unix(1_700_000_000+int64(i), 0)
		if err := os.Chtimes(path, stamp, stamp); err != nil {
			t.Fatal(err)
		}
		if i == 20 {
			old = asset
		}
	}
	if _, err := os.Stat(old.LocalPath); !os.IsNotExist(err) {
		t.Fatalf("fixture snapshot was not pruned: %v", err)
	}
	const tag = "geosite-cn"
	ref := generatedGeoRuleSetContentURL(embeddedRuleSetBaseURL, tag) +
		"?source=loyalsoldier&format=binary&version=" + geoAssetVersion(old)
	config := fmt.Appendf(nil, `{
		"outbounds":[{"type":"direct","tag":"direct"}],
		"route":{"final":"direct","rules":[{"rule_set":%q,"action":"reject"}],
			"rule_set":[{"tag":%q,"type":"remote","format":"binary","url":%q}]}
	}`, tag, tag, ref)
	rules, stop := startEmbeddedTestRuleSet(t, svc, config, tag, nil)
	defer stop()
	if !rules.Match(&adapter.InboundContext{Domain: "geo22.example"}) ||
		rules.Match(&adapter.InboundContext{Domain: "geo20.example"}) {
		t.Fatal("loaded Geo SRS does not match the retained same-source snapshot")
	}
}

func startEmbeddedTestRuleSet(t *testing.T, svc *RouteRuleService, config []byte, tag string, emit func(string, string)) (adapter.RuleSet, func()) {
	t.Helper()
	ctx, cancel := context.WithCancel(t.Context())
	instance, err := (embeddedLibrary{ruleContent: svc}).New(ctx, config, emit)
	if err != nil {
		cancel()
		t.Fatal(err)
	}
	stop := sync.OnceFunc(func() {
		cancel()
		if err := instance.Close(); err != nil {
			t.Error(err)
		}
	})
	t.Cleanup(stop)
	if err := instance.Start(); err != nil {
		t.Fatal(err)
	}
	rules, ok := instance.(*embeddedLibraryInstance).Router().RuleSet(tag)
	if !ok {
		t.Fatalf("missing live rule set %s", tag)
	}
	return rules, stop
}

func waitRuleSetMatch(t *testing.T, rules adapter.RuleSet, domain string) {
	t.Helper()
	timeout := time.NewTimer(5 * time.Second)
	defer timeout.Stop()
	tick := time.NewTicker(25 * time.Millisecond)
	defer tick.Stop()
	for !rules.Match(&adapter.InboundContext{Domain: domain}) {
		select {
		case <-timeout.C:
			t.Fatalf("periodic refresh never loaded %s", domain)
		case <-tick.C:
		}
	}
}
