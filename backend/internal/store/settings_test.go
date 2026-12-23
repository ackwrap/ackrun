package store

import (
	"path/filepath"
	"testing"

	"github.com/ackwrap/ackrun/internal/model"
)

func TestExperimentalSettingsMigratesStoreRDRCToStoreDNS(t *testing.T) {
	s, err := Open(filepath.Join(t.TempDir(), "ackwrap.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()

	if _, err := s.db.Exec(`INSERT INTO app_settings (key, value, updated_at) VALUES ('experimental.cache_file.store_rdrc', 'false', 1)`); err != nil {
		t.Fatal(err)
	}
	settings, err := s.GetExperimentalSettings()
	if err != nil {
		t.Fatal(err)
	}
	if settings.CacheFileStoreDNS {
		t.Fatal("legacy disabled store_rdrc should migrate to disabled store_dns")
	}

	if err := s.SetExperimentalSettings(&model.ExperimentalSettings{CacheFileEnabled: true, CacheFileStoreDNS: true}); err != nil {
		t.Fatal(err)
	}
	var legacyCount int
	if err := s.db.QueryRow(`SELECT COUNT(*) FROM app_settings WHERE key IN ('experimental.cache_file.store_rdrc', 'experimental.cache_file.rdrc_timeout')`).Scan(&legacyCount); err != nil {
		t.Fatal(err)
	}
	if legacyCount != 0 {
		t.Fatalf("legacy cache settings remain: %d", legacyCount)
	}
}

func TestLogSettingsPersistLevelAndTimestamp(t *testing.T) {
	s, err := Open(filepath.Join(t.TempDir(), "ackwrap.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()

	if err := s.SetLogSettings(&model.LogSettings{Level: "debug", Timestamp: false}); err != nil {
		t.Fatal(err)
	}
	settings, err := s.GetLogSettings()
	if err != nil {
		t.Fatal(err)
	}
	if settings.Level != "debug" || settings.Timestamp {
		t.Fatalf("log settings = %+v, want debug without timestamp", settings)
	}
}

func TestGeneralSettingsDefaultEnabledAndPersist(t *testing.T) {
	s, err := Open(filepath.Join(t.TempDir(), "ackwrap.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()

	settings, err := s.GetGeneralSettings()
	if err != nil {
		t.Fatal(err)
	}
	if !settings.AutoStartCore || !settings.DNSMasqTakeoverEnabled {
		t.Fatalf("general settings should default to enabled: %+v", settings)
	}
	if settings.RealIPPingBypassEnabled {
		t.Fatal("Ping bypass must remain opt-in for existing installations")
	}
	if err := s.SetGeneralSettings(&model.GeneralSettings{AutoStartCore: false, DNSMasqTakeoverEnabled: false, RealIPPingBypassEnabled: true}); err != nil {
		t.Fatal(err)
	}
	settings, err = s.GetGeneralSettings()
	if err != nil {
		t.Fatal(err)
	}
	if settings.AutoStartCore || settings.DNSMasqTakeoverEnabled || !settings.RealIPPingBypassEnabled {
		t.Fatalf("disabled general settings were not persisted: %+v", settings)
	}
	settings.RealIPPingBypassEnabled = false
	if err := s.SetGeneralSettings(settings); err != nil {
		t.Fatal(err)
	}
	settings, err = s.GetGeneralSettings()
	if err != nil || settings.RealIPPingBypassEnabled {
		t.Fatalf("Ping bypass could not be disabled: settings=%+v err=%v", settings, err)
	}
}

func TestMixedInboundSettingsRoundTripAndClear(t *testing.T) {
	s, err := Open(filepath.Join(t.TempDir(), "ackwrap.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()

	if err := s.SetMixedInboundSettings(&model.MixedInboundSettings{Username: "proxy-user", Password: "short-pass"}); err != nil {
		t.Fatal(err)
	}
	settings, err := s.GetMixedInboundSettings()
	if err != nil {
		t.Fatal(err)
	}
	if settings.Username != "proxy-user" || settings.Password != "short-pass" {
		t.Fatal("mixed inbound settings did not round trip")
	}
	if err := s.SetMixedInboundSettings(&model.MixedInboundSettings{}); err != nil {
		t.Fatal(err)
	}
	settings, err = s.GetMixedInboundSettings()
	if err != nil {
		t.Fatal(err)
	}
	if settings.Username != "" || settings.Password != "" {
		t.Fatal("mixed inbound settings were not cleared")
	}
}

func TestDNSGlobalSettingsFallBackToLegacySettingsWhenUnmigrated(t *testing.T) {
	s, err := Open(filepath.Join(t.TempDir(), "ackwrap.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	if _, err := s.db.Exec(`DELETE FROM app_settings WHERE key IN ('dns.fakeip_enabled', 'dns_global.fakeip_enabled', 'dns.mode_initialized')`); err != nil {
		t.Fatal(err)
	}
	for key, value := range map[string]string{
		"dns.enabled":        "false",
		"dns.final":          "dns_legacy",
		"dns.strategy":       "ipv4_only",
		"dns.fakeip_enabled": "true",
	} {
		if _, err := s.db.Exec(`INSERT INTO app_settings (key, value, updated_at) VALUES (?, ?, 1)`, key, value); err != nil {
			t.Fatal(err)
		}
	}

	settings, err := s.GetDNSGlobalSettings()
	if err != nil {
		t.Fatal(err)
	}
	if settings.Enabled || settings.Final != "dns_legacy" || settings.Strategy != "ipv4_only" || !settings.FakeIPEnabled {
		t.Fatalf("legacy DNS fallback = %+v", settings)
	}
	if settings.FakeIPInet4Range != "198.18.0.1/16" || settings.FakeIPInet6Range != "fc00::/18" {
		t.Fatalf("default FakeIP ranges = %s, %s", settings.FakeIPInet4Range, settings.FakeIPInet6Range)
	}
	if _, err := s.db.Exec(`INSERT INTO app_settings (key, value, updated_at) VALUES ('dns_global.enabled', 'true', 2)`); err != nil {
		t.Fatal(err)
	}
	settings, err = s.GetDNSGlobalSettings()
	if err != nil {
		t.Fatal(err)
	}
	if !settings.Enabled {
		t.Fatal("explicit global DNS enabled setting did not override legacy state")
	}
}

func TestDNSGlobalSettingsPreservesPersistedFakeIPRange(t *testing.T) {
	s, err := Open(filepath.Join(t.TempDir(), "ackwrap.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	if _, err := s.db.Exec(`INSERT INTO app_settings (key, value, updated_at) VALUES ('dns_global.fakeip_inet4_range', '198.19.0.0/16', 1)`); err != nil {
		t.Fatal(err)
	}
	if _, err := s.db.Exec(`INSERT INTO app_settings (key, value, updated_at) VALUES ('dns_global.fakeip_inet6_range', 'fd00:1234::/32', 1)`); err != nil {
		t.Fatal(err)
	}

	settings, err := s.GetDNSGlobalSettings()
	if err != nil {
		t.Fatal(err)
	}
	if settings.FakeIPInet4Range != "198.19.0.0/16" {
		t.Fatalf("persisted FakeIP IPv4 range = %q", settings.FakeIPInet4Range)
	}
	if settings.FakeIPInet6Range != "fd00:1234::/32" {
		t.Fatalf("persisted FakeIP IPv6 range = %q", settings.FakeIPInet6Range)
	}
}

func TestMigrateDefaultFakeIPIPv6Range(t *testing.T) {
	databasePath := filepath.Join(t.TempDir(), "ackwrap.db")
	s, err := Open(databasePath)
	if err != nil {
		t.Fatal(err)
	}
	for _, key := range []string{"dns.fakeip_inet6_range", "dns_global.fakeip_inet6_range"} {
		if _, err := s.db.Exec(`INSERT INTO app_settings (key, value, updated_at) VALUES (?, 'fdfe:dcba:9876::/48', 1)`, key); err != nil {
			s.Close()
			t.Fatal(err)
		}
	}
	if err := s.Close(); err != nil {
		t.Fatal(err)
	}

	s, err = Open(databasePath)
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	settings, err := s.GetDNSGlobalSettings()
	if err != nil {
		t.Fatal(err)
	}
	if settings.FakeIPInet6Range != "fc00::/18" {
		t.Fatalf("migrated FakeIP IPv6 range = %q", settings.FakeIPInet6Range)
	}
	var migratedKeys int
	if err := s.db.QueryRow(`SELECT COUNT(*) FROM app_settings WHERE key IN ('dns.fakeip_inet6_range', 'dns_global.fakeip_inet6_range') AND value = 'fc00::/18'`).Scan(&migratedKeys); err != nil {
		t.Fatal(err)
	}
	if migratedKeys != 2 {
		t.Fatalf("migrated FakeIP IPv6 keys = %d, want 2", migratedKeys)
	}
}

func TestMigrateDNSIndependentCacheAcrossCoreModes(t *testing.T) {
	s, err := Open(filepath.Join(t.TempDir(), "ackwrap.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()

	migrated, err := s.MigrateDNSIndependentCache(true)
	if err != nil || !migrated {
		t.Fatalf("initial legacy-core migration = %t, %v", migrated, err)
	}
	settings, err := s.GetDNSGlobalSettings()
	if err != nil {
		t.Fatal(err)
	}
	if !settings.IndependentCache {
		t.Fatal("legacy core migration must enable independent_cache")
	}

	settings.IndependentCache = false
	if err := s.SetDNSGlobalSettings(settings); err != nil {
		t.Fatal(err)
	}
	migrated, err = s.MigrateDNSIndependentCache(true)
	if err != nil || migrated {
		t.Fatalf("repeated legacy-core migration = %t, %v", migrated, err)
	}
	settings, err = s.GetDNSGlobalSettings()
	if err != nil {
		t.Fatal(err)
	}
	if settings.IndependentCache {
		t.Fatal("repeated migration overwrote the user's legacy-core setting")
	}

	migrated, err = s.MigrateDNSIndependentCache(false)
	if err != nil || !migrated {
		t.Fatalf("transport-cache migration = %t, %v", migrated, err)
	}
	var count int
	if err := s.db.QueryRow(`SELECT COUNT(*) FROM app_settings WHERE key IN ('dns.independent_cache', 'dns_global.independent_cache')`).Scan(&count); err != nil {
		t.Fatal(err)
	}
	if count != 0 {
		t.Fatalf("transport-cache migration retained %d independent_cache settings", count)
	}

	migrated, err = s.MigrateDNSIndependentCache(true)
	if err != nil || !migrated {
		t.Fatalf("downgrade migration = %t, %v", migrated, err)
	}
	settings, err = s.GetDNSGlobalSettings()
	if err != nil {
		t.Fatal(err)
	}
	if settings.IndependentCache {
		t.Fatal("downgrade migration overwrote the user's saved preference")
	}
}

func TestUpdatePreferencesRollBackTogether(t *testing.T) {
	s, err := Open(filepath.Join(t.TempDir(), "settings.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	if _, err := s.db.Exec(`CREATE TRIGGER fail_second_preference BEFORE INSERT ON app_settings
		WHEN NEW.key LIKE 'update.%' AND EXISTS(SELECT 1 FROM app_settings WHERE key LIKE 'update.%')
		BEGIN SELECT RAISE(ABORT, 'simulated write failure'); END`); err != nil {
		t.Fatal(err)
	}
	err = s.SetUpdateSettings(&model.UpdateSettings{Acceleration: "custom", CustomMirrorURL: "https://example.invalid"})
	if err == nil {
		t.Fatal("expected a write failure")
	}
	var count int
	if err := s.db.QueryRow("SELECT count(*) FROM app_settings WHERE key LIKE 'update.%'").Scan(&count); err != nil || count != 0 {
		t.Fatalf("partial preferences persisted: %d, %v", count, err)
	}
}

func TestUpdateSettingsDefaultsToGHProxyAndPreservesCustomMirror(t *testing.T) {
	s, err := Open(filepath.Join(t.TempDir(), "ackwrap.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()

	settings, err := s.GetUpdateSettings()
	if err != nil {
		t.Fatal(err)
	}
	if settings.Acceleration != "ghproxy" || settings.CustomMirrorURL != "" {
		t.Fatalf("default update settings = %+v, want ghproxy without custom mirror", settings)
	}
	customMirrorURL := "https://mirror.example"
	if err := s.SetUpdateSettings(&model.UpdateSettings{Acceleration: "custom", CustomMirrorURL: customMirrorURL}); err != nil {
		t.Fatal(err)
	}
	settings, err = s.GetUpdateSettings()
	if err != nil {
		t.Fatal(err)
	}
	if settings.Acceleration != "custom" || settings.CustomMirrorURL != customMirrorURL {
		t.Fatalf("custom update settings = %+v", settings)
	}
	if err := s.SetUpdateSettings(&model.UpdateSettings{}); err != nil {
		t.Fatal(err)
	}
	settings, err = s.GetUpdateSettings()
	if err != nil {
		t.Fatal(err)
	}
	if settings.Acceleration != "" || settings.CustomMirrorURL != "" {
		t.Fatalf("direct update settings = %+v, want persisted empty acceleration", settings)
	}
	if err := s.SetUpdateSettings(&model.UpdateSettings{Acceleration: "jsdelivr_cdn"}); err != nil {
		t.Fatal(err)
	}
	settings, err = s.GetUpdateSettings()
	if err != nil {
		t.Fatal(err)
	}
	if settings.Acceleration != "" {
		t.Fatalf("legacy jsDelivr setting = %+v, want direct normalization", settings)
	}
}
