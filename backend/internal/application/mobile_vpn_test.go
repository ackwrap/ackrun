package application

import (
	"encoding/json"
	"errors"
	"net/http"
	"os"
	"strings"
	"testing"

	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/service"
)

func TestFreshInstallRequiresNodeBeforeActivation(t *testing.T) {
	f := newEmbeddedBridgeFixture(t)
	for _, path := range []string{"/config/default", "/core/start"} {
		body := f.api(http.MethodPost, path, nil, bridgeAdminToken, http.StatusConflict)
		if !strings.Contains(string(body), "NO_ENABLED_NODES") {
			t.Fatalf("%s missing actionable error: %s", path, body)
		}
	}
	if err := f.app.ConnectVPN(); !errors.Is(err, service.ErrNoEnabledNodes) {
		t.Fatalf("VPN startup without nodes: %v", err)
	}
	if f.paths.HasActiveConfigFile() || f.app.singbox.IsRunning() {
		t.Fatal("started or created a direct profile without nodes")
	}
	f.node(1080)
	f.api(http.MethodPost, "/config/default", nil, bridgeAdminToken, http.StatusOK)
	if !f.paths.HasActiveConfigFile() || f.app.singbox.IsRunning() {
		t.Fatal("manual generation must select the profile without starting the core")
	}
	raw, err := os.ReadFile(f.paths.ConfigPath)
	if err != nil {
		t.Fatal(err)
	}
	var profile struct {
		DNS struct {
			Servers []struct{ Tag, Detour string }
			Reverse bool `json:"reverse_mapping"`
			Cache   int  `json:"cache_capacity"`
		}
	}
	if err := json.Unmarshal(raw, &profile); err != nil {
		t.Fatal(err)
	}
	resolvers := map[string]string{}
	for _, server := range profile.DNS.Servers {
		resolvers[server.Tag] = server.Detour
	}
	for _, tag := range []string{"dns_ali_udp", "dns_114", "dns_cloudflare", "dns_google", "dns_tencent", "fakeip"} {
		if _, found := resolvers[tag]; !found {
			t.Errorf("missing generated DNS resolver %s", tag)
		}
	}
	if resolvers["dns_google"] != "proxy" || resolvers["dns_cloudflare"] != "proxy" ||
		!profile.DNS.Reverse || profile.DNS.Cache != 4096 {
		t.Fatal("generated profile lost DNS defaults")
	}
}

func TestConnectVPNDoesNotReplaceInvalidManagedProfileWithDirect(t *testing.T) {
	f := newEmbeddedBridgeFixture(t)
	node := f.node(1080)
	if err := f.app.store.SetConfigGenerateRequest(&model.ConfigGenerateRequest{TUNIPv4Address: "invalid"}); err != nil {
		t.Fatal(err)
	}
	for _, enabled := range []bool{true, false} {
		if err := f.app.store.SetNodeEnabled(node.UID, enabled); err != nil {
			t.Fatal(err)
		}
		err := f.app.ConnectVPN()
		if err == nil || !strings.Contains(err.Error(), "prepare VPN configuration") || f.paths.HasActiveConfigFile() || f.app.singbox.IsRunning() {
			t.Fatalf("initial configuration error was lost (enabled=%v): %v", enabled, err)
		}
	}
}

func TestFailedVPNStartKeepsMeshRecoveryUntilDisconnect(t *testing.T) {
	f := newEmbeddedBridgeFixture(t)
	// A saved intent without its identity enters the retry window without dialing.
	if err := os.WriteFile(f.paths.AckTierResumePath(), []byte("https://mesh.invalid\n"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := f.app.ConnectVPN(); !errors.Is(err, service.ErrNoEnabledNodes) {
		t.Fatalf("missing proxy configuration should still be reported: %v", err)
	}
	resume := f.app.resumeCtx
	if resume == nil || resume.Err() != nil {
		t.Fatal("mesh recovery was skipped with a missing proxy node")
	}
	f.app.ResumeAckTierAsync()
	if resume != f.app.resumeCtx {
		t.Fatal("concurrent resume attempts were not coalesced")
	}
	if err := f.app.DisconnectVPN(); err != nil {
		t.Fatal(err)
	}
	if resume.Err() == nil {
		t.Fatal("explicit disconnect left a pending mesh retry")
	}
	if _, err := os.Stat(f.paths.AckTierResumePath()); err != nil {
		t.Fatal("suspending the VPN lost mesh intent")
	}
}
