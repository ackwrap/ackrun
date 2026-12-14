//go:build linux

package service

import (
	"bytes"
	"errors"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/ackwrap/ackrun/internal/model"
)

func reloadDNSMasqConfig(level string) string {
	return fmt.Sprintf(`{"log":{"level":%q},"inbounds":[{"type":"tun","tag":"tun-in"},
		{"type":"direct","tag":%q,"listen":"127.0.0.1","listen_port":%d}],
		"dns":{},"route":{"rules":[{"inbound":%q,"action":"hijack-dns"}]}}`,
		level, dnsInboundTag, defaultDNSInboundPort, dnsInboundTag)
}

func reloadDNSMasqFixture(t *testing.T, constructor func([]byte) (EmbeddedCoreInstance, error)) (
	*SingboxService, *fakeDNSMasqCommands, dnsmasqOptionsSnapshot, string,
) {
	t.Helper()
	conn, err := net.ListenPacket("udp4", fmt.Sprintf("127.0.0.1:%d", defaultDNSInboundPort))
	if err != nil {
		t.Skipf("isolated DNS fixture port unavailable: %v", err)
	}
	done := make(chan struct{})
	go func() {
		defer close(done)
		buf := make([]byte, 512)
		for {
			n, peer, err := conn.ReadFrom(buf)
			if err != nil {
				return
			}
			if n >= 12 {
				buf[2] |= 0x80
				_, _ = conn.WriteTo(buf[:n], peer)
			}
		}
	}()
	t.Cleanup(func() { _ = conn.Close(); <-done })

	// Never run real OpenWrt commands. The fake core has no auto_route and
	// owns no network resources. Capture only the requested DNS cache signal.
	bin := t.TempDir()
	signals := filepath.Join(t.TempDir(), "dnsmasq-signals")
	t.Setenv("PATH", bin)
	t.Setenv("ACKWRAP_TEST_DNS_SIGNALS", signals)
	if err := os.WriteFile(filepath.Join(bin, "ubus"), []byte("#!/bin/sh\nprintf '%s\\n' \"$*\" >> \"$ACKWRAP_TEST_DNS_SIGNALS\"\n"), 0700); err != nil {
		t.Fatal(err)
	}
	oldDNS := dnsmasqOptionsSnapshot{Section: "fixture", ServersExist: true, Servers: []string{"192.0.2.53"}}
	fake := &fakeDNSMasqCommands{snapshot: oldDNS}
	if constructor == nil {
		constructor = func([]byte) (EmbeddedCoreInstance, error) { return embeddedInstanceFixture{}, nil }
	}
	core := newEmbeddedServiceFixture(t, reloadDNSMasqConfig("info"), embeddedCoreFixture{newInstance: constructor})
	db, err := openTestStoreErr(t)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	if err := db.SetGeneralSettings(&model.GeneralSettings{DNSMasqTakeoverEnabled: true}); err != nil {
		t.Fatal(err)
	}
	dns, err := db.GetDNSGlobalSettings()
	if err != nil {
		t.Fatal(err)
	}
	dns.Enabled = true
	if err := db.SetDNSGlobalSettings(dns); err != nil {
		t.Fatal(err)
	}
	core.store = db
	core.dnsmasqSupported = func() bool { return true }
	core.dnsmasq = newFakeOpenWrtDNSMasqLifecycle(t, fake)
	if _, err := core.Start(); err != nil {
		t.Fatal(err)
	}
	return core, fake, oldDNS, signals
}

func TestCoreReloadKeepsVerifiedDNSMasqForwarding(t *testing.T) {
	core, fake, original, signals := reloadDNSMasqFixture(t, nil)
	record := core.dnsmasq.(*openWrtDNSMasqLifecycle).statePath
	before, err := os.ReadFile(record)
	if err != nil {
		t.Fatal(err)
	}
	fake.usedDeltaDir = false
	live := core.embeddedRun
	if err := os.WriteFile(core.paths.ConfigPath, []byte(reloadDNSMasqConfig("debug")), 0600); err != nil {
		t.Fatal(err)
	}
	if _, err := core.ReloadConfig(); err != nil {
		t.Fatal(err)
	}
	if core.embeddedRun == live || !core.embeddedRun.dnsmasqTakeover {
		t.Fatal("new config was not started with DNS takeover")
	}
	after, err := os.ReadFile(record)
	if err != nil || !bytes.Equal(after, before) || fake.restartCalls != 1 || fake.usedDeltaDir {
		t.Fatalf("reload changed DNS forwarding: restarts=%d UCI_write=%t error=%v", fake.restartCalls, fake.usedDeltaDir, err)
	}
	data, err := os.ReadFile(signals)
	if err != nil || strings.Count(string(data), "\n") != 1 || !strings.Contains(string(data), `"signal":1`) {
		t.Fatalf("expected a single post-start cache signal, got %q: %v", data, err)
	}
	if _, err := core.Stop(); err != nil {
		t.Fatal(err)
	}
	if fake.restartCalls != 2 || !dnsmasqSnapshotsEqual(fake.snapshot, original) {
		t.Fatal("manual stop no longer restores original DNS")
	}
}

func TestCoreReloadRestoresDNSMasqWhenTakeoverRemoved(t *testing.T) {
	core, fake, original, _ := reloadDNSMasqFixture(t, nil)
	if err := os.WriteFile(core.paths.ConfigPath, []byte(`{"inbounds":[]}`), 0600); err != nil {
		t.Fatal(err)
	}
	if _, err := core.ReloadConfig(); err != nil {
		t.Fatal(err)
	}
	if core.embeddedRun.dnsmasqTakeover || fake.restartCalls != 2 || !dnsmasqSnapshotsEqual(fake.snapshot, original) {
		t.Fatal("reload kept DNS pointing to a listener the new config does not have")
	}
	if _, err := core.Stop(); err != nil {
		t.Fatal(err)
	}
}

func TestCoreReloadRechecksRetainedDNSMasqBeforeReportingReady(t *testing.T) {
	core, fake, _, _ := reloadDNSMasqFixture(t, nil)
	oldBytes := bytes.Clone(core.embeddedRun.config)
	manager := core.dnsmasq.(*openWrtDNSMasqLifecycle)
	run := manager.run
	failVerification := false
	manager.run = func(stdin, path string, args ...string) ([]byte, error) {
		if failVerification && path == manager.initPath && args[0] == "running" {
			failVerification = false
			return nil, errors.New("synthetic dnsmasq stopped during reload")
		}
		return run(stdin, path, args...)
	}
	core.SetBeforeStopHook(func() {
		failVerification = true
		core.SetBeforeStopHook(nil)
	})
	if err := os.WriteFile(core.paths.ConfigPath, []byte(reloadDNSMasqConfig("debug")), 0600); err != nil {
		t.Fatal(err)
	}
	_, err := core.ReloadConfig()
	if err == nil || !strings.Contains(err.Error(), "The previous core instance was restored") || !core.IsRunning() {
		t.Fatalf("lost DNS verification failure or rollback: %v", err)
	}
	if !bytes.Equal(core.embeddedRun.config, oldBytes) || fake.restartCalls != 3 {
		t.Fatal("rollback did not restore the previous core and DNS takeover")
	}
	if _, err := core.Stop(); err != nil {
		t.Fatal(err)
	}
}

func TestFailedCoreReloadRestoresRetainedDNSMasqWithoutCore(t *testing.T) {
	failCreate := false
	core, fake, original, _ := reloadDNSMasqFixture(t, func([]byte) (EmbeddedCoreInstance, error) {
		if failCreate {
			return nil, errors.New("synthetic construction failure after preflight")
		}
		return embeddedInstanceFixture{}, nil
	})
	core.SetBeforeStopHook(func() { failCreate = true })
	if err := os.WriteFile(core.paths.ConfigPath, []byte(reloadDNSMasqConfig("debug")), 0600); err != nil {
		t.Fatal(err)
	}
	_, err := core.ReloadConfig()
	if err == nil || !strings.Contains(err.Error(), "Could not restore the previous core instance") || core.IsRunning() {
		t.Fatalf("expected replacement and rollback to fail with no running core: %v", err)
	}
	if !dnsmasqSnapshotsEqual(fake.snapshot, original) || fake.restartCalls != 2 {
		t.Fatal("failed reload left dnsmasq forwarding to a closed listener")
	}
}

func TestLivePolicyDNSMasqCacheRetry(t *testing.T) {
	live := &deviceLiveFixture{}
	core, fake, _, signals := reloadDNSMasqFixture(t, func([]byte) (EmbeddedCoreInstance, error) { return live, nil })
	defer core.Stop()
	fake.usedDeltaDir = false
	run := core.embeddedRun
	data := strings.Replace(reloadDNSMasqConfig("info"), `"dns":{}`, `"dns":{"servers":[{"type":"local","tag":"local"}]}`, 1)
	bin := filepath.Join(os.Getenv("PATH"), "ubus")
	original, err := os.ReadFile(bin)
	if err != nil {
		t.Fatal(err)
	}
	if err = os.WriteFile(bin, []byte("#!/bin/sh\nexit 1\n"), 0700); err != nil {
		t.Fatal(err)
	}
	retryState := &ConfigReconcileState{}
	attempt := func() error {
		_, err := core.reloadConfig(func() (*coreLaunchConfig, error) {
			plan, err := core.checkCoreLaunch(&coreConfigSnapshot{Data: []byte(data), BaseDigest: run.snapshot.BaseDigest})
			if err != nil {
				return nil, err
			}
			var diff DeviceConfigChanges
			if err = core.planPublication(plan, run.snapshot, &diff, retryState); err != nil {
				return nil, err
			}
			if diff.Restart {
				t.Fatal("unexpected restart")
			}
			return plan, nil
		})
		return err
	}
	if err := attempt(); !errors.Is(err, errLiveDNSFlush) || !run.pendingDNSFlush || len(live.revocations) != 1 {
		t.Fatalf("lost post-publication cache failure: %v", err)
	}
	if err = os.WriteFile(bin, original, 0700); err != nil {
		t.Fatal(err)
	}
	if err := attempt(); err != nil {
		t.Fatal(err)
	}
	sent, err := os.ReadFile(signals)
	if err != nil || strings.Count(string(sent), "\n") != 1 || core.embeddedRun != run || fake.restartCalls != 1 || fake.usedDeltaDir || retryState.Applied != "hot" || run.pendingDNSFlush || len(live.revocations) != 1 {
		t.Fatal("retry replaced policy or rewrote dnsmasq instead of flushing cache")
	}
}
