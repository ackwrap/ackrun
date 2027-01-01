package service

import (
	"bytes"
	"compress/zlib"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/ackwrap/ackrun/internal/httpclient"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/paths"
	"github.com/ackwrap/ackrun/internal/store"
)

func newTestRouteRuleService(t *testing.T, db *store.Store) *RouteRuleService {
	t.Helper()
	dir := t.TempDir()
	p := &paths.Paths{DataDir: dir, RulesDir: filepath.Join(dir, "rules"), GeoDir: filepath.Join(dir, "geo")}
	svc := NewRouteRuleService(db, p, nil)
	svc.ruleSetValidator = func(_ context.Context, filePath string) error {
		data, err := os.ReadFile(filePath)
		if err != nil {
			return err
		}
		return validateGeneratedGeoRuleSet(data)
	}
	return svc
}

func testBinaryRuleSet(t *testing.T, version byte) []byte {
	return testCompressedRuleSet(t, version, []byte{0})
}

func testCompressedRuleSet(t *testing.T, version byte, payload []byte) []byte {
	t.Helper()
	var output bytes.Buffer
	_, _ = output.Write(generatedGeoRuleSetMagic[:])
	_ = output.WriteByte(version)
	writer := zlib.NewWriter(&output)
	if _, err := writer.Write(payload); err != nil {
		t.Fatalf("write test rule set: %v", err)
	}
	if err := writer.Close(); err != nil {
		t.Fatalf("close test rule set: %v", err)
	}
	return output.Bytes()
}

func TestValidateGeneratedGeoRuleSetRejectsExpandedPayload(t *testing.T) {
	data := testCompressedRuleSet(t, 1, bytes.Repeat([]byte{0}, 65))
	if err := validateGeneratedGeoRuleSetSize(data, 64); err == nil || !strings.Contains(err.Error(), "exceeds") {
		t.Fatalf("expected expanded payload error, got %v", err)
	}
}

func TestRouteRuleServicePreview(t *testing.T) {
	db, err := openTestStoreErr(t)
	if err != nil {
		t.Fatalf("open store: %v", err)
	}
	defer db.Close()

	svc := newTestRouteRuleService(t, db)
	if _, err := svc.Create(&model.RouteRuleRequest{Name: "Proxy Domains", Enabled: true, RuleType: "domain_suffix", Values: []string{"example.com"}, Outbound: "proxy"}); err != nil {
		t.Fatalf("create enabled rule: %v", err)
	}
	if _, err := svc.Create(&model.RouteRuleRequest{Name: "Disabled", Enabled: false, RuleType: "geosite", Values: []string{"cn"}, Outbound: "direct"}); err != nil {
		t.Fatalf("create disabled rule: %v", err)
	}
	if _, err := svc.Create(&model.RouteRuleRequest{Name: "Blocked", Enabled: true, RuleType: "domain", Values: []string{"blocked.example"}, Outbound: "block"}); err != nil {
		t.Fatalf("create block rule: %v", err)
	}
	preview, err := svc.Preview()
	if err != nil {
		t.Fatalf("preview rules: %v", err)
	}
	stripSystemAdBlockPreview(preview)
	if len(preview.Rules) != 2 || preview.Rules[0]["action"] != "route" || preview.Rules[0]["outbound"] != "proxy" {
		t.Fatalf("unexpected preview: %+v", preview)
	}
	if preview.Rules[1]["action"] != "reject" {
		t.Fatalf("block preview must use reject action: %+v", preview.Rules[1])
	}
	if _, exists := preview.Rules[1]["outbound"]; exists {
		t.Fatalf("block preview must not emit outbound: %+v", preview.Rules[1])
	}
}

func TestRouteRuleServicePreviewHoistsBypassAction(t *testing.T) {
	db, err := openTestStoreErr(t)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()

	svc := newTestRouteRuleService(t, db)
	if _, err := svc.Create(&model.RouteRuleRequest{Name: "Direct First", Enabled: true, RuleType: "domain", Values: []string{"direct.example"}, Outbound: "direct"}); err != nil {
		t.Fatal(err)
	}
	if _, err := svc.Create(&model.RouteRuleRequest{Name: "Bypass Second", Enabled: true, RuleType: "geosite", Values: []string{"cn"}, Outbound: "bypass"}); err != nil {
		t.Fatal(err)
	}

	preview, err := svc.Preview()
	if err != nil {
		t.Fatal(err)
	}
	stripSystemAdBlockPreview(preview)
	if len(preview.Rules) != 2 || preview.Rules[0]["action"] != "bypass" {
		t.Fatalf("bypass preview was not hoisted: %+v", preview.Rules)
	}
	if _, exists := preview.Rules[0]["outbound"]; exists {
		t.Fatalf("bypass preview must not emit outbound: %+v", preview.Rules[0])
	}
	if !stringListContains(preview.Rules[0]["rule_set"], "geosite-cn") {
		t.Fatalf("GeoSite bypass must keep its generated rule set: %+v", preview.Rules[0])
	}
	if preview.Rules[1]["action"] != "route" || preview.Rules[1]["outbound"] != "Direct First" {
		t.Fatalf("direct preview changed unexpectedly: %+v", preview.Rules[1])
	}
}

func TestProcessNameRouteRuleGeneration(t *testing.T) {
	req := &model.RouteRuleRequest{
		Name:     "Browser Proxy",
		Enabled:  true,
		RuleType: "process_name",
		Values:   []string{"chrome.exe", "curl"},
		Outbound: "proxy",
	}
	if err := validateRouteRule(req); err != nil {
		t.Fatalf("validate process_name rule: %v", err)
	}
	rule := singboxRouteRule(req.RuleType, req.Values, req.Outbound, false)
	names, ok := rule["process_name"].([]string)
	if !ok || len(names) != 2 || names[0] != "chrome.exe" || names[1] != "curl" {
		t.Fatalf("unexpected process_name rule: %+v", rule)
	}
	if rule["action"] != "route" || rule["outbound"] != "proxy" {
		t.Fatalf("unexpected process_name action: %+v", rule)
	}

	mixed, err := mixedSingboxRouteRules([]string{"process_name:chrome.exe", "domain_suffix:example.com"}, "direct", false)
	if err != nil {
		t.Fatalf("generate mixed process_name rule: %v", err)
	}
	if len(mixed) != 2 || mixed[0]["process_name"] == nil {
		t.Fatalf("unexpected mixed process_name rules: %+v", mixed)
	}
}

func TestMixedRouteRuleGroupsMultipleConditionTypes(t *testing.T) {
	rules, err := mixedSingboxRouteRules([]string{
		"domain_suffix:example.com",
		"domain_suffix:example.org",
		"geosite:google",
		"geoip:cn",
		"rule_set:custom-sites",
	}, "proxy", false)
	if err != nil {
		t.Fatal(err)
	}
	if len(rules) != 2 {
		t.Fatalf("mixed rules = %+v, want domain_suffix and rule_set groups", rules)
	}
	domains, _ := rules[0]["domain_suffix"].([]string)
	if len(domains) != 2 || domains[0] != "example.com" || domains[1] != "example.org" {
		t.Fatalf("mixed domain suffixes = %v", domains)
	}
	ruleSets, _ := rules[1]["rule_set"].([]string)
	if len(ruleSets) != 3 || ruleSets[0] != "geosite-google" || ruleSets[1] != "geoip-cn" || ruleSets[2] != "custom-sites" {
		t.Fatalf("mixed rule sets = %v", ruleSets)
	}
	for _, rule := range rules {
		if rule["action"] != "route" || rule["outbound"] != "proxy" {
			t.Fatalf("mixed rule action = %+v", rule)
		}
	}

	blocked, err := mixedSingboxRouteRules([]string{
		"domain_suffix:example.com",
		"geoip:cn",
	}, "block", true)
	if err != nil {
		t.Fatal(err)
	}
	for _, rule := range blocked {
		if rule["action"] != "reject" || rule["outbound"] != nil || rule["invert"] != true {
			t.Fatalf("mixed block rule action = %+v", rule)
		}
	}
}

func TestRouteRuleServiceProtectsSystemRule(t *testing.T) {
	db, err := openTestStoreErr(t)
	if err != nil {
		t.Fatalf("open store: %v", err)
	}
	defer db.Close()

	svc := newTestRouteRuleService(t, db)
	if _, err := svc.Create(&model.RouteRuleRequest{Name: SystemAdBlockRouteRuleName, Enabled: true, RuleType: "geosite", Values: []string{"category-ads-all"}, Outbound: "block"}); !errors.Is(err, ErrSystemRouteRuleProtected) {
		t.Fatalf("expected create protection, got %v", err)
	}
	if _, err := svc.Create(&model.RouteRuleRequest{Name: SystemFinalStrategyDisplayName, Enabled: true, RuleType: "domain", Values: []string{"example.com"}, Outbound: "direct"}); !errors.Is(err, ErrSystemRouteRuleProtected) {
		t.Fatalf("expected final strategy name protection, got %v", err)
	}

	rules, err := db.ListRouteRules()
	if err != nil {
		t.Fatal(err)
	}
	systemRule := &rules[0]

	if _, err := svc.Update(systemRule.ID, &model.RouteRuleRequest{Name: "Changed", Enabled: false, Priority: 99, RuleType: "domain_suffix", Values: []string{"example.com"}, Outbound: "direct", Invert: true}); !errors.Is(err, ErrSystemRouteRuleProtected) {
		t.Fatalf("expected system update protection, got %v", err)
	}

	if _, err := svc.Delete(systemRule.ID); !errors.Is(err, ErrSystemRouteRuleProtected) {
		t.Fatalf("expected delete protection, got %v", err)
	}
}

func TestNormalizeGeoLookupTargetURL(t *testing.T) {
	cases := map[string]string{
		"https://gemini.google.com/app?hl=en_GB": "gemini.google.com",
		"http://www.youtube.com/watch?v=abc":     "www.youtube.com",
		"chatgpt.com:443":                        "chatgpt.com",
		"[2606:4700:4700::1111]":                 "2606:4700:4700::1111",
	}
	for input, expected := range cases {
		if got := normalizeGeoLookupTarget(input); got != expected {
			t.Fatalf("normalize %q = %q, want %q", input, got, expected)
		}
	}
}

func TestIsQualifiedDomain(t *testing.T) {
	if isQualifiedDomain("serp") {
		t.Fatal("single-label input should not be treated as qualified domain")
	}
	if !isQualifiedDomain("google.com") {
		t.Fatal("google.com should be treated as qualified domain")
	}
}

func TestRouteRuleServicePreviewRuleSubscriptions(t *testing.T) {
	payload := testBinaryRuleSet(t, 1)
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		_, _ = w.Write(payload)
	}))
	defer upstream.Close()

	db, err := openTestStoreErr(t)
	if err != nil {
		t.Fatalf("open store: %v", err)
	}
	defer db.Close()

	svc := newTestRouteRuleService(t, db)
	created, err := svc.CreateSubscription(&model.RouteRuleSubscriptionRequest{Name: "GeoSite CN", Enabled: true, URL: upstream.URL + "/geosite-cn.srs", Format: "binary", UseProxy: true})
	if err != nil {
		t.Fatalf("create rule subscription: %v", err)
	}
	// The background sync writes to SQLite. Let it finish before creating
	// the route rule so this preview test doesn't race a second writer.
	waitForTestRuleSubscriptionSync(t, db, created.ID)
	if created.Tag == "" {
		t.Fatalf("expected generated tag: %+v", created)
	}
	if _, err := svc.Create(&model.RouteRuleRequest{Name: "CN Direct", Enabled: true, RuleType: "rule_set", Values: []string{created.Tag}, Outbound: "direct"}); err != nil {
		t.Fatalf("create rule_set route rule: %v", err)
	}

	preview, err := svc.Preview()
	if err != nil {
		t.Fatalf("preview rules: %v", err)
	}
	stripSystemAdBlockPreview(preview)
	if len(preview.RuleSets) != 1 || preview.RuleSets[0]["tag"] != created.Tag {
		t.Fatalf("unexpected rule set preview: %+v", preview)
	}
	if _, exists := preview.RuleSets[0]["download_detour"]; exists {
		t.Fatalf("rule set preview contains deprecated download_detour: %+v", preview.RuleSets[0])
	}
	if len(preview.Rules) != 1 || preview.Rules[0]["outbound"] != "CN Direct" {
		t.Fatalf("unexpected route rule preview: %+v", preview)
	}
}

func TestRouteRuleSubscriptionValidation(t *testing.T) {
	db, err := openTestStoreErr(t)
	if err != nil {
		t.Fatalf("open store: %v", err)
	}
	defer db.Close()

	svc := newTestRouteRuleService(t, db)
	if _, err := svc.CreateSubscription(&model.RouteRuleSubscriptionRequest{Name: "Bad", Enabled: true, URL: "ftp://example.com/rules.srs"}); err == nil {
		t.Fatalf("expected invalid url error")
	}
	if _, err := svc.CreateSubscription(&model.RouteRuleSubscriptionRequest{Name: "Bad", Enabled: true, Tag: "bad tag", URL: "https://example.com/rules.srs"}); err == nil {
		t.Fatalf("expected invalid tag error")
	}
}

func TestRouteRuleSubscriptionAutoDetectsClashYAML(t *testing.T) {
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		_, _ = w.Write([]byte("payload:\n  - DOMAIN-SUFFIX,example.com\n"))
	}))
	defer upstream.Close()

	db, err := openTestStoreErr(t)
	if err != nil {
		t.Fatalf("open store: %v", err)
	}
	defer db.Close()

	svc := newTestRouteRuleService(t, db)
	created, err := svc.CreateSubscription(&model.RouteRuleSubscriptionRequest{Name: "Other AI", Enabled: true, URL: upstream.URL + "/OtherAI.yml", Format: "auto"})
	if err != nil {
		t.Fatalf("create rule subscription: %v", err)
	}
	defer waitForTestRuleSubscriptionSync(t, db, created.ID)
	if created.Format != "clash" {
		t.Fatalf("expected clash format, got %+v", created)
	}

	preview, err := svc.PreviewWithBaseURL("http://127.0.0.1:8080")
	if err != nil {
		t.Fatalf("preview rules: %v", err)
	}
	stripSystemAdBlockPreview(preview)
	if len(preview.RuleSets) != 1 {
		t.Fatalf("expected one rule set: %+v", preview)
	}
	ruleSet := preview.RuleSets[0]
	expectedURL := "http://127.0.0.1:8080/api/v1/rules/subscriptions/" + fmt.Sprint(created.ID) + "/content"
	if ruleSet["format"] != "source" || ruleSet["url"] != expectedURL {
		t.Fatalf("unexpected converted rule set preview: %+v", ruleSet)
	}
}

// Creation starts a background sync; let it finish before closing the database
// and removing temporary files, including when a preview assertion fails.
func waitForTestRuleSubscriptionSync(t *testing.T, db *store.Store, id int64) {
	t.Helper()
	deadline := time.Now().Add(2 * time.Second)
	for time.Now().Before(deadline) {
		item, err := db.GetRouteRuleSubscription(id)
		if err != nil {
			t.Errorf("read subscription sync result: %v", err)
			return
		}
		if item != nil && item.SyncStatus == "updated" {
			return
		}
		if item != nil && item.SyncStatus == "failed" {
			t.Errorf("fixture subscription sync failed: %s", item.SyncError)
			return
		}
		time.Sleep(10 * time.Millisecond)
	}
	t.Error("fixture subscription sync did not finish before cleanup")
}

func TestRouteRuleSubscriptionContentConvertsClashYAML(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/yaml")
		_, _ = w.Write([]byte(`payload:
  - DOMAIN-SUFFIX,cerebras.ai
  - PROCESS-NAME,LM Studio
`))
	}))
	defer server.Close()

	db, err := openTestStoreErr(t)
	if err != nil {
		t.Fatalf("open store: %v", err)
	}
	defer db.Close()

	svc := newTestRouteRuleService(t, db)
	created, err := db.CreateRouteRuleSubscription(&model.RouteRuleSubscriptionRequest{Name: "Other AI", Enabled: true, Tag: "other-ai", URL: server.URL + "/OtherAI.yml", Format: "clash", SyncMode: "off"})
	if err != nil {
		t.Fatalf("create rule subscription: %v", err)
	}
	body, contentType, err := svc.SubscriptionContent(t.Context(), created.ID)
	if err != nil {
		t.Fatalf("subscription content: %v", err)
	}
	if !strings.Contains(contentType, "application/json") || !json.Valid(body) {
		t.Fatalf("expected json content, got type=%s body=%s", contentType, string(body))
	}
	var converted model.SingboxRuleSetSource
	if err := json.Unmarshal(body, &converted); err != nil {
		t.Fatalf("decode converted content: %v", err)
	}
	if len(converted.Rules) != 2 {
		t.Fatalf("converted rule count = %d, want 2: %s", len(converted.Rules), string(body))
	}
	if domains, ok := converted.Rules[0]["domain_suffix"].([]any); !ok || len(domains) != 1 || domains[0] != "cerebras.ai" {
		t.Fatalf("unexpected converted domain rule: %#v", converted.Rules[0])
	}
	if processes, ok := converted.Rules[1]["process_name"].([]any); !ok || len(processes) != 1 || processes[0] != "LM Studio" {
		t.Fatalf("unexpected converted process rule: %#v", converted.Rules[1])
	}
}

func TestRouteRuleSubscriptionContentRejectsUnsupportedClashRules(t *testing.T) {
	testCases := []struct {
		name    string
		entry   string
		message string
	}{
		{name: "unsupported type", entry: "GEOIP,CN", message: `entry 2: unsupported clash rule type "GEOIP"`},
		{name: "malformed logical rule", entry: "OR,((DOMAIN,example.com),(NETWORK,TCP),)", message: "entry 2: invalid OR rule: operand 3 is empty"},
	}
	for _, testCase := range testCases {
		t.Run(testCase.name, func(t *testing.T) {
			server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				w.Header().Set("Content-Type", "text/yaml")
				_, _ = fmt.Fprintf(w, "payload:\n  - DOMAIN-SUFFIX,example.com\n  - '%s'\n", testCase.entry)
			}))
			defer server.Close()

			db, err := openTestStoreErr(t)
			if err != nil {
				t.Fatalf("open store: %v", err)
			}
			defer db.Close()

			svc := newTestRouteRuleService(t, db)
			created, err := db.CreateRouteRuleSubscription(&model.RouteRuleSubscriptionRequest{Name: "Unsupported", Enabled: true, Tag: "unsupported", URL: server.URL + "/unsupported.yml", Format: "clash", SyncMode: "off"})
			if err != nil {
				t.Fatalf("create rule subscription: %v", err)
			}
			if _, _, err := svc.SubscriptionContent(t.Context(), created.ID); err == nil || !strings.Contains(err.Error(), testCase.message) {
				t.Fatalf("conversion error = %v, want message containing %q", err, testCase.message)
			}
			stored, err := db.GetRouteRuleSubscription(created.ID)
			if err != nil {
				t.Fatalf("get rule subscription: %v", err)
			}
			if stored == nil || stored.CachedPath != "" {
				t.Fatalf("failed conversion wrote cache state: %+v", stored)
			}
		})
	}
}

func TestGeneratedGeoRuleSetContentCachesDownload(t *testing.T) {
	payload := testBinaryRuleSet(t, 1)
	requests := 0
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		requests++
		_, _ = w.Write(payload)
	}))
	defer server.Close()

	db, err := openTestStoreErr(t)
	if err != nil {
		t.Fatalf("open store: %v", err)
	}
	defer db.Close()
	svc := newTestRouteRuleService(t, db)

	for i := 0; i < 2; i++ {
		data, contentType, err := svc.generatedGeoRuleSetContent("geosite-test", server.URL)
		if err != nil {
			t.Fatalf("generated geo content: %v", err)
		}
		if !bytes.Equal(data, payload) || contentType != "application/octet-stream" {
			t.Fatalf("unexpected content: type=%s data=%q", contentType, data)
		}
	}
	if requests != 1 {
		t.Fatalf("upstream requests = %d, want 1", requests)
	}
	cachePath := filepath.Join(svc.paths.RulesDir, "geo", "geosite-test.srs")
	if data, err := os.ReadFile(cachePath); err != nil || !bytes.Equal(data, payload) {
		t.Fatalf("unexpected cache: data=%q err=%v", data, err)
	}
}

func TestGeneratedGeoRuleSetContentRefreshesExpiredCache(t *testing.T) {
	payloads := [][]byte{testBinaryRuleSet(t, 1), testBinaryRuleSet(t, 2)}
	requests := 0
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		requests++
		_, _ = w.Write(payloads[requests-1])
	}))
	defer server.Close()

	db, err := openTestStoreErr(t)
	if err != nil {
		t.Fatalf("open store: %v", err)
	}
	defer db.Close()
	svc := newTestRouteRuleService(t, db)
	if _, _, err := svc.generatedGeoRuleSetContent("geosite-test", server.URL); err != nil {
		t.Fatalf("initial generated geo content: %v", err)
	}
	cachePath := filepath.Join(svc.paths.RulesDir, "geo", "geosite-test.srs")
	expiredAt := time.Now().Add(-generatedGeoRuleSetUpdateInterval - time.Minute)
	if err := os.Chtimes(cachePath, expiredAt, expiredAt); err != nil {
		t.Fatalf("expire generated geo cache: %v", err)
	}

	data, _, err := svc.generatedGeoRuleSetContent("geosite-test", server.URL)
	if err != nil {
		t.Fatalf("refresh generated geo content: %v", err)
	}
	if !bytes.Equal(data, payloads[1]) || requests != 2 {
		t.Fatalf("unexpected refreshed content: data=%q requests=%d", data, requests)
	}
}

func TestGeneratedGeoRuleSetContentKeepsExpiredCacheOnRefreshFailure(t *testing.T) {
	payload := testBinaryRuleSet(t, 1)
	fail := false
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		if fail {
			w.WriteHeader(http.StatusBadGateway)
			return
		}
		_, _ = w.Write(payload)
	}))
	defer server.Close()

	db, err := openTestStoreErr(t)
	if err != nil {
		t.Fatalf("open store: %v", err)
	}
	defer db.Close()
	svc := newTestRouteRuleService(t, db)
	if _, _, err := svc.generatedGeoRuleSetContent("geoip-test", server.URL); err != nil {
		t.Fatalf("initial generated geo content: %v", err)
	}
	cachePath := filepath.Join(svc.paths.RulesDir, "geo", "geoip-test.srs")
	expiredAt := time.Now().Add(-generatedGeoRuleSetUpdateInterval - time.Minute)
	if err := os.Chtimes(cachePath, expiredAt, expiredAt); err != nil {
		t.Fatalf("expire generated geo cache: %v", err)
	}
	fail = true

	data, _, err := svc.generatedGeoRuleSetContent("geoip-test", server.URL)
	if err != nil {
		t.Fatalf("serve stale generated geo content: %v", err)
	}
	if !bytes.Equal(data, payload) {
		t.Fatalf("unexpected stale content: %q", data)
	}
}

func TestGeneratedGeoRuleSetContentRejectsInvalidSuccessfulRefresh(t *testing.T) {
	payload := testBinaryRuleSet(t, 1)
	invalid := false
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		if invalid {
			_, _ = w.Write([]byte("<html>mirror error</html>"))
			return
		}
		_, _ = w.Write(payload)
	}))
	defer server.Close()

	db, err := openTestStoreErr(t)
	if err != nil {
		t.Fatalf("open store: %v", err)
	}
	defer db.Close()
	svc := newTestRouteRuleService(t, db)
	if _, _, err := svc.generatedGeoRuleSetContent("geoip-test", server.URL); err != nil {
		t.Fatalf("initial generated geo content: %v", err)
	}
	cachePath := filepath.Join(svc.paths.RulesDir, "geo", "geoip-test.srs")
	expiredAt := time.Now().Add(-generatedGeoRuleSetUpdateInterval - time.Minute)
	if err := os.Chtimes(cachePath, expiredAt, expiredAt); err != nil {
		t.Fatalf("expire generated geo cache: %v", err)
	}
	invalid = true

	data, _, err := svc.generatedGeoRuleSetContent("geoip-test", server.URL)
	if err != nil {
		t.Fatalf("serve cache after invalid refresh: %v", err)
	}
	if !bytes.Equal(data, payload) {
		t.Fatalf("invalid refresh replaced cached content: %q", data)
	}
	cached, err := os.ReadFile(cachePath)
	if err != nil || !bytes.Equal(cached, payload) {
		t.Fatalf("unexpected cache after invalid refresh: data=%q err=%v", cached, err)
	}
}

func TestGeneratedGeoRuleSetContentKeepsCacheWhenCoreRejectsRefresh(t *testing.T) {
	oldPayload := testBinaryRuleSet(t, 1)
	newPayload := testBinaryRuleSet(t, 2)
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		_, _ = w.Write(newPayload)
	}))
	defer server.Close()

	db, err := openTestStoreErr(t)
	if err != nil {
		t.Fatalf("open store: %v", err)
	}
	defer db.Close()
	svc := newTestRouteRuleService(t, db)
	cacheDir := filepath.Join(svc.paths.RulesDir, "geo")
	if err := os.MkdirAll(cacheDir, 0755); err != nil {
		t.Fatalf("create cache dir: %v", err)
	}
	cachePath := filepath.Join(cacheDir, "geoip-test.srs")
	if err := os.WriteFile(cachePath, oldPayload, 0644); err != nil {
		t.Fatalf("write old cache: %v", err)
	}
	expiredAt := time.Now().Add(-generatedGeoRuleSetUpdateInterval - time.Minute)
	if err := os.Chtimes(cachePath, expiredAt, expiredAt); err != nil {
		t.Fatalf("expire old cache: %v", err)
	}
	svc.ruleSetValidator = func(_ context.Context, filePath string) error {
		data, err := os.ReadFile(filePath)
		if err != nil {
			return err
		}
		if bytes.Equal(data, oldPayload) {
			return nil
		}
		return errors.New("invalid internal rule encoding")
	}

	data, _, err := svc.generatedGeoRuleSetContent("geoip-test", server.URL)
	if err != nil {
		t.Fatalf("serve cache after core validation failure: %v", err)
	}
	if !bytes.Equal(data, oldPayload) {
		t.Fatalf("core-rejected refresh replaced cached content: %q", data)
	}
	cached, err := os.ReadFile(cachePath)
	if err != nil || !bytes.Equal(cached, oldPayload) {
		t.Fatalf("unexpected cache after core validation failure: data=%q err=%v", cached, err)
	}
}

func TestGeneratedGeoRuleSetContentReplacesInvalidCache(t *testing.T) {
	payload := testBinaryRuleSet(t, 1)
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		_, _ = w.Write(payload)
	}))
	defer server.Close()

	db, err := openTestStoreErr(t)
	if err != nil {
		t.Fatalf("open store: %v", err)
	}
	defer db.Close()
	svc := newTestRouteRuleService(t, db)
	cacheDir := filepath.Join(svc.paths.RulesDir, "geo")
	if err := os.MkdirAll(cacheDir, 0755); err != nil {
		t.Fatalf("create cache dir: %v", err)
	}
	cachePath := filepath.Join(cacheDir, "geosite-test.srs")
	if err := os.WriteFile(cachePath, []byte("<html>old mirror error</html>"), 0644); err != nil {
		t.Fatalf("write invalid cache: %v", err)
	}

	data, _, err := svc.generatedGeoRuleSetContent("geosite-test", server.URL)
	if err != nil {
		t.Fatalf("replace invalid cache: %v", err)
	}
	if !bytes.Equal(data, payload) {
		t.Fatalf("unexpected replacement content: %q", data)
	}
	cached, err := os.ReadFile(cachePath)
	if err != nil || !bytes.Equal(cached, payload) {
		t.Fatalf("unexpected replaced cache: data=%q err=%v", cached, err)
	}
}

func TestGeneratedGeoRuleSetRefreshDoesNotBlockOtherTags(t *testing.T) {
	payload := testBinaryRuleSet(t, 1)
	refreshedPayload := testBinaryRuleSet(t, 2)
	started := make(chan struct{})
	release := make(chan struct{})
	defer func() {
		select {
		case <-release:
		default:
			close(release)
		}
	}()
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		close(started)
		<-release
		_, _ = w.Write(refreshedPayload)
	}))
	defer server.Close()

	db, err := openTestStoreErr(t)
	if err != nil {
		t.Fatalf("open store: %v", err)
	}
	defer db.Close()
	svc := newTestRouteRuleService(t, db)
	cacheDir := filepath.Join(svc.paths.RulesDir, "geo")
	if err := os.MkdirAll(cacheDir, 0755); err != nil {
		t.Fatalf("create cache dir: %v", err)
	}
	stalePath := filepath.Join(cacheDir, "geoip-stale.srs")
	freshPath := filepath.Join(cacheDir, "geosite-fresh.srs")
	if err := os.WriteFile(stalePath, payload, 0644); err != nil {
		t.Fatalf("write stale cache: %v", err)
	}
	if err := os.WriteFile(freshPath, payload, 0644); err != nil {
		t.Fatalf("write fresh cache: %v", err)
	}
	expiredAt := time.Now().Add(-generatedGeoRuleSetUpdateInterval - time.Minute)
	if err := os.Chtimes(stalePath, expiredAt, expiredAt); err != nil {
		t.Fatalf("expire stale cache: %v", err)
	}

	refreshDone := make(chan error, 1)
	go func() {
		_, _, err := svc.generatedGeoRuleSetContent("geoip-stale", server.URL)
		refreshDone <- err
	}()
	select {
	case <-started:
	case <-time.After(2 * time.Second):
		t.Fatal("stale cache refresh did not start")
	}

	start := time.Now()
	data, _, err := svc.generatedGeoRuleSetContent("geosite-fresh", server.URL)
	if err != nil {
		t.Fatalf("read unrelated fresh cache: %v", err)
	}
	if !bytes.Equal(data, payload) {
		t.Fatalf("unexpected unrelated cache: %q", data)
	}
	if elapsed := time.Since(start); elapsed > 500*time.Millisecond {
		t.Fatalf("unrelated cache blocked for %s", elapsed)
	}
	close(release)
	if err := <-refreshDone; err != nil {
		t.Fatalf("refresh stale cache: %v", err)
	}
}

func TestRouteRuleSubscriptionContentRejectsOversizedResponse(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		_, _ = w.Write(bytes.Repeat([]byte{'x'}, int(routeRuleSubscriptionContentMaxSize)+1))
	}))
	defer server.Close()
	client := &http.Client{Timeout: 5 * time.Second}
	if _, err := fetchRouteRuleSubscriptionContentWithClient(t.Context(), client, server.URL); err == nil || !strings.Contains(err.Error(), "exceeds") {
		t.Fatalf("expected oversized response error, got %v", err)
	}
}

type routeRuleRoundTripFunc func(*http.Request) (*http.Response, error)

func (fn routeRuleRoundTripFunc) RoundTrip(request *http.Request) (*http.Response, error) {
	return fn(request)
}

type unexpectedEOFBody struct{}

func (unexpectedEOFBody) Read([]byte) (int, error) { return 0, io.ErrUnexpectedEOF }
func (unexpectedEOFBody) Close() error             { return nil }

func TestRouteRuleSubscriptionContentRetriesUnexpectedEOFWithBrowserUserAgent(t *testing.T) {
	attempts := 0
	client := &http.Client{Transport: routeRuleRoundTripFunc(func(request *http.Request) (*http.Response, error) {
		attempts++
		if got := request.Header.Get("User-Agent"); got != httpclient.BrowserUserAgent {
			t.Fatalf("User-Agent = %q, want browser UA", got)
		}
		body := io.ReadCloser(io.NopCloser(strings.NewReader("payload")))
		if attempts == 1 {
			body = unexpectedEOFBody{}
		}
		return &http.Response{
			StatusCode:    http.StatusOK,
			Body:          body,
			ContentLength: -1,
			Header:        make(http.Header),
			Request:       request,
		}, nil
	})}

	data, err := fetchRouteRuleSubscriptionContentWithClient(t.Context(), client, "https://example.com/rules.yml")
	if err != nil {
		t.Fatal(err)
	}
	if string(data) != "payload" || attempts != 2 {
		t.Fatalf("data = %q, attempts = %d; want payload after 2 attempts", data, attempts)
	}
}

func TestBuildGitHubDownloadAttemptsUsesAllAcceleratorsAndOfficialFallback(t *testing.T) {
	upstream := "https://raw.githubusercontent.com/SagerNet/sing-geoip/rule-set/geoip-cn.srs"
	attempts := buildGitHubDownloadAttempts(&model.UpdateSettingsResponse{Acceleration: "ghproxy_vip"}, upstream)
	wantNames := []string{
		"ghproxy_vip",
		"ghproxy",
		"ghfast",
		"official_direct",
	}
	if len(attempts) != len(wantNames) {
		t.Fatalf("attempt count = %d, want %d: %+v", len(attempts), len(wantNames), attempts)
	}
	for index, name := range wantNames {
		if attempts[index].name != name {
			t.Fatalf("attempt %d name = %q, want %q", index, attempts[index].name, name)
		}
		if attempts[index].client.Timeout != generatedGeoRuleSetAttemptTimeout {
			t.Fatalf("attempt %d timeout = %s, want %s", index, attempts[index].client.Timeout, generatedGeoRuleSetAttemptTimeout)
		}
	}
	if attempts[len(attempts)-1].url != upstream {
		t.Fatalf("official fallback url = %q, want %q", attempts[len(attempts)-1].url, upstream)
	}
}

func TestBuildGitHubDownloadAttemptsDoesNotRewriteNonGitHubURL(t *testing.T) {
	upstream := "http://127.0.0.1:18080/rules.srs"
	attempts := buildGitHubDownloadAttempts(&model.UpdateSettingsResponse{Acceleration: "ghproxy"}, upstream)
	if len(attempts) != 1 || attempts[0].name != "official_direct" || attempts[0].url != upstream {
		t.Fatalf("non-GitHub attempts = %+v, want direct only", attempts)
	}
}

func TestGeoDefaultDownloadAcceleration(t *testing.T) {
	db, err := openTestStoreErr(t)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	settings, err := db.GetUpdateSettings()
	if err != nil {
		t.Fatal(err)
	}
	for _, source := range []string{model.GeoSourceSagerNet, model.GeoSourceLoyalsoldier} {
		for _, kind := range []string{"geoip", "geosite"} {
			upstream := model.GeoSourceAssetURL(source, kind)
			attempts, err := geoAssetDownloadAttempts(settings, upstream)
			if err != nil || len(attempts) != 4 || attempts[0].name != "ghproxy" ||
				attempts[1].name != "ghfast" || attempts[2].name != "ghproxy_vip" || attempts[3].url != upstream {
				t.Fatalf("%s %s: expected accelerators before official URL: %v, %v", source, kind, attempts, err)
			}
			direct, err := geoAssetDownloadAttempts(&model.UpdateSettingsResponse{}, upstream)
			if err != nil || len(direct) != 1 || direct[0].url != upstream {
				t.Fatal("explicit direct download was overridden")
			}
		}
	}
	for _, upstream := range []string{generatedGeoRuleSetURL("geoip-cn"), generatedGeoRuleSetURL("geosite-geolocation-!cn"), "https://raw.githubusercontent.com/Loyalsoldier/geoip/release/srs/cn.srs"} {
		if !publicGeoRuleURL(upstream) || publicGeoRuleURL(upstream+"?private=1") || publicGeoRuleURL("https://example.org/"+upstream) {
			t.Fatal("accelerate only public Geo subscriptions")
		}
		attempts := buildGitHubDownloadAttempts(settings, upstream)
		if len(attempts) != 4 || attempts[0].name != "ghproxy" || attempts[1].name != "ghfast" ||
			attempts[2].name != "ghproxy_vip" || attempts[3].url != upstream {
			t.Fatal("expected Geo rules to use the same accelerators as the databases")
		}
		for _, attempt := range attempts {
			proxied := geoDownloadClient(attempt.client, true).Transport.(*http.Transport)
			if proxied.Proxy == nil || proxied.DialContext == nil || attempt.client.Transport.(*http.Transport).Proxy != nil {
				t.Fatal("Geo proxy selection must retain the platform dialer and leave direct requests alone")
			}
		}
	}
}

func TestGeoRuleBackgroundDownload(t *testing.T) {
	svc, db := geoSourceTestService(t)
	payload := testBinaryRuleSet(t, 1)
	requests := make(chan string, 12)
	release := make(chan struct{})
	mirror := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		requests <- filepath.Base(r.URL.Path)
		select {
		case <-release:
			_, _ = w.Write(payload)
		case <-r.Context().Done():
		}
	}))
	defer mirror.Close()
	if err := db.SetUpdateSettings(&model.UpdateSettings{Acceleration: "custom", CustomMirrorURL: mirror.URL}); err != nil {
		t.Fatal(err)
	}
	svc.StartScheduler()
	defer svc.StopScheduler()
	wait := func(want string) {
		t.Helper()
		select {
		case got := <-requests:
			if got != want+".srs" {
				t.Fatalf("downloaded %s, want %s.srs", got, want)
			}
		case <-time.After(3 * time.Second):
			t.Fatalf("no background request for %s", want)
		}
	}
	req := &model.RouteRuleRequest{Name: "fixture", Enabled: true, RuleType: "geosite", Values: []string{"example"}, Outbound: "direct"}
	rule, err := svc.Create(req)
	if err != nil {
		t.Fatal(err)
	}
	wait("geosite-example") // No core or preview requested it.
	assets, err := svc.ListGeoAssets()
	if err != nil {
		t.Fatal(err)
	}
	var syncing bool
	for _, a := range assets {
		for _, r := range a.RuleSets {
			if r.Tag == "geosite-example" && len(r.RuleIDs) == 1 && r.RuleIDs[0] == rule.ID && r.Status == "syncing" && r.Progress < 0 {
				syncing = true
			}
		}
	}
	if !syncing {
		t.Error("save must expose pending category before the response has a length")
	}
	close(release)
	if got, _, err := svc.GeneratedGeoRuleSetContent("geosite-example"); err != nil || !bytes.Equal(got, payload) {
		t.Fatal("core could not reuse the background download", err)
	}
	req.RuleType, req.Values = "mixed", []string{"geosite:example", "geoip:cn"}
	if _, err := svc.Update(rule.ID, req); err != nil {
		t.Fatal(err)
	}
	wait("geoip-cn")
	if _, _, err := svc.GeneratedGeoRuleSetContent("geoip-cn"); err != nil || len(requests) != 0 {
		t.Fatal("duplicate rule download", err)
	}
}

func TestGeoRuleStateAndRetry(t *testing.T) {
	svc, db := geoSourceTestService(t)
	responses := make(chan []byte, 5)
	mirror := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		select {
		case payload := <-responses:
			_, _ = w.Write(payload)
		default:
			t.Error("unexpected download")
			_, _ = w.Write([]byte("unexpected"))
		}
	}))
	defer mirror.Close()
	if err := db.SetUpdateSettings(&model.UpdateSettings{Acceleration: "custom", CustomMirrorURL: mirror.URL}); err != nil {
		t.Fatal(err)
	}
	responses <- []byte("invalid")
	svc.StartScheduler()
	defer svc.StopScheduler()
	rule, err := svc.Create(&model.RouteRuleRequest{Name: "fixture", Enabled: true, RuleType: "geosite", Values: []string{"example"}, Outbound: "direct"})
	if err != nil {
		t.Fatal(err)
	}
	status := func(want string) int64 {
		t.Helper()
		deadline := time.Now().Add(3 * time.Second)
		for time.Now().Before(deadline) {
			assets, err := svc.ListGeoAssets()
			if err != nil {
				t.Fatal(err)
			}
			for _, a := range assets {
				if a.Type != "geosite" || len(a.RuleSets) != 1 {
					continue
				}
				r := a.RuleSets[0]
				if r.Tag == "geosite-example" && r.Status == want {
					if len(r.RuleIDs) != 1 || r.RuleIDs[0] != rule.ID || r.References != 1 {
						t.Fatalf("wrong reference: %+v", r)
					}
					if (want == "ready") != (r.Error == "") || (want != "failed") != (r.UpdatedAt > 0) {
						t.Fatalf("bad category result: %+v", r)
					}
					return a.ID
				}
			}
			time.Sleep(10 * time.Millisecond)
		}
		t.Fatalf("missing status %s", want)
		return 0
	}
	id := status("failed")
	if _, err := svc.SyncGeoRule(id, "geosite-unreferenced"); err == nil {
		t.Fatal("unreferenced category accepted")
	}
	refresh := func(content []byte, want string) string {
		responses <- content
		if _, err := svc.SyncGeoRule(id, "geosite-example"); err != nil {
			t.Fatal(err)
		}
		status(want)
		sets := []map[string]any{{"tag": "geosite-example", "url": embeddedRuleSetBaseURL + generatedGeoContentPath + "geosite-example/content"}}
		svc.pinGeoRules(sets)
		url := sets[0]["url"].(string)
		if !strings.Contains(url, "?content=") {
			t.Fatal("core URL not versioned")
		}
		return url
	}
	old := refresh(testBinaryRuleSet(t, 1), "ready")
	if refresh([]byte("invalid"), "stale") != old {
		t.Fatal("bad refresh discarded valid cache")
	}
	if refresh(testBinaryRuleSet(t, 2), "ready") == old {
		t.Fatal("changed contents did not invalidate the core cache")
	}
	// The scheduled path refreshes a referenced category even with a fresh cache.
	responses <- geoTestSiteDAT()
	responses <- testBinaryRuleSet(t, 1)
	svc.syncGeoAndRules(id, false)
	status("ready")
	if len(responses) != 0 {
		t.Fatal("schedule did not refresh the referenced category")
	}
	off := false
	if _, err := svc.UpdateGeoAsset(id, &model.GeoAssetRequest{SyncMode: "daily", SyncTime: "03:40:00", SyncRules: &off}); err != nil {
		t.Fatal(err)
	}
	responses <- geoTestSiteDAT()
	svc.syncGeoAndRules(id, false)
	status("ready")
	if len(responses) != 0 {
		t.Fatal("database sync skipped when category refresh was off")
	}
	if _, err := svc.UpdateGeoAsset(id, &model.GeoAssetRequest{SyncMode: "off"}); err != nil {
		t.Fatal(err)
	}
	svc.syncGeoAndRules(id, false) // No response queued, any request would fail the test.

	if _, err := svc.Delete(rule.ID); err != nil {
		t.Fatal(err)
	}
	if _, err := svc.SyncGeoRule(id, "geosite-example"); err == nil {
		t.Fatal("deleted reference still offered for retry")
	}
}

func TestGeoUpdatePlanAndMissedRun(t *testing.T) {
	svc, db := geoSourceTestService(t)
	defer svc.StopScheduler()
	assets, err := svc.ListGeoAssets()
	if err != nil || len(assets) != 2 {
		t.Fatal("missing Geo settings", err)
	}
	for _, a := range assets {
		if !a.SyncRules || !a.CatchUp || a.NextSyncAt == 0 {
			t.Fatal("missing category schedule defaults")
		}
	}
	second := assets[1]
	_, err = db.UpdateGeoAsset(second.ID, &model.GeoAssetRequest{SyncMode: "off", UseProxy: !assets[0].UseProxy})
	if err != nil {
		t.Fatal(err)
	}
	off := false
	req := &model.GeoAssetRequest{SyncMode: "daily", SyncTime: "09:30:17", UseProxy: !assets[0].UseProxy, ApplyToAll: true, SyncRules: &off, CatchUp: &off}
	if _, err := svc.UpdateGeoAsset(assets[0].ID, req); err != nil {
		t.Fatal(err)
	}
	shared, err := svc.ListGeoAssets()
	if err != nil {
		t.Fatal(err)
	}
	for i, a := range shared {
		if a.CatchUp || a.SyncRules || a.SyncTime != req.SyncTime || a.URL != assets[i].URL || time.UnixMilli(a.NextSyncAt).Second() != 17 {
			t.Fatal("shared settings not applied atomically")
		}
	}
	if shared[1].UseProxy == shared[0].UseProxy {
		t.Fatal("overwrote individual proxy choice")
	}
	if _, err := svc.UpdateGeoAsset(assets[0].ID, &model.GeoAssetRequest{SyncMode: "off", UseProxy: assets[0].UseProxy}); err != nil {
		t.Fatal(err)
	}
	got, _ := svc.ListGeoAssets()
	if got[0].NextSyncAt != 0 || got[0].SyncRules || got[0].CatchUp || got[1].SyncMode != "daily" {
		t.Fatal("legacy client reset flags or changed other schedule")
	}
	now := time.Date(2026, 1, 3, 10, 0, 0, 0, time.UTC)
	a := model.GeoAsset{CreatedAt: now.Add(-48 * time.Hour).UnixMilli(), SyncTime: req.SyncTime, SyncMode: "daily"}
	if missedGeoUpdate(a, now, time.UTC) {
		t.Fatal("catch-up disabled")
	}
	a.CatchUp = true
	if !missedGeoUpdate(a, now, time.UTC) {
		t.Fatal("missed updates not detected")
	}
	a.LastSyncAt = now.Add(-time.Minute).UnixMilli()
	if missedGeoUpdate(a, now, time.UTC) {
		t.Fatal("duplicate catch-up")
	}
}

func TestGeoSyncUnexpectedExit(t *testing.T) {
	const key = "ACKWRAP_TEST_GEO_EXIT_DIR"
	if dir := os.Getenv(key); dir != "" {
		db, err := store.OpenApplication(paths.ForDataDir(dir).DBPath)
		if err != nil {
			t.Fatal(err)
		}
		assets, err := db.ListGeoAssets()
		if err != nil || len(assets) == 0 {
			t.Fatal(err)
		}
		mirror := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			os.Exit(42) // Simulate process loss during an actual download, without Close.
		}))
		id := assets[0].ID
		if _, err := db.UpdateGeoAsset(id, &model.GeoAssetRequest{URL: mirror.URL, SyncMode: "off"}); err != nil {
			t.Fatal(err)
		}
		if _, err := db.UpdateGeoAssetSyncResult(id, filepath.Join(dir, "previous.db")); err != nil {
			t.Fatal(err)
		}
		NewRouteRuleService(db, paths.ForDataDir(dir), nil).runGeoAssetSync(id)
		t.Fatal("expected child process to exit")
	}
	dir := t.TempDir()
	path := filepath.Join(dir, "previous.db")
	if err := os.WriteFile(path, geoTestIPDAT(), 0600); err != nil {
		t.Fatal(err)
	}
	child := exec.CommandContext(t.Context(), os.Args[0], "-test.run=^TestGeoSyncUnexpectedExit$")
	child.Env = append(os.Environ(), key+"="+dir)
	if err := child.Run(); err == nil || child.ProcessState == nil || child.ProcessState.ExitCode() != 42 {
		t.Fatal("child did not exit during download", err)
	}
	db, err := store.OpenApplication(paths.ForDataDir(dir).DBPath)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	assets, err := db.ListGeoAssets()
	if err != nil || len(assets) == 0 || assets[0].SyncStatus != "syncing" {
		t.Fatal("expected an interrupted download", err)
	}
	svc := NewRouteRuleService(db, paths.ForDataDir(dir), nil)
	svc.StartScheduler()
	defer svc.StopScheduler()
	got, err := db.GetGeoAsset(assets[0].ID)
	if err != nil || got.SyncStatus != "failed" || !got.Available || got.LocalPath != path {
		t.Fatal("did not recover interrupted update with previous cache", err)
	}
}

func TestGeneratedGeoRuleSetContentUsesConfiguredMirror(t *testing.T) {
	payload := testBinaryRuleSet(t, 1)
	requests := 0
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		requests++
		if r.URL.Path != "/https://raw.githubusercontent.com/SagerNet/sing-geosite/rule-set/geosite-test.srs" {
			t.Errorf("unexpected mirror path: %s", r.URL.Path)
		}
		_, _ = w.Write(payload)
	}))
	defer server.Close()

	db, err := openTestStoreErr(t)
	if err != nil {
		t.Fatalf("open store: %v", err)
	}
	defer db.Close()
	if err := db.SetUpdateSettings(&model.UpdateSettings{Acceleration: "custom", CustomMirrorURL: server.URL}); err != nil {
		t.Fatalf("set update settings: %v", err)
	}
	svc := newTestRouteRuleService(t, db)
	data, _, err := svc.GeneratedGeoRuleSetContent("geosite-test")
	if err != nil {
		t.Fatalf("generated geo content: %v", err)
	}
	if !bytes.Equal(data, payload) || requests != 1 {
		t.Fatalf("unexpected mirror result: data=%q requests=%d", data, requests)
	}
	item := &model.RouteRuleSubscription{Tag: "imported", Format: "binary", URL: generatedGeoRuleSetURL("geosite-test")}
	data, _, _, err = svc.fetchAndCacheRouteRuleSubscription(t.Context(), item)
	if err != nil || !bytes.Equal(data, payload) || requests != 2 {
		t.Fatalf("public Geo subscription skipped configured mirror: requests=%d err=%v", requests, err)
	}
	item.UseProxy = true
	data, _, _, err = svc.fetchAndCacheRouteRuleSubscription(t.Context(), item)
	if err != nil || !bytes.Equal(data, payload) || requests != 3 {
		t.Fatalf("proxied Geo subscription skipped configured mirror: requests=%d err=%v", requests, err)
	}
}

func TestGeoAssetStalledMirror(t *testing.T) {
	svc, db := geoSourceTestService(t)
	assets, err := db.ListGeoAssets()
	if err != nil || len(assets) < 1 {
		t.Fatal("missing Geo assets", err)
	}
	attempts, err := geoAssetDownloadAttempts(&model.UpdateSettingsResponse{Acceleration: "ghproxy"}, assets[0].URL)
	if err != nil || len(attempts) < 2 {
		t.Fatal("missing mirror fallback", err)
	}
	transport := attempts[0].client.Transport.(*http.Transport)
	if transport.ResponseHeaderTimeout != 5*time.Second || attempts[0].client.Timeout != 30*time.Second {
		t.Fatal("header timeout must be shorter than the database transfer budget")
	}
	transport.ResponseHeaderTimeout = 150 * time.Millisecond
	stalled := make(chan struct{}, 1)
	payload := geoTestIPDAT()
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/stall" {
			stalled <- struct{}{}
			<-r.Context().Done()
			return
		}
		w.WriteHeader(http.StatusOK)
		w.(http.Flusher).Flush()
		time.Sleep(200 * time.Millisecond)
		_, _ = w.Write(payload)
	}))
	defer server.Close()
	attempts[0].url, attempts[1].url = server.URL+"/stall", server.URL+"/good"
	start := time.Now()
	path, err := svc.downloadGeoAsset(&assets[0], attempts[:2], nil)
	if err != nil || len(stalled) != 1 || time.Since(start) > 2*time.Second {
		t.Fatal("a stalled mirror must not block the next mirror", err)
	}
	if data, err := os.ReadFile(path); err != nil || !bytes.Equal(data, payload) {
		t.Fatal("slow body was truncated", err)
	}
}

func TestGeoSyncBackendHandoff(t *testing.T) {
	svc, db := geoSourceTestService(t)
	assets, err := db.ListGeoAssets()
	if err != nil || len(assets) < 2 {
		t.Fatal("missing Geo assets", err)
	}
	started := make(chan struct{}, 2)
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		started <- struct{}{}
		select {
		case <-r.Context().Done():
		case <-time.After(4 * time.Second):
		}
	}))
	defer server.Close()
	for _, item := range assets {
		if _, err := db.UpdateGeoAsset(item.ID, &model.GeoAssetRequest{URL: server.URL, SyncMode: "off"}); err != nil {
			t.Fatal(err)
		}
	}
	if _, err := svc.SyncAllGeoAssets(); err != nil {
		t.Fatal(err)
	}
	select {
	case <-started:
	case <-time.After(2 * time.Second):
		t.Fatal("download never started")
	}
	start := time.Now()
	svc.StopScheduler()
	if time.Since(start) > time.Second {
		t.Fatal("shutdown waited for the remote server")
	}
	if first, err := db.GetGeoAsset(assets[0].ID); err != nil || first.SyncStatus != "failed" || len(started) != 0 {
		t.Fatal("old backend did not finish the interrupted download cleanly", err)
	}
	// Simulate an extension killed before it could record a terminal state.
	if err := db.SetGeoAssetSyncState(assets[1].ID, "syncing", ""); err != nil {
		t.Fatal(err)
	}
	reopened := newTestRouteRuleService(t, db)
	reopened.StartScheduler()
	defer reopened.StopScheduler()
	if second, err := db.GetGeoAsset(assets[1].ID); err != nil || second.SyncStatus != "failed" {
		t.Fatal("stale Geo update still blocks retry", err)
	}
}

func TestGeoAssetSyncUsesConfiguredAcceleration(t *testing.T) {
	payload := geoTestIPDAT()
	requests := 0
	mirror := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		requests++
		if r.URL.Path != "/https://github.com/SagerNet/sing-geoip/releases/latest/download/geoip.db" {
			t.Errorf("unexpected mirror path: %s", r.URL.Path)
		}
		_, _ = w.Write(payload)
	}))
	defer mirror.Close()

	db, err := openTestStoreErr(t)
	if err != nil {
		t.Fatalf("open store: %v", err)
	}
	defer db.Close()
	if err := db.SetUpdateSettings(&model.UpdateSettings{Acceleration: "custom", CustomMirrorURL: mirror.URL}); err != nil {
		t.Fatalf("set update settings: %v", err)
	}
	assets, err := db.ListGeoAssets()
	if err != nil || len(assets) == 0 {
		t.Fatalf("list geo assets: %v", err)
	}
	svc := newTestRouteRuleService(t, db)
	svc.runGeoAssetSync(assets[0].ID)

	updated, err := db.GetGeoAsset(assets[0].ID)
	if err != nil {
		t.Fatalf("get geo asset: %v", err)
	}
	data, readErr := os.ReadFile(updated.LocalPath)
	if readErr != nil {
		t.Fatalf("read geo database: %v", readErr)
	}
	if updated.SyncStatus != "updated" || requests != 1 || !bytes.Equal(data, payload) {
		t.Fatalf("unexpected geo sync result: status=%s requests=%d data=%q", updated.SyncStatus, requests, data)
	}
}

func TestGeneratedGeoRuleSetContentFallsBackToOfficialURL(t *testing.T) {
	payload := testBinaryRuleSet(t, 1)
	mirrorRequests := 0
	mirror := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		mirrorRequests++
		w.WriteHeader(http.StatusBadGateway)
	}))
	defer mirror.Close()
	officialRequests := 0
	official := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		officialRequests++
		_, _ = w.Write(payload)
	}))
	defer official.Close()

	db, err := openTestStoreErr(t)
	if err != nil {
		t.Fatalf("open store: %v", err)
	}
	defer db.Close()
	if err := db.SetUpdateSettings(&model.UpdateSettings{Acceleration: "custom", CustomMirrorURL: mirror.URL}); err != nil {
		t.Fatalf("set update settings: %v", err)
	}
	svc := newTestRouteRuleService(t, db)
	data, _, err := svc.generatedGeoRuleSetContent("geosite-test", official.URL)
	if err != nil {
		t.Fatalf("generated geo content: %v", err)
	}
	if !bytes.Equal(data, payload) || mirrorRequests != 1 || officialRequests != 1 {
		t.Fatalf("unexpected fallback result: data=%q mirror=%d official=%d", data, mirrorRequests, officialRequests)
	}
}

func TestGeneratedGeoRuleSetContentRejectsInvalidTag(t *testing.T) {
	db, err := openTestStoreErr(t)
	if err != nil {
		t.Fatalf("open store: %v", err)
	}
	defer db.Close()
	svc := newTestRouteRuleService(t, db)
	if _, _, err := svc.generatedGeoRuleSetContent("../geoip-cn", "https://example.com"); err == nil {
		t.Fatal("expected invalid tag error")
	}
}

func TestGeneratedGeoRuleSetContentAllowsLogicalTags(t *testing.T) {
	payload := testBinaryRuleSet(t, 1)
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		_, _ = w.Write(payload)
	}))
	defer upstream.Close()

	db, err := openTestStoreErr(t)
	if err != nil {
		t.Fatalf("open store: %v", err)
	}
	defer db.Close()
	svc := newTestRouteRuleService(t, db)
	for _, tag := range []string{"geosite-geolocation-!cn", "geosite-apple@cn", "geosite-category-ai-!cn"} {
		t.Run(tag, func(t *testing.T) {
			data, _, err := svc.generatedGeoRuleSetContent(tag, upstream.URL)
			if err != nil {
				t.Fatalf("generated geo content: %v", err)
			}
			if !bytes.Equal(data, payload) {
				t.Fatal("unexpected generated geo rule set content")
			}
		})
	}
}

func TestSyncRouteRuleSubscriptionClaimsStateBeforeReturning(t *testing.T) {
	payload := testBinaryRuleSet(t, 1)
	release := make(chan struct{})
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		<-release
		_, _ = w.Write(payload)
	}))
	defer upstream.Close()

	db, err := openTestStoreErr(t)
	if err != nil {
		t.Fatalf("open store: %v", err)
	}
	defer db.Close()
	item, err := db.CreateRouteRuleSubscription(&model.RouteRuleSubscriptionRequest{
		Name: "Blocking", Enabled: true, Tag: "blocking", URL: upstream.URL, Format: "binary",
	})
	if err != nil {
		t.Fatalf("create subscription: %v", err)
	}
	svc := newTestRouteRuleService(t, db)
	if _, err := svc.SyncSubscription(item.ID); err != nil {
		t.Fatalf("start sync: %v", err)
	}
	updated, err := db.GetRouteRuleSubscription(item.ID)
	if err != nil {
		t.Fatalf("get subscription: %v", err)
	}
	if updated.SyncStatus != "syncing" || updated.SyncProgress != 30 {
		t.Fatalf("sync state = %s %.0f, want syncing 30", updated.SyncStatus, updated.SyncProgress)
	}
	close(release)
	deadline := time.Now().Add(2 * time.Second)
	for time.Now().Before(deadline) {
		updated, err = db.GetRouteRuleSubscription(item.ID)
		if err == nil && updated.SyncStatus == "updated" {
			return
		}
		time.Sleep(10 * time.Millisecond)
	}
	t.Fatalf("sync did not complete after release: status=%s error=%v", updated.SyncStatus, err)
}

func TestRouteRulePreviewSupportsGeolocationNotCN(t *testing.T) {
	db, err := openTestStoreErr(t)
	if err != nil {
		t.Fatalf("open store: %v", err)
	}
	defer db.Close()
	svc := newTestRouteRuleService(t, db)
	if _, err := svc.Create(&model.RouteRuleRequest{
		Name: "Non-CN Proxy", Enabled: true, RuleType: "geosite", Values: []string{"geolocation-!cn"}, Outbound: "proxy",
	}); err != nil {
		t.Fatalf("create geosite rule: %v", err)
	}

	preview, err := svc.PreviewWithBaseURL("http://127.0.0.1:8080")
	if err != nil {
		t.Fatalf("preview: %v", err)
	}
	stripSystemAdBlockPreview(preview)
	const tag = "geosite-geolocation-!cn"
	foundRuleSet := false
	for _, ruleSet := range preview.RuleSets {
		if ruleSet["tag"] == tag {
			foundRuleSet = ruleSet["url"] == "http://127.0.0.1:8080/api/v1/rules/geo/rule-sets/geosite-geolocation-!cn/content"
		}
	}
	if !foundRuleSet {
		t.Fatalf("missing generated geosite rule set: %+v", preview.RuleSets)
	}
	foundRule := false
	for _, rule := range preview.Rules {
		values, _ := rule["rule_set"].([]string)
		for _, value := range values {
			if value == tag {
				foundRule = true
			}
		}
	}
	if !foundRule {
		t.Fatalf("missing generated geosite route rule: %+v", preview.Rules)
	}
}

func TestPreviewUsesGeneratedGeoRuleSetCacheEndpoint(t *testing.T) {
	db, err := openTestStoreErr(t)
	if err != nil {
		t.Fatalf("open store: %v", err)
	}
	defer db.Close()
	svc := newTestRouteRuleService(t, db)
	if _, err := svc.Create(&model.RouteRuleRequest{Name: "CN Direct", Enabled: true, RuleType: "geoip", Values: []string{"cn"}, Outbound: "direct"}); err != nil {
		t.Fatalf("create geo rule: %v", err)
	}
	preview, err := svc.PreviewWithBaseURL("http://127.0.0.1:8080")
	if err != nil {
		t.Fatalf("preview: %v", err)
	}
	stripSystemAdBlockPreview(preview)
	if len(preview.RuleSets) != 1 || preview.RuleSets[0]["url"] != "http://127.0.0.1:8080/api/v1/rules/geo/rule-sets/geoip-cn/content" || preview.RuleSets[0]["update_interval"] != "24h" {
		t.Fatalf("unexpected generated geo rule set: %+v", preview.RuleSets)
	}
}

func stripSystemAdBlockPreview(preview *model.RouteRulePreviewResponse) {
	rules := preview.Rules[:0]
	for _, rule := range preview.Rules {
		if rule["action"] == "reject" && stringListContains(rule["rule_set"], "geosite-category-ads-all") {
			continue
		}
		rules = append(rules, rule)
	}
	preview.Rules = rules
	ruleSets := preview.RuleSets[:0]
	for _, ruleSet := range preview.RuleSets {
		if ruleSet["tag"] == "geosite-category-ads-all" {
			continue
		}
		ruleSets = append(ruleSets, ruleSet)
	}
	preview.RuleSets = ruleSets
}
