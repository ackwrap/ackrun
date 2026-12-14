package store

import (
	"path/filepath"
	"testing"
)

func TestApplicationDNSDefaultsOnlyOnFirstInstall(t *testing.T) {
	path := filepath.Join(t.TempDir(), "ackwrap.db")
	db, err := OpenApplication(path)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	settings, err := db.GetDNSGlobalSettings()
	if err != nil || !settings.Enabled || settings.Final != "dns_ali_udp" || settings.ProxyFinal != "dns_google" ||
		settings.Strategy != "" || settings.ClientSubnet != "" || settings.CacheCapacity != 4096 ||
		settings.DisableCache || settings.DisableExpire || !settings.ReverseMapping || !settings.FakeIPEnabled ||
		settings.FakeIPInet4Range != "198.18.0.1/16" || settings.FakeIPInet6Range != "fc00::/18" {
		t.Fatalf("initial DNS settings: %+v, %v", settings, err)
	}
	servers, err := db.ListDNSServers()
	if err != nil || len(servers) != 5 {
		t.Fatalf("got %d resolvers: %v", len(servers), err)
	}
	for i, tag := range []string{"dns_ali_udp", "dns_114", "dns_cloudflare", "dns_google", "dns_tencent"} {
		server := servers[i]
		if !server.Enabled || server.Tag != tag || (server.Detour == "proxy") != (i == 2 || i == 3) {
			t.Fatalf("unexpected resolver at index %d: %+v", i, server)
		}
	}
	rules, err := db.ListDNSRules()
	if err != nil || len(rules) != 1 || rules[0].Server != settings.Final {
		t.Fatalf("unexpected real-IP exceptions: %+v, %v", rules, err)
	}
	settings.FakeIPEnabled = false
	settings.Final = "dns_114"
	if err := db.SetDNSGlobalSettings(settings); err != nil {
		t.Fatal(err)
	}
	if err := db.DeleteDNSServer(servers[4].ID); err != nil {
		t.Fatal(err)
	}
	if err := db.Close(); err != nil {
		t.Fatal(err)
	}
	db, err = OpenApplication(path)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	settings, err = db.GetDNSGlobalSettings()
	if err != nil || settings.Final != "dns_114" || settings.FakeIPEnabled || settings.Strategy != "" {
		t.Fatalf("saved settings overwritten: %+v, %v", settings, err)
	}
	if servers, err := db.ListDNSServers(); err != nil || len(servers) != 4 {
		t.Fatalf("deleted server restored on restart: %v", err)
	}
}

func TestApplicationUpgradePreservesEmptyDNSList(t *testing.T) {
	path := filepath.Join(t.TempDir(), "existing.db")
	old, err := Open(path)
	if err != nil {
		t.Fatal(err)
	}
	if err := old.Close(); err != nil {
		t.Fatal(err)
	}
	db, err := OpenApplication(path)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	if servers, err := db.ListDNSServers(); err != nil || len(servers) != 0 {
		t.Fatalf("upgrade seeded %d resolvers: %v", len(servers), err)
	}
}
