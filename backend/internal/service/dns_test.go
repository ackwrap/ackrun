package service

import (
	"encoding/json"
	"errors"
	"path/filepath"
	"reflect"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/store"
)

func TestCreateFirstDNSServerSeedsDefaultLocalRealIPRule(t *testing.T) {
	db, err := store.Open(filepath.Join(t.TempDir(), "ackwrap.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()

	svc := NewDNSService(db, nil)
	if _, err := svc.CreateDNSServer(&model.DNSServerRequest{
		Tag: "dns_direct", Enabled: true, ServerType: "udp", Address: "223.5.5.5",
	}); err != nil {
		t.Fatal(err)
	}
	rules, err := svc.ListDNSRules()
	if err != nil {
		t.Fatal(err)
	}
	if len(rules) != 1 || rules[0].Server != "dns_direct" || !rules[0].Enabled {
		t.Fatalf("default DNS rules = %+v", rules)
	}
	var conditions struct {
		DomainSuffix []string `json:"domain_suffix"`
	}
	if err := json.Unmarshal([]byte(rules[0].ConditionsJSON), &conditions); err != nil {
		t.Fatal(err)
	}
	values := make(map[string]bool, len(conditions.DomainSuffix))
	for _, suffix := range conditions.DomainSuffix {
		values[suffix] = true
	}
	if len(values) != 14 || !values["lan"] || !values["local"] || !values["localhost"] {
		t.Fatalf("default local suffixes = %v", conditions.DomainSuffix)
	}

	if _, err := svc.CreateDNSServer(&model.DNSServerRequest{
		Tag: "dns_backup", Enabled: true, ServerType: "udp", Address: "114.114.114.114",
	}); err != nil {
		t.Fatal(err)
	}
	rules, err = svc.ListDNSRules()
	if err != nil {
		t.Fatal(err)
	}
	if len(rules) != 1 {
		t.Fatalf("adding another server duplicated default DNS rule: %+v", rules)
	}
	dns := mustGenerateDNS(t, NewConfigGeneratorService(db, nil))
	generatedRules, _ := dns["rules"].([]map[string]interface{})
	if len(generatedRules) < 2 || generatedRules[0]["server"] != "dns_direct" || !stringListContains(generatedRules[0]["domain_suffix"], "lan") {
		t.Fatalf("generated default local DNS rule = %+v", generatedRules)
	}
	if generatedRules[len(generatedRules)-1]["server"] != "fakeip" {
		t.Fatalf("FakeIP fallback is not last: %+v", generatedRules)
	}
}

func TestDNSServerDefaultRuleCreationIsAtomic(t *testing.T) {
	db, err := store.Open(filepath.Join(t.TempDir(), "ackwrap.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	if _, err := db.DB().Exec(`CREATE TRIGGER fail_default_dns_rule BEFORE INSERT ON dns_rules BEGIN SELECT RAISE(FAIL, 'default rule failed'); END`); err != nil {
		t.Fatal(err)
	}

	svc := NewDNSService(db, nil)
	if _, err := svc.CreateDNSServer(&model.DNSServerRequest{
		Tag: "dns_direct", Enabled: true, ServerType: "udp", Address: "223.5.5.5",
	}); err == nil {
		t.Fatal("DNS Server creation succeeded after default rule failure")
	}
	var serverCount, ruleCount, markerCount int
	if err := db.DB().QueryRow(`SELECT COUNT(*) FROM dns_servers`).Scan(&serverCount); err != nil {
		t.Fatal(err)
	}
	if err := db.DB().QueryRow(`SELECT COUNT(*) FROM dns_rules`).Scan(&ruleCount); err != nil {
		t.Fatal(err)
	}
	if err := db.DB().QueryRow(`SELECT COUNT(*) FROM app_settings WHERE key = 'dns.defaults.local_real_ip_v1'`).Scan(&markerCount); err != nil {
		t.Fatal(err)
	}
	if serverCount != 0 || ruleCount != 0 || markerCount != 0 {
		t.Fatalf("failed atomic create left server=%d rules=%d marker=%d", serverCount, ruleCount, markerCount)
	}
}

func TestEnablingFirstDNSServerSeedsDefaultLocalRealIPRule(t *testing.T) {
	db, err := store.Open(filepath.Join(t.TempDir(), "ackwrap.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	svc := NewDNSService(db, nil)
	server, err := svc.CreateDNSServer(&model.DNSServerRequest{
		Tag: "dns_direct", Enabled: false, ServerType: "udp", Address: "223.5.5.5",
	})
	if err != nil {
		t.Fatal(err)
	}
	rules, err := svc.ListDNSRules()
	if err != nil {
		t.Fatal(err)
	}
	if len(rules) != 0 {
		t.Fatalf("disabled DNS Server created default rules: %+v", rules)
	}
	if err := svc.UpdateDNSServer(server.ID, &model.DNSServerRequest{
		Tag: "dns_direct", Enabled: true, ServerType: "udp", Address: "223.5.5.5",
	}); err != nil {
		t.Fatal(err)
	}
	rules, err = svc.ListDNSRules()
	if err != nil {
		t.Fatal(err)
	}
	if len(rules) != 1 || !strings.Contains(rules[0].ConditionsJSON, `"lan"`) {
		t.Fatalf("enabling first DNS Server did not create default rule: %+v", rules)
	}
}

func TestDNSGlobalSettingsModeIsIndependentOfInbound(t *testing.T) {
	db, err := store.Open(filepath.Join(t.TempDir(), "ackwrap.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()

	svc := NewDNSService(db, nil)
	settings, err := svc.GetDNSGlobalSettings()
	if err != nil {
		t.Fatal(err)
	}
	if !settings.FakeIPEnabled {
		t.Fatal("default TUN + Mixed mode must enable FakeIP")
	}

	for _, fakeIP := range []bool{false, true} {
		for _, inbound := range []string{"tun", "mixed", "tun_mixed"} {
			if err := db.SetInboundMode(inbound); err != nil {
				t.Fatal(err)
			}
			settings.FakeIPEnabled = fakeIP
			settings.ReverseMapping = false
			if err := svc.SetDNSGlobalSettings(settings); err != nil {
				t.Fatal(err)
			}
			for _, read := range []func() (*model.DNSGlobalSettings, error){db.GetDNSGlobalSettings, svc.GetDNSGlobalSettings} {
				stored, err := read()
				if err != nil {
					t.Fatal(err)
				}
				if stored.FakeIPEnabled != fakeIP || (!fakeIP && !stored.ReverseMapping) {
					t.Fatalf("inbound=%s fakeIP=%t: stored settings = %+v", inbound, fakeIP, stored)
				}
			}
		}
	}
	// Changing only the inbound must not change the selected DNS mode.
	if err := db.SetInboundMode("mixed"); err != nil {
		t.Fatal(err)
	}
	if stored, err := svc.GetDNSGlobalSettings(); err != nil || !stored.FakeIPEnabled {
		t.Fatalf("inbound change reset DNS choice: %+v, %v", stored, err)
	}
}

func TestDNSModeRejectsInvalidPoolsWithoutSaving(t *testing.T) {
	db, err := store.Open(filepath.Join(t.TempDir(), "ackwrap.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	svc := NewDNSService(db, nil)
	settings, err := svc.GetDNSGlobalSettings()
	if err != nil {
		t.Fatal(err)
	}
	for _, pools := range [][2]string{{"invalid", "fc00::/18"}, {"fc00::/18", "fc00::/18"}, {"198.18.0.1/16", "198.18.0.0/16"}} {
		req := *settings
		req.FakeIPEnabled = false
		req.FakeIPInet4Range, req.FakeIPInet6Range = pools[0], pools[1]
		if err := svc.SetDNSGlobalSettings(&req); err == nil {
			t.Fatalf("invalid pools accepted: %v", pools)
		}
		stored, err := svc.GetDNSGlobalSettings()
		if err != nil || stored.FakeIPEnabled != settings.FakeIPEnabled || stored.FakeIPInet4Range != settings.FakeIPInet4Range {
			t.Fatalf("failed save changed DNS mode: %+v, %v", stored, err)
		}
	}
}

func TestRedirHostRetainsDeviceDNSAndRoutePolicies(t *testing.T) {
	db, generator, devices := devicePolicyFixture(t)
	setDeviceDirectDomains(t, db, devices[0], "allowed.example")
	fakeDNS := mustGenerateDNS(t, generator)
	fakeRoute, err := generator.generateRoute("direct")
	if err != nil {
		t.Fatal(err)
	}
	settings, err := db.GetDNSGlobalSettings()
	if err != nil {
		t.Fatal(err)
	}
	settings.FakeIPEnabled = false
	if err := NewDNSService(db, nil).SetDNSGlobalSettings(settings); err != nil {
		t.Fatal(err)
	}
	realDNS := mustGenerateDNS(t, generator)
	realRoute, err := generator.generateRoute("direct")
	if err != nil {
		t.Fatal(err)
	}
	if !reflect.DeepEqual(fakeRoute, realRoute) {
		t.Fatal("DNS mode switch changed device routing, rule sets, or bypass priority")
	}
	if !reflect.DeepEqual(fakeDNS["servers"], realDNS["servers"]) || fakeDNS["final"] != realDNS["final"] {
		t.Fatal("DNS mode switch changed upstreams or device DNS detours")
	}
	fakeRules := fakeDNS["rules"].([]map[string]interface{})
	if !reflect.DeepEqual(fakeRules[:len(fakeRules)-1], realDNS["rules"]) || realDNS["reverse_mapping"] != true {
		t.Fatal("redir-host changed device DNS/whitelist rules instead of only removing allocation")
	}
}

func TestDNSGlobalSettingsOmitsIndependentCacheForNewCore(t *testing.T) {
	db, err := store.Open(filepath.Join(t.TempDir(), "ackwrap.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()

	svc := NewDNSService(db, nil)
	svc.readCoreVersion = func() string { return "1.14.0-alpha.45" }
	settings, err := svc.GetDNSGlobalSettings()
	if err != nil {
		t.Fatal(err)
	}
	if settings.IndependentCacheSupported {
		t.Fatal("1.14 alpha must report independent_cache as unsupported")
	}
	settings.IndependentCache = true
	if err := svc.SetDNSGlobalSettings(settings); err != nil {
		t.Fatal(err)
	}

	svc.readCoreVersion = func() string { return "1.13.14" }
	settings, err = svc.GetDNSGlobalSettings()
	if err != nil {
		t.Fatal(err)
	}
	if settings.IndependentCache {
		t.Fatal("new-core save persisted the unsupported independent_cache setting")
	}
}

func TestDNSGlobalSettingsValidatesAndProtectsProxyFinal(t *testing.T) {
	db, err := store.Open(filepath.Join(t.TempDir(), "ackwrap.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()

	svc := NewDNSService(db, nil)
	remote, err := svc.CreateDNSServer(&model.DNSServerRequest{
		Tag: "dns_remote", Enabled: true, ServerType: "https", Address: "https://dns.example.com/dns-query", Detour: "proxy",
	})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := svc.CreateDNSServer(&model.DNSServerRequest{Tag: "dns_local", Enabled: true, ServerType: "local"}); err != nil {
		t.Fatal(err)
	}
	settings, err := svc.GetDNSGlobalSettings()
	if err != nil {
		t.Fatal(err)
	}
	settings.ProxyFinal = "missing"
	if err := svc.SetDNSGlobalSettings(settings); err == nil || !strings.Contains(err.Error(), "does not exist") {
		t.Fatalf("missing proxy final error = %v", err)
	}
	settings.ProxyFinal = "dns_local"
	if err := svc.SetDNSGlobalSettings(settings); err == nil || !strings.Contains(err.Error(), "does not support remote queries") {
		t.Fatalf("local proxy final error = %v", err)
	}
	settings.ProxyFinal = remote.Tag
	releaseSnapshot := db.HoldConfigSnapshot()
	saveDone := make(chan error, 1)
	go func() { saveDone <- svc.SetDNSGlobalSettings(settings) }()
	select {
	case err := <-saveDone:
		releaseSnapshot()
		t.Fatalf("proxy final save completed during config snapshot: %v", err)
	case <-time.After(50 * time.Millisecond):
	}
	releaseSnapshot()
	if err := <-saveDone; err != nil {
		t.Fatal(err)
	}
	stored, err := svc.GetDNSGlobalSettings()
	if err != nil {
		t.Fatal(err)
	}
	if stored.ProxyFinal != remote.Tag {
		t.Fatalf("proxy final = %q, want %q", stored.ProxyFinal, remote.Tag)
	}
	if err := svc.UpdateDNSServer(remote.ID, &model.DNSServerRequest{
		Tag: remote.Tag, Enabled: false, ServerType: remote.ServerType, Address: remote.Address, Detour: remote.Detour,
	}); err == nil || !strings.Contains(err.Error(), "Change the") {
		t.Fatalf("disable selected proxy final error = %v", err)
	}
	if err := svc.UpdateDNSServer(remote.ID, &model.DNSServerRequest{
		Tag: "dns_renamed", Enabled: true, ServerType: remote.ServerType, Address: remote.Address, Detour: remote.Detour,
	}); err == nil || !strings.Contains(err.Error(), "Change the") {
		t.Fatalf("rename selected proxy final error = %v", err)
	}
	if err := svc.UpdateDNSServer(remote.ID, &model.DNSServerRequest{
		Tag: remote.Tag, Enabled: true, ServerType: "local",
	}); err == nil || !strings.Contains(err.Error(), "Change the") {
		t.Fatalf("change selected proxy final type error = %v", err)
	}
	if err := svc.DeleteDNSServer(remote.ID); err == nil || !strings.Contains(err.Error(), "Change the") {
		t.Fatalf("delete selected proxy final error = %v", err)
	}
}

func TestDNSIndependentCacheMigrationSerializesWithSave(t *testing.T) {
	db, err := store.Open(filepath.Join(t.TempDir(), "ackwrap.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()

	svc := NewDNSService(db, nil)
	settings, err := svc.GetDNSGlobalSettings()
	if err != nil {
		t.Fatal(err)
	}
	settings.IndependentCache = true
	firstRead := make(chan struct{})
	releaseFirstRead := make(chan struct{})
	secondRead := make(chan struct{})
	var reads atomic.Int32
	svc.readCoreVersion = func() string {
		if reads.Add(1) == 1 {
			close(firstRead)
			<-releaseFirstRead
			return "1.13.14"
		}
		close(secondRead)
		return "1.14.0-alpha.45"
	}

	saveDone := make(chan error, 1)
	go func() { saveDone <- svc.SetDNSGlobalSettings(settings) }()
	<-firstRead
	migrateDone := make(chan error, 1)
	go func() {
		_, err := svc.MigrateIndependentCache("")
		migrateDone <- err
	}()
	select {
	case <-secondRead:
		close(releaseFirstRead)
		t.Fatal("migration read the new version before the in-flight save completed")
	case <-time.After(50 * time.Millisecond):
		close(releaseFirstRead)
	}
	if err := <-saveDone; err != nil {
		t.Fatal(err)
	}
	if err := <-migrateDone; err != nil {
		t.Fatal(err)
	}

	svc.readCoreVersion = func() string { return "1.13.14" }
	settings, err = svc.GetDNSGlobalSettings()
	if err != nil {
		t.Fatal(err)
	}
	if settings.IndependentCache {
		t.Fatal("new-core migration left independent_cache persisted after a concurrent save")
	}
}

func TestDNSServerRejectsControlledOptionsAndInvalidDetours(t *testing.T) {
	db, err := store.Open(filepath.Join(t.TempDir(), "ackwrap.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	svc := NewDNSService(db, nil)
	for name, request := range map[string]*model.DNSServerRequest{
		"options detour":  {Tag: "dns-options-detour", Enabled: true, ServerType: "udp", Address: "1.1.1.1", Options: map[string]interface{}{"detour": "direct"}},
		"options type":    {Tag: "dns-options-type", Enabled: true, ServerType: "udp", Address: "1.1.1.1", Options: map[string]interface{}{"type": "local"}},
		"block detour":    {Tag: "dns-block", Enabled: true, ServerType: "udp", Address: "1.1.1.1", Detour: "block"},
		"reject detour":   {Tag: "dns-reject", Enabled: true, ServerType: "udp", Address: "1.1.1.1", Detour: "reject"},
		"space detour":    {Tag: "dns-space", Enabled: true, ServerType: "udp", Address: "1.1.1.1", Detour: " proxy"},
		"unknown type":    {Tag: "dns-unknown", Enabled: true, ServerType: "unknown"},
		"missing address": {Tag: "dns-missing-address", Enabled: true, ServerType: "udp"},
		"invalid address": {Tag: "dns-invalid-address", Enabled: true, ServerType: "https", Address: "https://"},
	} {
		t.Run(name, func(t *testing.T) {
			if _, err := svc.CreateDNSServer(request); err == nil {
				t.Fatal("unsafe DNS Server configuration was accepted")
			}
		})
	}
	if _, err := svc.CreateDNSServer(&model.DNSServerRequest{
		Tag: "dns-safe-options", Enabled: true, ServerType: "udp", Address: "1.1.1.1", Options: map[string]interface{}{"headers": map[string]interface{}{"Accept": "application/dns-message"}},
	}); err != nil {
		t.Fatalf("safe DNS Server options rejected: %v", err)
	}
	if _, err := svc.CreateDNSServer(&model.DNSServerRequest{Tag: "custom-fakeip", Enabled: true, ServerType: "fakeip"}); err == nil || !strings.Contains(err.Error(), "managed automatically") {
		t.Fatalf("manual FakeIP Server error = %v", err)
	}
}

func TestDNSHostsCRUDValidationAndNormalization(t *testing.T) {
	db, err := store.Open(filepath.Join(t.TempDir(), "ackwrap.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	svc := NewDNSService(db, nil)

	created, err := svc.CreateDNSHost(&model.DNSHostRequest{
		Domain:    " API.Example.COM. ",
		Addresses: []string{"192.0.2.10", "::ffff:192.0.2.10", "2001:db8::10"},
		Enabled:   true,
		Comment:   " internal API ",
	})
	if err != nil {
		t.Fatal(err)
	}
	if created.Domain != "api.example.com" || created.Comment != "internal API" {
		t.Fatalf("normalized DNS Hosts mapping = %+v", created)
	}
	if len(created.Addresses) != 2 || created.Addresses[0] != "192.0.2.10" || created.Addresses[1] != "2001:db8::10" {
		t.Fatalf("normalized DNS Hosts addresses = %v", created.Addresses)
	}
	if _, err := svc.CreateDNSHost(&model.DNSHostRequest{Domain: "api.example.com", Addresses: []string{"192.0.2.11"}}); !errors.Is(err, ErrDNSHostDomainConflict) {
		t.Fatalf("duplicate DNS Hosts domain error = %v", err)
	}

	for name, request := range map[string]*model.DNSHostRequest{
		"wildcard domain": {Domain: "*.example.com", Addresses: []string{"192.0.2.1"}},
		"empty label":     {Domain: "api..example.com", Addresses: []string{"192.0.2.1"}},
		"invalid address": {Domain: "invalid.example.com", Addresses: []string{"not-an-ip"}},
		"missing address": {Domain: "empty.example.com"},
	} {
		t.Run(name, func(t *testing.T) {
			if _, err := svc.CreateDNSHost(request); err == nil {
				t.Fatal("invalid DNS Hosts mapping was accepted")
			}
		})
	}

	updated, err := svc.UpdateDNSHost(created.ID, &model.DNSHostRequest{
		Domain: created.Domain, Addresses: created.Addresses, Enabled: false, Comment: created.Comment,
	})
	if err != nil {
		t.Fatal(err)
	}
	if updated.Enabled {
		t.Fatal("DNS Hosts mapping was not disabled")
	}
	if _, err := svc.UpdateDNSHost(999999, &model.DNSHostRequest{Domain: "missing.example.com", Addresses: []string{"192.0.2.1"}}); !errors.Is(err, ErrDNSHostNotFound) {
		t.Fatalf("missing DNS Hosts update error = %v", err)
	}
	if err := svc.DeleteDNSHost(created.ID); err != nil {
		t.Fatal(err)
	}
	if err := svc.DeleteDNSHost(created.ID); !errors.Is(err, ErrDNSHostNotFound) {
		t.Fatalf("missing DNS Hosts delete error = %v", err)
	}
}

func TestGenerateDNSHostsBeforeExplicitAndFakeIPRules(t *testing.T) {
	db, err := store.Open(filepath.Join(t.TempDir(), "ackwrap.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	svc := NewDNSService(db, nil)
	if _, err := svc.CreateDNSServer(&model.DNSServerRequest{
		Tag: managedDNSHostsServerTag, Enabled: true, ServerType: "udp", Address: "192.0.2.53",
	}); err != nil {
		t.Fatal(err)
	}
	if _, err := svc.CreateDNSHost(&model.DNSHostRequest{
		Domain: "api.example.com", Addresses: []string{"192.0.2.10", "2001:db8::10"}, Enabled: true,
	}); err != nil {
		t.Fatal(err)
	}
	if _, err := svc.CreateDNSHost(&model.DNSHostRequest{
		Domain: "disabled.example.com", Addresses: []string{"192.0.2.11"}, Enabled: false,
	}); err != nil {
		t.Fatal(err)
	}

	dns := mustGenerateDNS(t, NewConfigGeneratorService(db, nil))
	servers, _ := dns["servers"].([]map[string]interface{})
	hostsTag := ""
	var predefined map[string]interface{}
	for _, server := range servers {
		if server["type"] == "hosts" && server["tag"] != managedDNSHostsServerTag {
			hostsTag, _ = server["tag"].(string)
			predefined, _ = server["predefined"].(map[string]interface{})
		}
	}
	if hostsTag != managedDNSHostsServerTag+"-2" {
		t.Fatalf("managed DNS Hosts server tag = %q", hostsTag)
	}
	if len(predefined) != 1 || predefined["disabled.example.com"] != nil {
		t.Fatalf("managed DNS Hosts predefined = %+v", predefined)
	}
	addresses, ok := predefined["api.example.com"].([]string)
	if !ok || len(addresses) != 2 || addresses[0] != "192.0.2.10" || addresses[1] != "2001:db8::10" {
		t.Fatalf("managed DNS Hosts addresses = %#v", predefined["api.example.com"])
	}
	rules, _ := dns["rules"].([]map[string]interface{})
	if len(rules) < 3 || rules[0]["server"] != hostsTag || !stringListContains(rules[0]["domain"], "api.example.com") || !stringListContains(rules[0]["query_type"], "A") || !stringListContains(rules[0]["query_type"], "AAAA") {
		t.Fatalf("DNS Hosts rule is not first: %+v", rules)
	}
	if rules[len(rules)-1]["server"] != "fakeip" {
		t.Fatalf("FakeIP fallback is not last: %+v", rules)
	}
}

func TestDNSRulesRejectOutboundConditionsAndFakeIPServers(t *testing.T) {
	db, err := store.Open(filepath.Join(t.TempDir(), "ackwrap.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	svc := NewDNSService(db, nil)
	if _, err := svc.CreateDNSServer(&model.DNSServerRequest{Tag: "dns_proxy", Enabled: true, ServerType: "udp", Address: "1.1.1.1"}); err != nil {
		t.Fatal(err)
	}
	if _, err := db.CreateDNSServer(&model.DNSServerRequest{Tag: "legacy_fakeip", Enabled: true, ServerType: "fakeip"}); err != nil {
		t.Fatal(err)
	}
	for name, conditions := range map[string]map[string]interface{}{
		"pure outbound":   {"outbound": []string{"proxy"}},
		"hybrid outbound": {"outbound": []string{"proxy"}, "domain_suffix": []string{"example.com"}},
		"empty outbound":  {"outbound": []string{}},
	} {
		t.Run(name, func(t *testing.T) {
			_, err := svc.CreateDNSRule(&model.DNSRuleRequest{Enabled: true, Conditions: conditions, Server: "dns_proxy"})
			if err == nil || !strings.Contains(err.Error(), "no longer support outbound") {
				t.Fatalf("legacy outbound DNS rule error = %v", err)
			}
		})
	}
	created, err := svc.CreateDNSRule(&model.DNSRuleRequest{
		Enabled: true, Conditions: map[string]interface{}{"domain_suffix": []string{"example.com"}}, Server: "dns_proxy",
	})
	if err != nil {
		t.Fatalf("explicit domain DNS rule rejected: %v", err)
	}
	for _, tag := range []string{"fakeip", "legacy_fakeip"} {
		if _, err := svc.CreateDNSRule(&model.DNSRuleRequest{Enabled: true, Conditions: map[string]interface{}{"domain_suffix": []string{"example.com"}}, Server: tag}); err == nil || !strings.Contains(err.Error(), "cannot refer to FakeIP") {
			t.Fatalf("explicit FakeIP rule server %q error = %v", tag, err)
		}
	}
	if err := svc.UpdateDNSRule(created.ID, &model.DNSRuleRequest{Enabled: true, Conditions: map[string]interface{}{"domain_suffix": []string{"example.com"}}, Server: "fakeip"}); err == nil || !strings.Contains(err.Error(), "cannot refer to FakeIP") {
		t.Fatalf("updated FakeIP rule error = %v", err)
	}
	settings, err := svc.GetDNSGlobalSettings()
	if err != nil {
		t.Fatal(err)
	}
	settings.Final = "legacy_fakeip"
	if err := svc.SetDNSGlobalSettings(settings); err == nil || !strings.Contains(err.Error(), "cannot refer to FakeIP") {
		t.Fatalf("FakeIP global final error = %v", err)
	}
}
