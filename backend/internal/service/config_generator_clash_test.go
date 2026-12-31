package service

import (
	"encoding/json"
	"fmt"
	"net"
	"strings"
	"testing"

	"github.com/ackwrap/ackrun/internal/model"
)

func TestGeneratedClashModeNeedsNoListener(t *testing.T) {
	core := &configGeneratorCoreStub{}
	svc, db, _ := newScheduledRestartConfigGenerator(t, core)
	addNodeBypassNodes(t, db, "192.0.2.15")
	if _, err := db.CreateDNSServer(&model.DNSServerRequest{
		Tag: "dns_proxy", Enabled: true, ServerType: "udp", Address: "192.0.2.53",
	}); err != nil {
		t.Fatal(err)
	}
	svc.SetRuntimeAPISecret("fixture-runtime")
	if _, err := db.DB().Exec(`INSERT OR REPLACE INTO app_settings(key, value, updated_at) VALUES
		('experimental.clash_api.port','9097',1), ('experimental.clash_api.secret','fixture-legacy',1)`); err != nil {
		t.Fatal(err)
	}
	for _, mode := range []string{"rule", "global", "direct"} {
		if err := db.SetProxyMode(mode); err != nil {
			t.Fatal(err)
		}
		result, err := svc.GenerateCurrent()
		if err != nil {
			t.Fatal(err)
		}
		if !result.Valid {
			t.Fatalf("generated config is invalid: %s", result.Error)
		}
		clashAPI := result.Config["experimental"].(map[string]interface{})["clash_api"].(map[string]interface{})
		if len(clashAPI) != 1 || clashAPI["default_mode"] != mode {
			t.Fatal("expected only the selected mode in the embedded API options")
		}
	}
	if reloads, restarts := core.calls(); reloads != 0 || restarts != 0 {
		t.Fatal("generating a config must not restart the core")
	}
}

func TestLegacyClashListenerRemovedOnlyFromManagedRuntime(t *testing.T) {
	const old = `{"experimental":{"clash_api":{"external_controller":"127.0.0.1:19090","secret":"fixture",
		"default_mode":"rule","access_control_allow_origin":[],"access_control_allow_private_network":false},
		"cache_file":{"enabled":true}}}`
	const custom = `{"experimental":{"clash_api":{"external_controller":"127.0.0.1:19090","secret":"fixture",
		"default_mode":"rule"},"cache_file":{"enabled":true}}}`
	dashboard := strings.Replace(old, `"127.0.0.1:19090"`, `"0.0.0.0:19090","external_ui":"dashboard"`, 1)
	for _, test := range []struct {
		data          string
		managed, keep bool
	}{
		{old, false, false},
		{old, true, false},
		{custom, false, true},
		{custom, true, false},
		{dashboard, false, false},
		{strings.Replace(dashboard, "0.0.0.0", "192.0.2.2", 1), false, true},
		{strings.Replace(dashboard, "fixture", "", 1), false, true},
	} {
		got, err := withoutGeneratedClashListener([]byte(test.data), test.managed)
		if err != nil {
			t.Fatal(err)
		}
		var config struct {
			Experimental map[string]map[string]any `json:"experimental"`
		}
		if err := json.Unmarshal(got, &config); err != nil {
			t.Fatal(err)
		}
		clash := config.Experimental["clash_api"]
		if clash["default_mode"] != "rule" || config.Experimental["cache_file"]["enabled"] != true {
			t.Fatal("listener migration dropped mode or cache")
		}
		if test.keep && string(got) != test.data || !test.keep && (clash["external_controller"] != nil || clash["secret"] != nil) {
			t.Fatal("unexpected controller handling")
		}
	}
}

func TestLegacyClashPortOccupiedDuringStartupAndReload(t *testing.T) {
	occupied, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = occupied.Close() })
	config := fmt.Sprintf(`{"experimental":{"clash_api":{"external_controller":%q,
		"default_mode":"rule","access_control_allow_origin":[],"access_control_allow_private_network":false}}}`, occupied.Addr().String())
	svc := startRuleTestCore(t, config, false)
	if err := svc.checkEmbeddedControl(); err != nil {
		t.Fatal(err)
	}
	reloadTestRules(t, svc, strings.Replace(config, `"rule"`, `"direct"`, 1))
	if err := svc.checkEmbeddedControl(); err != nil {
		t.Fatal(err)
	}
}
