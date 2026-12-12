package service

import (
	"crypto/sha256"
	"encoding/hex"
	"path/filepath"
	"strings"
	"testing"

	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/store"
)

func TestMCPTokenLifecycleAndSeparateSSHScope(t *testing.T) {
	db, err := store.Open(filepath.Join(t.TempDir(), "test.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	svc := NewMCPService(db)
	initial, err := svc.Settings()
	if err != nil || initial.Enabled || initial.TokenConfigured || initial.EndpointPath != "/mcp" ||
		initial.AccessMode != model.MCPAccessModeReadOnly || initial.ToolProfile != model.MCPToolProfileCompact {
		t.Fatalf("unexpected default MCP configuration: %+v err=%v", initial, err)
	}
	if _, err := svc.UpdateSettings(model.MCPSettingsRequest{Enabled: true}); err == nil {
		t.Fatal("enabled without a token")
	}
	issued, err := svc.UpdateSettings(model.MCPSettingsRequest{Enabled: true, GenerateToken: true})
	if err != nil || len(issued.Token) < 32 {
		t.Fatalf("issue token: %v", err)
	}
	if issued.AccessMode != model.MCPAccessModeReadOnly || issued.ToolProfile != model.MCPToolProfileCompact {
		t.Fatalf("fresh install enable did not keep default read_only/compact policy: %+v", issued)
	}
	stored, err := db.GetMCPConfig()
	if err != nil || stored.TokenHash == issued.Token || strings.Contains(stored.TokenHash, issued.Token) {
		t.Fatal("plaintext token persisted")
	}
	assertAuth := func(token string, wantEnabled, wantAuthenticated bool) {
		t.Helper()
		enabled, authenticated, err := svc.Authenticate(token)
		if err != nil || enabled != wantEnabled || authenticated != wantAuthenticated {
			t.Fatalf("authentication mismatch: enabled=%t authenticated=%t err=%v", enabled, authenticated, err)
		}
	}
	assertAuth(issued.Token, true, true)
	assertAuth("", true, false)
	assertAuth("invalid", true, false)
	settings, _ := svc.Settings()
	if settings.Token != "" {
		t.Fatal("settings read returned plaintext token")
	}
	ssh := NewSSHMCPService(db)
	sshToken, err := ssh.UpdateSettings(model.SSHMCPSettingsRequest{Enabled: true, GenerateToken: true})
	if err != nil {
		t.Fatal(err)
	}
	assertAuth(sshToken.Token, true, false)
	_, accepted, _ := ssh.Authenticate(issued.Token)
	if accepted {
		t.Fatal("application MCP token authenticated SSH MCP")
	}
	for _, request := range []model.MCPSettingsRequest{
		{Enabled: true, Token: "short"},
		{Enabled: true, Token: strings.Repeat("a", 257)},
		{Enabled: true, Token: strings.Repeat("a", 32) + " "},
		{Enabled: true, Token: strings.Repeat("a", 32), GenerateToken: true},
	} {
		if _, err := svc.UpdateSettings(request); err == nil {
			t.Fatal("invalid token update accepted")
		}
		assertAuth(issued.Token, true, true)
	}
	rotated, err := svc.UpdateSettings(model.MCPSettingsRequest{Enabled: true, GenerateToken: true})
	if err != nil {
		t.Fatal(err)
	}
	assertAuth(issued.Token, true, false)
	assertAuth(rotated.Token, true, true)
	if _, err := svc.UpdateSettings(model.MCPSettingsRequest{Enabled: false}); err != nil {
		t.Fatal(err)
	}
	assertAuth(rotated.Token, false, false)
	if _, err := svc.UpdateSettings(model.MCPSettingsRequest{Enabled: true}); err != nil {
		t.Fatal(err)
	}
	assertAuth(rotated.Token, true, true)

	updatedPolicy, err := svc.UpdateSettings(model.MCPSettingsRequest{
		Enabled:     true,
		AccessMode:  model.MCPAccessModeControl,
		ToolProfile: model.MCPToolProfileFull,
	})
	if err != nil || updatedPolicy.AccessMode != model.MCPAccessModeControl || updatedPolicy.ToolProfile != model.MCPToolProfileFull {
		t.Fatalf("update MCP policy failed: %+v err=%v", updatedPolicy, err)
	}
	_, authed, sessionPolicy, err := svc.AuthenticateSession(rotated.Token)
	if err != nil || !authed || sessionPolicy.AccessMode != model.MCPAccessModeControl || sessionPolicy.ToolProfile != model.MCPToolProfileFull {
		t.Fatalf("session policy mismatch: %+v err=%v", sessionPolicy, err)
	}
	for _, bad := range []model.MCPSettingsRequest{
		{Enabled: true, AccessMode: "invalid"},
		{Enabled: true, ToolProfile: "invalid"},
	} {
		if _, err := svc.UpdateSettings(bad); err == nil {
			t.Fatalf("accepted invalid MCP policy: %+v", bad)
		}
	}
}

func TestMCPPolicyDefaultsLegacyUpgradeAndFailClosed(t *testing.T) {
	db, err := store.Open(filepath.Join(t.TempDir(), "policy.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	svc := NewMCPService(db)

	// 1. Fresh install defaults to read_only + compact.
	fresh, err := svc.Settings()
	if err != nil {
		t.Fatal(err)
	}
	if fresh.AccessMode != model.MCPAccessModeReadOnly || fresh.ToolProfile != model.MCPToolProfileCompact {
		t.Fatalf("expected fresh defaults read_only/compact, got %+v", fresh)
	}

	// 2. Saving a custom policy before enabling/generating a token must persist cleanly.
	preSaved, err := svc.UpdateSettings(model.MCPSettingsRequest{
		Enabled:     false,
		AccessMode:  model.MCPAccessModeControl,
		ToolProfile: model.MCPToolProfileFull,
	})
	if err != nil {
		t.Fatal(err)
	}
	if preSaved.Enabled || preSaved.TokenConfigured ||
		preSaved.AccessMode != model.MCPAccessModeControl || preSaved.ToolProfile != model.MCPToolProfileFull {
		t.Fatalf("unexpected pre-enable saved settings: %+v", preSaved)
	}
	reloaded, err := svc.Settings()
	if err != nil {
		t.Fatal(err)
	}
	if reloaded.AccessMode != model.MCPAccessModeControl || reloaded.ToolProfile != model.MCPToolProfileFull {
		t.Fatalf("reloaded pre-enable policy was clobbered: %+v", reloaded)
	}

	// 3. Legacy upgrade (configured token with empty policy columns) preserves full/full.
	legacyToken := strings.Repeat("k", 40)
	legacySum := sha256.Sum256([]byte(legacyToken))
	legacyHash := hex.EncodeToString(legacySum[:])
	if err := db.SetMCPConfig(store.MCPConfig{
		Enabled:   true,
		TokenHash: legacyHash,
	}); err != nil {
		t.Fatal(err)
	}
	legacySettings, err := svc.Settings()
	if err != nil {
		t.Fatal(err)
	}
	if legacySettings.AccessMode != model.MCPAccessModeFull || legacySettings.ToolProfile != model.MCPToolProfileFull {
		t.Fatalf("legacy upgrade did not preserve full/full: %+v", legacySettings)
	}
	enabled, authed, legacyPolicy, err := svc.AuthenticateSession(legacyToken)
	if err != nil || !enabled || !authed ||
		legacyPolicy.AccessMode != model.MCPAccessModeFull || legacyPolicy.ToolProfile != model.MCPToolProfileFull {
		t.Fatalf("legacy session policy mismatch: enabled=%t authed=%t policy=%+v err=%v", enabled, authed, legacyPolicy, err)
	}

	// Disabled legacy install with an existing token hash also defaults to full/full.
	if err := db.SetMCPConfig(store.MCPConfig{
		Enabled:   false,
		TokenHash: legacyHash,
	}); err != nil {
		t.Fatal(err)
	}
	legacyDisabled, err := svc.Settings()
	if err != nil {
		t.Fatal(err)
	}
	if legacyDisabled.AccessMode != model.MCPAccessModeFull || legacyDisabled.ToolProfile != model.MCPToolProfileFull {
		t.Fatalf("disabled legacy upgrade did not preserve full/full: %+v", legacyDisabled)
	}

	// 4. Invalid/corrupted stored policy fails closed to read_only + compact.
	if err := db.SetMCPConfig(store.MCPConfig{
		Enabled:     true,
		TokenHash:   legacyHash,
		AccessMode:  "corrupted_mode",
		ToolProfile: "corrupted_profile",
	}); err != nil {
		t.Fatal(err)
	}
	corruptedSettings, err := svc.Settings()
	if err != nil {
		t.Fatal(err)
	}
	if corruptedSettings.AccessMode != model.MCPAccessModeReadOnly || corruptedSettings.ToolProfile != model.MCPToolProfileCompact {
		t.Fatalf("invalid stored policy did not fail closed: %+v", corruptedSettings)
	}
	enabled, authed, corruptedPolicy, err := svc.AuthenticateSession(legacyToken)
	if err != nil || !enabled || !authed ||
		corruptedPolicy.AccessMode != model.MCPAccessModeReadOnly || corruptedPolicy.ToolProfile != model.MCPToolProfileCompact {
		t.Fatalf("invalid stored session policy did not fail closed: enabled=%t authed=%t policy=%+v err=%v", enabled, authed, corruptedPolicy, err)
	}
}
