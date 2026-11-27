//go:build linux

package service

import (
	"bytes"
	"os"
	"strings"
	"testing"

	"github.com/ackwrap/ackrun/internal/model"
)

func TestEmbeddedDaemonRecoveryUsesAppliedConfigAndRespectsStop(t *testing.T) {
	const applied = `{"route":{"final":"running-config"}}`
	const candidate = `{"route":{"final":"unapproved-config"}}`
	fixture := embeddedCoreFixture{newInstance: func([]byte) (EmbeddedCoreInstance, error) {
		return embeddedInstanceFixture{}, nil
	}}
	first := newEmbeddedServiceFixture(t, applied, fixture)
	reopen := func() *SingboxService {
		return &SingboxService{
			paths: first.paths, realtime: NewRealtimeService(),
			coreLogs: NewCoreLogService(), embeddedCore: fixture,
		}
	}
	if _, err := first.Start(); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(first.paths.ConfigPath, []byte(candidate), 0600); err != nil {
		t.Fatal(err)
	}
	// Simulate loss of the Go process without changing the durable intent.
	if _, err := first.stop("test simulates exit without Shutdown"); err != nil {
		t.Fatal(err)
	}
	restarted := reopen()
	if err := restarted.StartIfConfigured(false); err != nil {
		t.Fatal(err)
	}
	if !restarted.IsRunning() || !bytes.Equal(restarted.embeddedRun.config, []byte(applied)) {
		t.Fatal("respawn lost the running core or loaded the draft")
	}
	if _, err := restarted.Stop(); err != nil {
		t.Fatal(err)
	}
	if err := os.Remove(restarted.paths.AppliedCoreConfigPath()); err != nil {
		t.Fatal(err)
	}
	last := reopen()
	if err := last.StartIfConfigured(true); err != nil || last.IsRunning() {
		t.Fatalf("explicit stop was undone by a daemon respawn: %v", err)
	}
	if err := last.PreserveSelectedCoreConfig(); err == nil {
		t.Fatal("manual stop allowed the missing snapshot to be replaced with an unapproved draft")
	}
}

func TestEmbeddedRecoveryWithoutSnapshotCannotApplyDraft(t *testing.T) {
	core := newEmbeddedServiceFixture(t, `{"route":{"final":"draft"}}`, embeddedCoreFixture{
		newInstance: func([]byte) (EmbeddedCoreInstance, error) {
			t.Fatal("attempted to construct a core from unconfirmed bytes")
			return nil, nil
		},
	})
	if err := core.writeCoreRecoveryIntent(recoverRunning); err != nil {
		t.Fatal(err)
	}
	if err := core.PreserveSelectedCoreConfig(); err == nil {
		t.Fatal("startup blessed the candidate as applied after losing the snapshot")
	}
	if err := core.StartIfConfigured(true); err == nil || !strings.Contains(err.Error(), "applied configuration snapshot") {
		t.Fatalf("missing applied snapshot did not fail closed: %v", err)
	}
	if status, _, _ := core.embeddedRuntimeStatus(); status != model.RuntimeError {
		t.Fatalf("recovery failure not visible: %s", status)
	}
	if _, err := core.Stop(); err != nil {
		t.Fatalf("manual stop could not cancel failed recovery: %v", err)
	}
	if err := core.StartIfConfigured(true); err != nil || core.IsRunning() {
		t.Fatalf("manual stop did not disarm recovery: %v", err)
	}
}

func TestEmbeddedRecoveryIgnoresPreviousSystemBoot(t *testing.T) {
	core := newEmbeddedServiceFixture(t, `{}`, embeddedCoreFixture{
		newInstance: func([]byte) (EmbeddedCoreInstance, error) {
			return embeddedInstanceFixture{}, nil
		},
	})
	if err := os.WriteFile(core.paths.CoreRecoveryIntentPath(), []byte("00000000-0000-0000-0000-000000000000 running\n"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := core.StartIfConfigured(false); err != nil || core.IsRunning() {
		t.Fatalf("previous boot's intent overrode disabled auto-start: %v", err)
	}
	if err := core.PreserveSelectedCoreConfig(); err == nil {
		t.Fatal("a new boot accepted an unapproved candidate in place of the missing snapshot")
	}
	if err := core.StartIfConfigured(true); err == nil || core.IsRunning() {
		t.Fatalf("cold boot used a candidate in place of the missing snapshot: %v", err)
	}
	// Explicit reload while stopped supplies the missing approved snapshot.
	if _, err := core.ReloadConfig(); err != nil {
		t.Fatal(err)
	}
	if err := core.StartIfConfigured(true); err != nil || !core.IsRunning() {
		t.Fatalf("cold boot did not use auto-start: %v", err)
	}
	if _, err := core.Shutdown(); err != nil {
		t.Fatal(err)
	}
	if intent, err := core.readCoreRecoveryIntent(); err != nil || intent != recoverRunning {
		t.Fatalf("daemon-only shutdown changed the core intent: %q, %v", intent, err)
	}
}

func TestEmbeddedUpdateMarkerCannotOverrideStartupPolicy(t *testing.T) {
	for _, coldBoot := range []bool{false, true} {
		name := "manual stop"
		if coldBoot {
			name = "cold boot with autostart disabled"
		}
		t.Run(name, func(t *testing.T) {
			core := newEmbeddedServiceFixture(t, `{}`, embeddedCoreFixture{
				newInstance: func([]byte) (EmbeddedCoreInstance, error) {
					t.Fatal("an older update marker overrode startup policy")
					return nil, nil
				},
			})
			if coldBoot {
				if err := os.WriteFile(core.paths.CoreRecoveryIntentPath(), []byte("00000000-0000-0000-0000-000000000000 running\n"), 0600); err != nil {
					t.Fatal(err)
				}
			} else if _, err := core.Stop(); err != nil {
				t.Fatal(err)
			}
			if err := os.WriteFile(core.paths.AppUpdateRestoreMarkerPath(), []byte("1\n"), 0600); err != nil {
				t.Fatal(err)
			}
			update := &AppUpdateService{paths: core.paths, core: core}
			update.DiscardLegacyCoreRestoreMarker()
			if err := core.StartIfConfigured(!coldBoot); err != nil || core.IsRunning() {
				t.Fatalf("startup changed the intended stopped state: %v", err)
			}
		})
	}
}
