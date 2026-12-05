package service

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"testing"

	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/paths"
)

type transitionGuardStub struct {
	block   func() error
	unblock func() error
}

func (g transitionGuardStub) Enable([]string, []string, ...string) error { return g.block() }
func (g transitionGuardStub) Disable() error                             { return g.unblock() }

func TestProtectTransitionIncludesPreviousTUNMode(t *testing.T) {
	for _, oldTUN := range []bool{false, true} {
		t.Run(map[bool]string{false: "mixed", true: "tun-to-mixed"}[oldTUN], func(t *testing.T) {
			root := t.TempDir()
			p := &paths.Paths{DataDir: root, ConfigPath: filepath.Join(root, "config.json")}
			if err := os.WriteFile(p.ConfigPath, []byte(`{"inbounds":[{"type":"mixed"}]}`), 0600); err != nil {
				t.Fatal(err)
			}
			blocked := false
			svc := &SingboxService{paths: p, runningTUN: oldTUN, transitionGuard: transitionGuardStub{block: func() error { blocked = true; return nil }}}
			if err := svc.protectCoreTransition(activeTUNState{}); err != nil {
				t.Fatal(err)
			}
			if blocked != oldTUN {
				t.Fatalf("blocked=%t oldTUN=%t", blocked, oldTUN)
			}
		})
	}
}

func TestUnsupportedTransitionProtectionDoesNotBlockCompatibility(t *testing.T) {
	for _, required := range []bool{false, true} {
		t.Run(fmt.Sprint(required), func(t *testing.T) {
			db, g, _ := devicePolicyFixture(t)
			settings, err := db.GetGeneralSettings()
			if err != nil {
				t.Fatal(err)
			}
			settings.DeviceProtectionEnabled = required
			if err := db.SetGeneralSettings(settings); err != nil {
				t.Fatal(err)
			}
			svc := &SingboxService{paths: g.paths, store: db, runningTUN: true, transitionGuard: transitionGuardStub{block: func() error { return fmt.Errorf("%w: custom offload backend", errTransitionProtectionUnsupported) }}}
			if err := svc.protectCoreTransition(activeTUNState{}); (err != nil) != required {
				t.Fatalf("required=%t error=%v", required, err)
			}
		})
	}
}

func TestEmbeddedTransitionGuardReleaseRequiresReadyCore(t *testing.T) {
	for _, scenario := range []string{"ready", "exited", "stopping", "release-failure"} {
		t.Run(scenario, func(t *testing.T) {
			calls := 0
			svc := &SingboxService{realtime: NewRealtimeService(), embeddedRun: &embeddedRun{},
				embeddedCore: NewEmbeddedCore(), transitionGuard: transitionGuardStub{
					unblock: func() error {
						calls++
						if scenario == "release-failure" {
							return errors.New("delete failed")
						}
						return nil
					},
				}}
			if scenario == "exited" {
				svc.embeddedRun = nil
			}
			svc.stopping = scenario == "stopping"
			_, err := svc.markStarted(&model.ActionResponse{Success: true})
			want := 0
			if scenario == "ready" || scenario == "release-failure" {
				want = 1
			}
			if calls != want || (err != nil) != (scenario == "exited" || scenario == "stopping" || scenario == "release-failure") {
				t.Fatalf("calls=%d error=%v", calls, err)
			}
		})
	}
}
