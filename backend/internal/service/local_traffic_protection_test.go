package service

import (
	"context"
	"errors"
	"net/netip"
	"os"
	"runtime"
	"slices"
	"strings"
	"testing"
)

type fixtureLocalTrafficFirewall struct {
	installed, tunnel bool
	calls             []string
	lan               []netip.Prefix
}

func (f *fixtureLocalTrafficFirewall) Apply(_ []byte, tunnel bool, lan []netip.Prefix) error {
	f.installed, f.tunnel, f.lan = true, tunnel, lan
	if tunnel {
		f.calls = append(f.calls, "tunnel")
	} else {
		f.calls = append(f.calls, "block")
	}
	return nil
}

func (f *fixtureLocalTrafficFirewall) IsInstalled() (bool, error) { return f.installed, nil }

func (f *fixtureLocalTrafficFirewall) Remove() error {
	f.calls = append(f.calls, "remove")
	f.installed, f.tunnel = false, false
	return nil
}

func TestLocalTrafficProtectionSurvivesCoreLifecycle(t *testing.T) {
	if runtime.GOOS != "windows" && runtime.GOOS != "darwin" {
		t.Skip("desktop TUN has no real Linux network-ownership preflight")
	}
	const config = `{
		"inbounds":[{"type":"tun","tag":"tun-in","address":["172.19.0.1/30","fd01::1/126"],"auto_route":true},
		            {"type":"mixed","listen":"127.0.0.1","listen_port":17890}],
		"dns":{"servers":[{"type":"fakeip","inet4_range":"192.168.42.0/24"}]}
	}`
	core := embeddedCoreFixture{newInstance: func([]byte) (EmbeddedCoreInstance, error) {
		return embeddedInstanceFixture{}, nil
	}}
	svc := newEmbeddedServiceFixture(t, config, core)
	firewall := &fixtureLocalTrafficFirewall{}
	svc.localTrafficFirewall = firewall
	svc.SetBeforeStopHook(func() {
		svc.mu.Lock()
		defer svc.mu.Unlock()
		// The TUN instance is a fixture with no system DNS to flush.
		svc.embeddedRun.tun = false
	})
	if _, err := svc.Start(); err != nil {
		t.Fatal(err)
	}
	if !svc.LocalTrafficProtection().CanEnable || len(firewall.calls) != 0 {
		t.Fatal("protection activated without a user setting")
	}
	status, err := svc.SetLocalTrafficProtection(true)
	if err != nil || status.Status != "protected" || !firewall.tunnel {
		t.Fatalf("activate: status=%+v error=%v", status, err)
	}
	for address, want := range map[string]bool{
		"10.2.3.4": true, "172.31.255.1": true, "192.168.41.1": true,
		"169.254.10.1": true, "fd11::5": true, "fe80::5": true,
		"192.168.42.6": false, "203.0.113.4": false, "2001:db8::5": false,
	} {
		got := slices.ContainsFunc(firewall.lan, func(prefix netip.Prefix) bool {
			return prefix.Contains(netip.MustParseAddr(address))
		})
		if got != want {
			t.Fatalf("LAN exception for %s = %t, want %t", address, got, want)
		}
	}
	if err := os.WriteFile(svc.paths.ConfigPath, []byte(strings.Replace(config, "17890", "17891", 1)), 0600); err != nil {
		t.Fatal(err)
	}
	for _, action := range []func() error{
		func() error { _, err := svc.ReloadConfig(); return err },
		func() error { _, err := svc.Restart(); return err },
		func() error { _, err := svc.Shutdown(); return err },
	} {
		if err := action(); err != nil {
			t.Fatal(err)
		}
	}
	if want := []string{"tunnel", "block", "block", "tunnel", "block", "block", "tunnel", "block"}; !slices.Equal(firewall.calls, want) {
		t.Fatalf("unexpected firewall lifecycle: %v, want %v", firewall.calls, want)
	}
	restarted := &SingboxService{
		paths: svc.paths, embeddedCore: core, realtime: NewRealtimeService(),
		coreLogs: NewCoreLogService(), localTrafficFirewall: firewall,
	}
	if status := restarted.LocalTrafficProtection(); status.Status != "blocking" {
		t.Fatalf("after backend exit: %+v", status)
	}
	if err := restarted.StartIfConfigured(true); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		if restarted.embeddedRun != nil {
			restarted.embeddedRun.releaseLease()
		}
	})
	restarted.SetBeforeStopHook(func() {
		restarted.mu.Lock()
		defer restarted.mu.Unlock()
		restarted.embeddedRun.tun = false
	})
	if _, err := restarted.Stop(); err != nil {
		t.Fatal(err)
	}
	if status := restarted.LocalTrafficProtection(); status.Status != "paused" || !status.Enabled || firewall.installed {
		t.Fatalf("after explicit stop: %+v", status)
	}
	calls := len(firewall.calls)
	if _, err := restarted.Restart(); !errors.Is(err, ErrCoreNotReady) {
		t.Fatalf("restart after manual stop: %v", err)
	}
	if status := restarted.LocalTrafficProtection(); status.Status != "paused" || len(firewall.calls) != calls {
		t.Fatalf("restart re-armed protection on a stopped core: %+v, %v", status, firewall.calls)
	}
	restarted.SetStartHooks(nil, func(context.Context) error {
		return errors.New("synthetic startup synchronization failure")
	})
	if _, err := restarted.Start(); err == nil {
		t.Fatal("startup failure was ignored")
	}
	if status := restarted.LocalTrafficProtection(); status.Status != "blocking" || !firewall.installed || firewall.tunnel {
		t.Fatalf("failed startup must leave the firewall blocking: %+v", status)
	}
}
