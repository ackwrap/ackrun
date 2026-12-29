package service

import (
	"context"
	"errors"
	"net"
	"runtime"
	"testing"
	"time"

	"github.com/ackwrap/ackrun/internal/model"
	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/protocol/tun"
)

type releasedTUNFixture struct {
	embeddedInstanceFixture
	released *bool
}

func (f releasedTUNFixture) startupTUNReleased() bool { return *f.released }

func TestTUNStartupRetry(t *testing.T) {
	oldFlush := flushSystemDNS
	flushSystemDNS = func() error { return nil }
	t.Cleanup(func() { flushSystemDNS = oldFlush })
	for _, what := range []string{"start", "restart", "reload", "late"} {
		t.Run(what, func(t *testing.T) {
			released := what != "late"
			fail := true
			core := embeddedCoreFixture{newInstance: func([]byte) (EmbeddedCoreInstance, error) {
				if !fail {
					return embeddedInstanceFixture{}, nil
				}
				return releasedTUNFixture{embeddedInstanceFixture{startErr: errors.New("test start failed")}, &released}, nil
			}}
			svc := newEmbeddedServiceFixture(t, embeddedTUNFixtureConfig, core)
			if _, err := svc.Start(); err == nil {
				t.Fatal("first start must fail")
			}
			fail = false
			if !released {
				if _, err := svc.Start(); err == nil || !svc.IsRunning() {
					t.Fatal("released before the interface disappeared")
				}
				released = true
			}
			if what != "late" {
				if _, err := svc.ScheduledRestart(); err == nil {
					t.Fatal("scheduled restart must not start a stopped core")
				}
			}
			if what == "reload" {
				if _, err := svc.ReloadConfig(); err != nil {
					t.Fatal(err)
				}
			}
			var err error
			if what == "restart" {
				_, err = svc.Restart()
			} else {
				_, err = svc.Start()
			}
			if err != nil {
				t.Fatal(err)
			}
			if status, _, _ := svc.embeddedRuntimeStatus(); status != model.RuntimeRunning {
				t.Fatal(status)
			}
			if _, err := svc.Stop(); err != nil {
				t.Fatal(err)
			}
			if _, err := svc.Restart(); !errors.Is(err, ErrCoreNotReady) {
				t.Fatalf("restart after stop: %v", err)
			}
		})
	}
}

func TestTUNStartupEvidence(t *testing.T) {
	scope := adapter.NewScope(context.Background(), nil)
	in := &observedTUN{Inbound: new(tun.Inbound), owner: scope, openAttempted: true, name: "fixture"}
	defer scope.Close()
	all := []adapter.Inbound{in}
	list := func() ([]net.Interface, error) { return nil, nil }
	if tunInboundsReleased(all, list) {
		t.Fatal("cleanup not confirmed")
	}
	in.closed = true
	if !tunInboundsReleased(all, list) {
		t.Fatal("cleaned up and absent")
	}
	if tunInboundsReleased(all, func() ([]net.Interface, error) { return []net.Interface{{Name: "FIXTURE"}}, nil }) {
		t.Fatal("still exists")
	}
	if tunInboundsReleased(all, func() ([]net.Interface, error) { return nil, errors.New("no inventory") }) {
		t.Fatal("unknown")
	}
	if tunInboundsReleased([]adapter.Inbound{in, new(tun.Inbound)}, list) {
		t.Fatal("unobserved adapter")
	}
}

// Use the actual registry and the initialization stage only. Opening the
// adapter (StartStateStart) is deliberately outside this fixture.
func TestDesktopTUNStartupScope(t *testing.T) {
	if runtime.GOOS != "windows" && (runtime.GOOS != "linux" || platformSupportsDNSMasqTakeover()) {
		t.Skip("desktop TUN inbound registration")
	}
	for _, fail := range []bool{false, true} {
		instance, err := NewEmbeddedCore().New(t.Context(), []byte(embeddedTUNFixtureConfig), nil)
		if err != nil {
			t.Fatal(err)
		}
		core := instance.(*embeddedLibraryInstance)
		in, ok := core.Inbound().Inbounds()[0].(*observedTUN)
		if !ok {
			t.Fatal("real TUN inbound was not registered with a cleanup observer")
		}
		parent := adapter.NewScope(t.Context(), core.LogFactory().Logger())
		if err := in.Start(adapter.StartStateInitialize, parent); err != nil {
			t.Fatal(err)
		}
		if in.openAttempted || core.startupTUNReleased() {
			t.Fatal("reported release before cleanup")
		}
		if fail {
			in.owner.Add(func() error { return errors.New("fixture close failed") })
		}
		if err := parent.Close(); (err != nil) != fail {
			t.Fatal(err)
		}
		if err := core.Close(); err != nil {
			t.Fatal(err)
		}
		if core.startupTUNReleased() == fail {
			t.Fatal("lost first cleanup result")
		}
	}
}

func TestDesktopRouteWait(t *testing.T) {
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	if !errors.Is(waitForDesktopRoute(ctx, func() bool { return false }, time.Minute), context.Canceled) {
		t.Fatal("wait did not cancel")
	}
	if err := waitForDesktopRoute(t.Context(), func() bool { return false }, time.Millisecond); err != nil {
		t.Fatal(err)
	}
	calls := 0
	if err := waitForDesktopRoute(t.Context(), func() bool { calls++; return calls == 2 }, time.Second); err != nil || calls != 2 {
		t.Fatal(err, calls)
	}
}
