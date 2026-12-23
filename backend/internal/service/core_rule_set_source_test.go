package service

import (
	"bytes"
	"context"
	"errors"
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
	singservice "github.com/sagernet/sing/service"
)

func subscriptionTestFormats(t *testing.T, source string) map[string][]byte {
	t.Helper()
	decoded, err := boxjson.UnmarshalExtended[option.PlainRuleSetCompat]([]byte(source))
	if err != nil {
		t.Fatal(err)
	}
	var binary bytes.Buffer
	if err := srs.Write(&binary, decoded.Options, decoded.Version); err != nil {
		t.Fatal(err)
	}
	return map[string][]byte{"source": []byte(source), "binary": binary.Bytes()}
}

func startSubscriptionTestCore(t *testing.T, content *RouteRuleService, data []byte, openWrt bool) *SingboxService {
	t.Helper()
	core := newEmbeddedServiceFixture(t, string(data), NewEmbeddedCore())
	core.SetRuleSetContentService(content)
	core.dnsmasqSupported = func() bool { return openWrt }
	t.Cleanup(func() { _, _ = core.Shutdown() })
	if _, err := core.Start(); err != nil {
		t.Fatal(err)
	}
	return core
}

func TestPlatformSubscriptionProcessCache(t *testing.T) {
	t.Parallel()
	const source = `{"version":3,"rules":[{"type":"logical","mode":"or","rules":[
		{"process_name":"desktop-app"},{"domain":"keep.invalid"}]}]}`
	for format, data := range subscriptionTestFormats(t, source) {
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
			input := config(routeRuleSubscriptionContentURL(embeddedRuleSetBaseURL, sub.ID))
			for i, openWrt := range []bool{false, true, false} {
				core := startSubscriptionTestCore(t, svc, input, openWrt)
				set, ok := core.embeddedRun.instance.(*embeddedLibraryInstance).Router().RuleSet("fixture")
				if !ok || set.Metadata().ContainsProcessRule == openWrt || !set.Match(&adapter.InboundContext{Domain: "keep.invalid"}) {
					t.Fatalf("wrong process or domain policy on load %d", i)
				}
				if !bytes.Equal(core.embeddedRun.snapshot.Data, input) {
					t.Fatal("the runtime URL leaked into the portable snapshot")
				}
				if _, err := core.Shutdown(); err != nil {
					t.Fatal(err)
				}
			}
			cached, _, err := svc.SubscriptionContent(t.Context(), sub.ID)
			if err != nil || !bytes.Equal(cached, data) {
				t.Fatalf("the shared subscription was modified: %v", err)
			}
		})
	}
}

func TestPlatformSubscriptionInversion(t *testing.T) {
	t.Parallel()
	for _, test := range []struct {
		name, source string
		keepDomain   bool
	}{
		{"process-only", `{"version":3,"rules":[{"process_path":"/bin/desktop-app"}]}`, false},
		{"mixed", `{"version":3,"rules":[{"type":"logical","mode":"or","rules":[
			{"process_path_regex":"desktop-app"},{"domain":"keep.invalid"}]}]}`, true},
	} {
		for format, data := range subscriptionTestFormats(t, test.source) {
			t.Run(test.name+"/"+format, func(t *testing.T) {
				svc, db := geoSourceTestService(t)
				server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
					_, _ = w.Write(data)
				}))
				defer server.Close()
				sub, err := db.CreateRouteRuleSubscription(&model.RouteRuleSubscriptionRequest{
					Name: "Fixture", Enabled: true, Tag: "fixture", Format: format, URL: server.URL,
				})
				if err != nil {
					t.Fatal(err)
				}
				config := fmt.Appendf(nil, `{"route":{"rule_set":[{"tag":"fixture","type":"remote","format":%q,"url":%q}],
					"rules":[{"rule_set":"fixture","invert":true,"action":"reject"},
					{"type":"logical","mode":"and","invert":true,"rules":[{"rule_set":["fixture"]}],"action":"reject"},
					{"rule_set":"fixture","action":"reject"}]},
					"dns":{"servers":[{"type":"local","tag":"local"}],"rules":[
					{"rule_set":"fixture","invert":true,"action":"predefined","answer":["test.invalid. 60 IN A 192.0.2.1"]},
					{"domain":"test.invalid","action":"predefined","answer":["test.invalid. 60 IN A 192.0.2.2"]}]}}`,
					format, routeRuleSubscriptionContentURL(embeddedRuleSetBaseURL, sub.ID))
				core := startSubscriptionTestCore(t, svc, config, true)
				instance := core.embeddedRun.instance.(*embeddedLibraryInstance)
				rules := instance.Router().Rules()
				if len(rules) != 1 || rules[0].Match(&adapter.InboundContext{Domain: "other.invalid"}) ||
					rules[0].Match(&adapter.InboundContext{Domain: "keep.invalid"}) != test.keepDomain {
					t.Fatal("inversion widened a match or lost the independent positive reference")
				}
				dns := singservice.FromContext[adapter.DNSRouter](instance.ctx)
				answer, err := dns.Lookup(t.Context(), "test.invalid", adapter.DNSQueryOptions{})
				if err != nil || len(answer) != 1 || answer[0].String() != "192.0.2.2" {
					t.Fatalf("unexpected answer after filtering: %v %v", answer, err)
				}
				if !bytes.Equal(core.embeddedRun.snapshot.Data, config) {
					t.Fatal("platform filtering changed the portable snapshot")
				}
			})
		}
	}
}

func TestPlatformSubscriptionTagTemplate(t *testing.T) {
	content, db := geoSourceTestService(t)
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/mixed" {
			_, _ = fmt.Fprint(w, `{"version":3,"rules":[{"process_name":"desktop-app"},{"domain":"mixed.invalid"}]}`)
			return
		}
		_, _ = fmt.Fprint(w, `{"version":3,"rules":[{"domain":"clean.invalid"}]}`)
	}))
	defer server.Close()
	create := func(name string) string {
		t.Helper()
		sub, err := db.CreateRouteRuleSubscription(&model.RouteRuleSubscriptionRequest{
			Name: name, Tag: name, Enabled: true, Format: "source", URL: server.URL + "/" + name,
		})
		if err != nil {
			t.Fatal(err)
		}
		return fmt.Sprint(sub.ID)
	}
	mixed, clean := create("mixed"), create("clean")
	config := fmt.Appendf(nil, `{"route":{"rule_set":[{"type":"remote","format":"source","tag":[%q,%q],
		"url":"ackwrap://rules/api/v1/rules/subscriptions/{tag}/content"}],"rules":[
		{"rule_set":%q,"invert":true,"action":"reject"},{"rule_set":%q,"action":"reject"},
		{"rule_set":%q,"invert":true,"action":"reject"}]}}`, mixed, clean, mixed, mixed, clean)
	core := startSubscriptionTestCore(t, content, config, true)
	router := core.embeddedRun.instance.(*embeddedLibraryInstance).Router()
	rules := router.Rules()
	if len(rules) != 2 || router.NeedFindProcess() ||
		!rules[0].Match(&adapter.InboundContext{Domain: "mixed.invalid"}) ||
		rules[1].Match(&adapter.InboundContext{Domain: "clean.invalid"}) ||
		!rules[1].Match(&adapter.InboundContext{Domain: "other.invalid"}) {
		t.Fatal("the expanded subscription tags did not receive independent policies")
	}
}

func TestPlatformSubscriptionInvertedRefresh(t *testing.T) {
	t.Parallel()
	svc, db := geoSourceTestService(t)
	var content atomic.Value
	content.Store(`{"version":3,"rules":[{"domain":"keep.invalid"}]}`)
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		_, _ = fmt.Fprint(w, content.Load().(string))
	}))
	defer server.Close()
	sub, err := db.CreateRouteRuleSubscription(&model.RouteRuleSubscriptionRequest{
		Name: "Fixture", Enabled: true, Tag: "fixture", Format: "source", URL: server.URL,
	})
	if err != nil {
		t.Fatal(err)
	}
	config := fmt.Appendf(nil, `{"experimental":{"cache_file":{"enabled":true,"path":%q}},
		"route":{"rule_set":[{"type":"remote","format":"source","tag":"fixture","url":%q,"update_interval":"100ms"}],
		"rules":[{"type":"logical","mode":"or","invert":true,"rules":[{"rule_set":"fixture"}],"action":"reject"}]}}`,
		filepath.Join(svc.paths.DataDir, "cache.db"), routeRuleSubscriptionContentURL(embeddedRuleSetBaseURL, sub.ID))
	core := startSubscriptionTestCore(t, svc, config, true)
	check := func() {
		t.Helper()
		rules := core.embeddedRun.instance.(*embeddedLibraryInstance).Router().Rules()
		if len(rules) != 1 || rules[0].Match(&adapter.InboundContext{Domain: "keep.invalid"}) ||
			!rules[0].Match(&adapter.InboundContext{Domain: "other.invalid"}) {
			t.Fatal("lost the original domain-only inversion")
		}
	}
	check()
	content.Store(`{"version":3,"rules":[{"process_name":"desktop-app"}]}`)
	svc.runRuleSubscriptionSync(sub.ID)
	waitForTestCondition(t, func() bool {
		for _, entry := range core.coreLogs.List(20) {
			if strings.Contains(entry.Line, errInvertedProcessSubscription.Error()) {
				return true
			}
		}
		return false
	}, "a refresh that would broaden the inverted rule was not rejected")
	check()
	reloadTestRules(t, core, string(config))
	if rules := core.embeddedRun.instance.(*embeddedLibraryInstance).Router().Rules(); len(rules) != 0 {
		t.Fatal("reload retained the unsafe inversion")
	}
	content.Store(`{"version":3,"rules":[{"domain":"keep.invalid"}]}`)
	svc.runRuleSubscriptionSync(sub.ID)
	reloadTestRules(t, core, string(config))
	check()
}

func TestPlatformSubscriptionGuardedCacheRecovery(t *testing.T) {
	t.Parallel()
	for format, data := range subscriptionTestFormats(t, `{"version":3,"rules":[{"domain":"keep.invalid"}]}`) {
		for _, damage := range []string{"missing", "corrupt"} {
			t.Run(format+"/"+damage, func(t *testing.T) {
				content, db := geoSourceTestService(t)
				var requests atomic.Int32
				server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
					if requests.Add(1) > 1 {
						w.WriteHeader(http.StatusServiceUnavailable)
						return
					}
					_, _ = w.Write(data)
				}))
				defer server.Close()
				sub, err := db.CreateRouteRuleSubscription(&model.RouteRuleSubscriptionRequest{
					Name: "Fixture", Enabled: true, Tag: "fixture", Format: format, URL: server.URL,
				})
				if err != nil {
					t.Fatal(err)
				}
				cacheID := ""
				if format == "binary" {
					cacheID = "default"
				}
				config := fmt.Appendf(nil, `{"experimental":{"cache_file":{"enabled":true,"cache_id":%q,"path":%q}},
					"route":{"rule_set":[{"type":"remote","format":%q,"tag":"fixture","url":%q}],
					"rules":[{"type":"logical","mode":"or","invert":true,"rules":[{"rule_set":"fixture"}],"action":"reject"}]}}`,
					cacheID, filepath.Join(content.paths.DataDir, "cache.db"), format, routeRuleSubscriptionContentURL(embeddedRuleSetBaseURL, sub.ID))
				core := startSubscriptionTestCore(t, content, config, true)
				first := core.embeddedRun
				cached, err := db.GetRouteRuleSubscription(sub.ID)
				if err != nil || cached == nil || cached.CachedPath == "" {
					t.Fatalf("missing subscription cache: %v", err)
				}
				if damage == "missing" {
					err = os.Remove(cached.CachedPath)
				} else {
					err = os.WriteFile(cached.CachedPath, []byte("broken"), 0600)
				}
				if err != nil {
					t.Fatal(err)
				}
				reloadTestRules(t, core, string(config))
				if core.embeddedRun != first {
					t.Fatal("unchanged guarded rules restarted the core")
				}
				if _, err := core.Stop(); err != nil {
					t.Fatal(err)
				}
				if _, err := core.Start(); err != nil {
					t.Fatalf("cold restart with guarded cache: %v", err)
				}
				rules := core.embeddedRun.instance.(*embeddedLibraryInstance).Router().Rules()
				if len(rules) != 1 || rules[0].Match(&adapter.InboundContext{Domain: "keep.invalid"}) ||
					!rules[0].Match(&adapter.InboundContext{Domain: "other.invalid"}) {
					t.Fatal("the guarded inversion did not retain its original matches")
				}
				if requests.Load() != 1 || !bytes.Equal(core.embeddedRun.snapshot.Data, config) {
					t.Fatal("recovery contacted upstream or modified the portable snapshot")
				}
			})
		}
	}
}

func TestPlatformSubscriptionRejectsUnverifiedCache(t *testing.T) {
	t.Parallel()
	content, db := geoSourceTestService(t)
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		_, _ = fmt.Fprint(w, `{"version":3,"rules":[{"domain":"keep.invalid"},{"process_name":"desktop-app"}]}`)
	}))
	defer server.Close()
	sub, err := db.CreateRouteRuleSubscription(&model.RouteRuleSubscriptionRequest{
		Name: "Fixture", Enabled: true, Tag: "fixture", Format: "source", URL: server.URL,
	})
	if err != nil {
		t.Fatal(err)
	}
	config := fmt.Appendf(nil, `{"experimental":{"cache_file":{"enabled":true,"path":%q}},
		"route":{"rule_set":[{"type":"remote","format":"source","tag":"fixture","url":%q}],
		"rules":[{"rule_set":"fixture","action":"reject"}]}}`,
		filepath.Join(content.paths.DataDir, "cache.db"), routeRuleSubscriptionContentURL(embeddedRuleSetBaseURL, sub.ID))
	core := startSubscriptionTestCore(t, content, config, true)
	cached, err := db.GetRouteRuleSubscription(sub.ID)
	if err != nil || cached == nil {
		t.Fatalf("missing subscription: %v", err)
	}
	if err := os.WriteFile(cached.CachedPath, []byte(`{"version":255,"rules":[]}`), 0600); err != nil {
		t.Fatal(err)
	}
	inverted := bytes.Replace(config, []byte(`"action":"reject"`), []byte(`"invert":true,"action":"reject"`), 1)
	if err := os.WriteFile(core.paths.ConfigPath, inverted, 0600); err != nil {
		t.Fatal(err)
	}
	first := core.embeddedRun
	for _, running := range []bool{true, false} {
		if !running {
			if _, err := core.Stop(); err != nil {
				t.Fatal(err)
			}
		}
		if _, err := core.ReloadConfig(); err == nil || !strings.Contains(err.Error(), "cannot verify inverted subscription") {
			t.Fatalf("accepted a filtered cache or invalid source (running=%t): %v", running, err)
		}
		if running && core.embeddedRun != first {
			t.Fatal("failed preflight displaced a healthy core")
		}
	}
}

func TestPlatformSubscriptionCheckCanceledOnShutdown(t *testing.T) {
	content, db := geoSourceTestService(t)
	entered, release := make(chan struct{}), make(chan struct{})
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		close(entered)
		select {
		case <-r.Context().Done():
		case <-release:
		}
	}))
	defer server.Close()
	defer close(release)
	sub, err := db.CreateRouteRuleSubscription(&model.RouteRuleSubscriptionRequest{
		Name: "Fixture", Enabled: true, Tag: "fixture", Format: "source", URL: server.URL,
	})
	if err != nil {
		t.Fatal(err)
	}
	// Legacy managed references must take the same guarded path.
	config := fmt.Sprintf(`{"route":{"default_http_client":%q,
		"rule_set":[{"type":"remote","format":"source","tag":"fixture","url":%q}],
		"rules":[{"rule_set":"fixture","invert":true,"action":"reject"}]}}`,
		defaultRuleSetHTTPClientTag, routeRuleSubscriptionContentURL("http://127.0.0.1:8080", sub.ID))
	core := newEmbeddedServiceFixture(t, config, NewEmbeddedCore())
	core.SetRuleSetContentService(content)
	core.dnsmasqSupported = func() bool { return true }
	done := make(chan error, 1)
	go func() { _, err := core.Start(); done <- err }()
	select {
	case <-entered:
	case err := <-done:
		t.Fatalf("did not check legacy subscription: %v", err)
	case <-time.After(5 * time.Second):
		t.Fatal("no subscription request")
	}
	core.BeginShutdown()
	select {
	case err := <-done:
		if !errors.Is(err, context.Canceled) || core.IsRunning() {
			t.Fatalf("canceled start: %v", err)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("shutdown blocked on subscription preflight")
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
	t.Parallel()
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
	// Point the fixture at a missing file. The restarted instance may still
	// have the old path open for refresh, which prevents deletion on Windows.
	if _, err := db.UpdateRouteRuleSubscriptionSyncResult(sub.ID, bad.CachedPath+".missing"); err != nil {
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
	t.Parallel()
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

func TestPlatformSubscriptionGuardedCachePathNormalization(t *testing.T) {
	t.Run("normalize and compare paths", func(t *testing.T) {
		dir := t.TempDir()
		subDir := filepath.Join(dir, "sub")
		if err := os.MkdirAll(subDir, 0700); err != nil {
			t.Fatal(err)
		}
		clean := filepath.Join(dir, "cache.db")
		if err := os.WriteFile(clean, []byte("x"), 0600); err != nil {
			t.Fatal(err)
		}
		unclean := subDir + string(os.PathSeparator) + ".." + string(os.PathSeparator) + "cache.db"
		got := ruleSetCachePath(&option.ExperimentalOptions{CacheFile: &option.CacheFileOptions{Enabled: true, Path: unclean}})
		if got != clean {
			t.Fatalf("ruleSetCachePath(%q) = %q, want %q", unclean, got, clean)
		}
		if sameFilePath("", clean) || sameFilePath(clean, "") {
			t.Fatal("empty path matched a non-empty cache path")
		}
		if !sameFilePath(clean, clean) {
			t.Fatal("identical paths did not match")
		}
		link := filepath.Join(dir, "cache-link.db")
		if err := os.Symlink(clean, link); err == nil {
			if !sameFilePath(clean, link) {
				t.Fatal("sameFilePath failed to match symlink to cache file")
			}
		}
	})

	content, db := geoSourceTestService(t)
	var requests atomic.Int32
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		if requests.Add(1) > 1 {
			w.WriteHeader(http.StatusServiceUnavailable)
			return
		}
		_, _ = fmt.Fprint(w, `{"version":3,"rules":[{"domain":"keep.invalid"}]}`)
	}))
	defer server.Close()
	sub, err := db.CreateRouteRuleSubscription(&model.RouteRuleSubscriptionRequest{
		Name: "Fixture", Enabled: true, Tag: "fixture", Format: "source", URL: server.URL,
	})
	if err != nil {
		t.Fatal(err)
	}
	subURL := routeRuleSubscriptionContentURL(embeddedRuleSetBaseURL, sub.ID)
	makeConfig := func(cachePath string) []byte {
		cacheField := `"enabled":true`
		if cachePath != "" {
			cacheField = fmt.Sprintf(`"enabled":true,"path":%q`, cachePath)
		}
		return fmt.Appendf(nil, `{"experimental":{"cache_file":{%s}},
			"route":{"rule_set":[{"type":"remote","format":"source","tag":"fixture","url":%q}],
			"rules":[{"type":"logical","mode":"or","invert":true,"rules":[{"rule_set":"fixture"}],"action":"reject"}]}}`,
			cacheField, subURL)
	}

	subDir := filepath.Join(content.paths.DataDir, "nested")
	if err := os.MkdirAll(subDir, 0700); err != nil {
		t.Fatal(err)
	}
	cleanPath := filepath.Join(content.paths.DataDir, "cache.db")
	core := startSubscriptionTestCore(t, content, makeConfig(cleanPath), true)
	cached, err := db.GetRouteRuleSubscription(sub.ID)
	if err != nil || cached == nil || cached.CachedPath == "" {
		t.Fatalf("missing subscription cache: %v", err)
	}
	// Remove the subscription disk cache while upstream returns 503 so
	// ReloadConfig preflight must read the guarded rule set from the running
	// core's live CacheFile instead of opening the locked bbolt file.
	if err := os.Remove(cached.CachedPath); err != nil {
		t.Fatal(err)
	}

	t.Chdir(content.paths.DataDir)
	for _, tc := range []struct {
		name string
		path string
	}{
		{"unclean parent traversal", subDir + string(os.PathSeparator) + ".." + string(os.PathSeparator) + "cache.db"},
		{"relative dot path", "." + string(os.PathSeparator) + "cache.db"},
		{"default cache path", ""},
	} {
		t.Run(tc.name, func(t *testing.T) {
			reloadTestRules(t, core, string(makeConfig(tc.path)))
			rules := core.embeddedRun.instance.(*embeddedLibraryInstance).Router().Rules()
			if len(rules) != 1 || rules[0].Match(&adapter.InboundContext{Domain: "keep.invalid"}) ||
				!rules[0].Match(&adapter.InboundContext{Domain: "other.invalid"}) {
				t.Fatalf("guarded rule set lost after reload with path %q", tc.path)
			}
			if requests.Load() != 1 {
				t.Fatalf("reload with path %q contacted upstream (%d requests)", tc.path, requests.Load())
			}
		})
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

func TestRuleSubscriptionReloadUsesNewContentWithSameID(t *testing.T) {
	svc, db := geoSourceTestService(t)
	sub, err := db.CreateRouteRuleSubscription(&model.RouteRuleSubscriptionRequest{Name: "Fixture", Enabled: true, Tag: "fixture", Format: "source", URL: "https://example.invalid/rules"})
	if err != nil {
		t.Fatal(err)
	}
	if err := db.SetProxyMode("rule"); err != nil {
		t.Fatal(err)
	}
	if err := db.SetInboundMode("mixed"); err != nil {
		t.Fatal(err)
	}
	generator := NewConfigGeneratorService(db, svc.paths)
	path := filepath.Join(t.TempDir(), "content.json")
	gencfg := func(domain string) []byte {
		t.Helper()
		if err := os.WriteFile(path, fmt.Appendf(nil, `{"version":3,"rules":[{"domain":%q}]}`, domain), 0600); err != nil {
			t.Fatal(err)
		}
		if _, err := db.UpdateRouteRuleSubscriptionSyncResult(sub.ID, path); err != nil {
			t.Fatal(err)
		}
		policy, err := captureCoreRoutingPolicy(db)
		if err != nil {
			t.Fatal(err)
		}
		route, err := generator.withRoutingPolicy(policy).generateRoute("direct")
		if err != nil {
			t.Fatal(err)
		}
		encoded, err := boxjson.Marshal(route["rule_set"])
		if err != nil {
			t.Fatal(err)
		}
		var sets []map[string]any
		if err := boxjson.Unmarshal(encoded, &sets); err != nil {
			t.Fatal(err)
		}
		for _, set := range sets {
			if set["tag"] != "fixture" {
				continue
			}
			encoded, err = boxjson.Marshal(set)
			if err != nil {
				t.Fatal(err)
			}
			return fmt.Appendf(nil, `{"experimental":{"cache_file":{"enabled":true,"path":%q}},"route":{"rules":[{"rule_set":"fixture","action":"reject"}],"rule_set":[%s]}}`, filepath.Join(svc.paths.DataDir, "config-test-cache.db"), encoded)
		}
		t.Fatal("fixture not generated")
		return nil
	}
	first := gencfg("first.invalid")
	core := startSubscriptionTestCore(t, svc, first, true)
	check := func(yes, no string) {
		set, ok := core.embeddedRun.instance.(*embeddedLibraryInstance).Router().RuleSet("fixture")
		if !ok || !set.Match(&adapter.InboundContext{Domain: yes}) || set.Match(&adapter.InboundContext{Domain: no}) {
			t.Fatal("wrong live subscription contents")
		}
	}
	check("first.invalid", "second.invalid")
	next := gencfg("second.invalid")
	if bytes.Equal(first, next) || !bytes.Equal(next, gencfg("second.invalid")) {
		t.Fatal("cache revision is not content based")
	}
	publishTestPolicy(t, core, next, nil)
	check("second.invalid", "first.invalid")
}
