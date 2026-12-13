package service

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/paths"
	"github.com/ackwrap/ackrun/internal/store"
)

type noopNodeExposureRuntime struct{}

func (noopNodeExposureRuntime) Upsert(model.NodeExposureWithNode) error          { return nil }
func (noopNodeExposureRuntime) Delete(int64) error                               { return nil }
func (noopNodeExposureRuntime) Sync(context.Context, []model.NodeExposureWithNode) error { return nil }

func TestConcurrentLifecycleSettingsAndNodeExposureNoDeadlock(t *testing.T) {
	p := paths.ForDataDir(t.TempDir())
	if err := p.EnsureDirs(); err != nil {
		t.Fatal(err)
	}
	db, err := store.Open(p.DBPath)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()

	sub, err := db.CreateSubscription(&model.SubscriptionRequest{Name: "Manual", URL: "manual://local"})
	if err != nil {
		t.Fatal(err)
	}
	if err := db.UpsertSubscriptionNodes(sub.ID, []model.ParsedNode{{
		UID: "lock-test-node", Name: "LockTestNode", Type: "socks", Server: "198.51.100.20", ServerPort: 1080,
		RawJSON: `{"type":"socks","server":"198.51.100.20","server_port":1080}`,
	}}); err != nil {
		t.Fatal(err)
	}

	core := NewSingboxService(p, NewRealtimeService(), NewCoreLogService(), db)
	core.dnsmasq = nil
	core.deviceDNS = nil
	core.deviceProtection = nil
	core.localTrafficFirewall = nil
	var guardActive atomic.Int32
	core.transitionGuard = transitionGuardStub{
		block: func() error {
			guardActive.Add(1)
			return nil
		},
		unblock: func() error {
			guardActive.Add(1)
			return nil
		},
	}
	core.embeddedCore = embeddedCoreFixture{
		newInstance: func([]byte) (EmbeddedCoreInstance, error) {
			return embeddedInstanceFixture{}, nil
		},
	}

	gen := NewConfigGeneratorService(db, p, core)
	gen.checkCoreConfig = func(string) error { return nil }
	res, err := gen.Generate(&model.ConfigGenerateRequest{
		DefaultOutbound: "direct",
		InboundListen:   "127.0.0.1",
		InboundPort:     17890,
		TUNIPv4Address:  defaultTUNIPv4Address,
		TUNIPv6Address:  defaultTUNIPv6Address,
		LogLevel:        "info",
	})
	if err != nil || !res.Valid {
		t.Fatalf("initial generate: err=%v valid=%v", err, res)
	}
	if err := gen.Apply("config.json"); err != nil {
		t.Fatal(err)
	}

	exposures := NewNodeExposureService(db)
	exposures.SetRuntimeDependencies(noopNodeExposureRuntime{}, core)
	exposures.SetManagementListenAddr("127.0.0.1:18080")
	core.SetStartHooks(nil, exposures.SyncRuntime)

	settingsSvc := NewSettingsService(db)
	settingsSvc.SetModeDependencies(core, gen)

	const iterations = 25
	done := make(chan struct{})
	go func() {
		var wg sync.WaitGroup
		wg.Add(4)

		// Goroutine 1: Core Start / Reload / Restart / Stop + withAppUpdateProtection
		go func() {
			defer wg.Done()
			for i := 0; i < iterations; i++ {
				_, _ = core.Start()
				_, _ = core.ReloadConfig()
				_ = core.withAppUpdateProtection(func() error { return nil })
				_, _ = core.Restart()
				_, _ = core.Stop()
			}
		}()

		// Goroutine 2: NodeExposure Create / Update / Delete (lifecycleMu -> HoldConfigUpdate -> mu)
		go func() {
			defer wg.Done()
			for i := 0; i < iterations; i++ {
				port := 24000 + (i % 20)
				created, err := exposures.Create(model.NodeExposureRequest{
					Name:           fmt.Sprintf("exp-%d", i),
					SubscriptionID: sub.ID,
					NodeUID:        "lock-test-node",
					InboundType:    "socks",
					Listen:         "127.0.0.1",
					ListenPort:     port,
					Enabled:        true,
				})
				if err == nil && created != nil {
					_, _ = exposures.Update(created.ID, model.NodeExposureRequest{
						Name:           created.Name,
						SubscriptionID: sub.ID,
						NodeUID:        "lock-test-node",
						InboundType:    "http",
						Listen:         "127.0.0.1",
						ListenPort:     port,
						Enabled:        false,
					})
					_ = exposures.Delete(created.ID)
				}
			}
		}()

		// Goroutine 3: SettingsService mode & traffic bypass updates (networkLifecycleMu -> HoldConfigSnapshot)
		go func() {
			defer wg.Done()
			modes := []string{"direct", "rule"}
			for i := 0; i < iterations; i++ {
				_ = settingsSvc.SetProxyMode(modes[i%len(modes)])
				_ = settingsSvc.SetTrafficBypassSettings(&model.TrafficBypassSettings{
					Rules: []model.TrafficBypassRule{
						{Type: "ip_cidr", Value: "10.0.0.0/8"},
					},
				})
			}
		}()

		// Goroutine 4: ConfigGenerator ReconcileCurrent & ScheduledRestart
		go func() {
			defer wg.Done()
			for i := 0; i < iterations; i++ {
				_, _ = gen.ReconcileCurrent()
				_, _ = gen.ReconcileCurrentForScheduledRestart(gen.CoreRestartGeneration())
			}
		}()

		wg.Wait()
		close(done)
	}()

	select {
	case <-done:
	case <-time.After(15 * time.Second):
		t.Fatal("deadlock detected across core lifecycle, settings, config generator, and node exposure")
	}

	_, _ = core.Shutdown()
	_ = os.Remove(filepath.Join(p.DataDir, "unused"))
}
