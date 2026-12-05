package service

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"

	"github.com/sagernet/sing-box/option"

	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/paths"
	"github.com/ackwrap/ackrun/internal/store"
)

func TestDesktopTUNRestoresPreviouslyGeneratedSnapshots(t *testing.T) {
	for _, platform := range []string{"windows", "darwin"} {
		t.Run(platform, func(t *testing.T) {
			inbound := &option.TunInboundOptions{
				InterfaceName: "tun0", Stack: "system", AutoRoute: true, StrictRoute: true,
				ExcludeInterface: []string{"easytier-tun"},
			}
			if err := configureDesktopTUNOptions(platform, []option.Inbound{{Tag: "tun-in", Options: inbound}}); err != nil {
				t.Fatal(err)
			}
			if len(inbound.ExcludeInterface) != 0 {
				t.Fatal("ignored Linux interface exclusion survived loading the old desktop snapshot")
			}
			if platform == "darwin" && (inbound.InterfaceName != "" || inbound.StrictRoute) {
				t.Fatalf("legacy macOS configuration still uses Windows/Linux defaults: %+v", inbound)
			}
			if platform == "windows" && (inbound.InterfaceName != "tun0" || !inbound.StrictRoute) {
				t.Fatalf("legacy Windows configuration lost WFP strict routing: %+v", inbound)
			}
		})
	}
}

func TestDesktopTUNRejectsUnsupportedSystemRules(t *testing.T) {
	for _, test := range []struct {
		platform string
		options  option.TunInboundOptions
		field    string
	}{
		{"windows", option.TunInboundOptions{AutoRedirect: true}, "auto_redirect"},
		{"windows", option.TunInboundOptions{ExcludeInterface: []string{"eth0"}}, "Linux"},
		{"darwin", option.TunInboundOptions{StrictRoute: true}, "strict_route"},
		{"darwin", option.TunInboundOptions{InterfaceName: "utun01"}, "interface_name"},
	} {
		t.Run(test.platform+":"+test.field, func(t *testing.T) {
			err := configureDesktopTUNOptions(test.platform, []option.Inbound{{Tag: "custom", Options: &test.options}})
			if err == nil || !strings.Contains(err.Error(), test.field) {
				t.Fatalf("TUN preflight error = %v, want %s", err, test.field)
			}
		})
	}
}

type embeddedCoreFixture struct {
	newInstance func([]byte) (EmbeddedCoreInstance, error)
	tunStartErr error
}

func (embeddedCoreFixture) Version() string { return "1.14.4" }

func (f embeddedCoreFixture) CheckTUNStartPermissions() error { return f.tunStartErr }

func (f embeddedCoreFixture) New(_ context.Context, data []byte, _ func(string, string)) (EmbeddedCoreInstance, error) {
	return f.newInstance(data)
}

type embeddedInstanceFixture struct {
	startErr error
	closeErr error
}

func (f embeddedInstanceFixture) Start() error { return f.startErr }
func (f embeddedInstanceFixture) Close() error { return f.closeErr }

func newEmbeddedServiceFixture(t *testing.T, config string, core EmbeddedCore) *SingboxService {
	t.Helper()
	dir := t.TempDir()
	p := &paths.Paths{DataDir: dir, ConfigDir: dir, ConfigPath: filepath.Join(dir, "config.json")}
	if err := os.WriteFile(p.ConfigPath, []byte(config), 0600); err != nil {
		t.Fatal(err)
	}
	svc := &SingboxService{
		paths: p, realtime: NewRealtimeService(), coreLogs: NewCoreLogService(),
		embeddedCore: core,
	}
	t.Cleanup(func() {
		if svc.embeddedRun != nil {
			svc.embeddedRun.releaseLease()
		}
	})
	return svc
}

const embeddedTUNFixtureConfig = `{"inbounds":[{"type":"tun","address":["172.19.0.1/30"],"auto_route":false}]}`

func TestEmbeddedTUNPermissionFailureAllowsMixed(t *testing.T) {
	for mode, config := range map[string]string{
		"tun":       embeddedTUNFixtureConfig,
		"tun_mixed": `{"inbounds":[{"type":"tun","address":["172.19.0.1/30"]},{"type":"mixed","listen":"127.0.0.1","listen_port":17890}]}`,
	} {
		t.Run(mode, func(t *testing.T) {
			denied := errors.New("synthetic TUN permission failure")
			core := newEmbeddedServiceFixture(t, config, embeddedCoreFixture{
				tunStartErr: denied,
				newInstance: func([]byte) (EmbeddedCoreInstance, error) {
					return embeddedInstanceFixture{}, nil
				},
			})
			db, err := store.Open(filepath.Join(t.TempDir(), "ackwrap.db"))
			if err != nil {
				t.Fatal(err)
			}
			defer db.Close()
			settings := NewSettingsService(db)
			settings.SetModeDependencies(core, nil)
			if err := db.SetInboundMode(mode); err != nil {
				t.Fatal(err)
			}

			if err := core.StartIfConfigured(true); !errors.Is(err, denied) {
				t.Fatalf("auto-start error = %v, want permission failure", err)
			}
			if _, err := core.Start(); !errors.Is(err, denied) {
				t.Fatalf("manual start error = %v, want permission failure", err)
			}
			status, _, _ := core.embeddedRuntimeStatus()
			if status != model.RuntimeError || core.IsRunning() {
				t.Fatalf("core status = %s, retained instance = %t", status, core.IsRunning())
			}
			for _, path := range []string{core.paths.NetworkLifecycleLockPath(), core.paths.EmbeddedCoreLockPath()} {
				if _, err := os.Stat(path); !os.IsNotExist(err) {
					t.Fatalf("startup reached network or core ownership: %v", err)
				}
			}
			if err := settings.SetInboundMode("mixed"); err != nil {
				t.Fatalf("switch to Mixed after rejected TUN start: %v", err)
			}
			if got := settings.GetInboundMode(); got != "mixed" {
				t.Fatalf("saved mode = %q, want mixed", got)
			}
		})
	}
}

func TestEmbeddedReloadKeepsMixedWhenTUNPermissionDenied(t *testing.T) {
	denied := errors.New("synthetic TUN permission failure")
	core := newEmbeddedServiceFixture(t,
		`{"inbounds":[{"type":"mixed","listen":"127.0.0.1","listen_port":17890}]}`,
		embeddedCoreFixture{
			tunStartErr: denied,
			newInstance: func([]byte) (EmbeddedCoreInstance, error) {
				return embeddedInstanceFixture{}, nil
			},
		})
	if _, err := core.Start(); err != nil {
		t.Fatal(err)
	}
	running := core.embeddedRun
	if err := os.WriteFile(core.paths.ConfigPath, []byte(embeddedTUNFixtureConfig), 0600); err != nil {
		t.Fatal(err)
	}
	if _, err := core.ReloadConfig(); !errors.Is(err, denied) {
		t.Fatalf("reload error = %v, want permission failure", err)
	}
	if status, _, _ := core.embeddedRuntimeStatus(); status != model.RuntimeRunning || core.embeddedRun != running {
		t.Fatalf("rejected reload disrupted the running Mixed core: %s", status)
	}
	if _, err := core.Stop(); err != nil {
		t.Fatal(err)
	}
	if _, err := core.ReloadConfig(); err != nil {
		t.Fatalf("saving the stopped core's TUN configuration required elevation: %v", err)
	}
	if _, err := core.Restart(); !errors.Is(err, denied) {
		t.Fatalf("restart error = %v, want permission failure", err)
	}
}

func TestEmbeddedTUNStartupFailureRetainsOwnership(t *testing.T) {
	core := embeddedCoreFixture{newInstance: func([]byte) (EmbeddedCoreInstance, error) {
		return embeddedInstanceFixture{startErr: errors.New("synthetic TUN start failure")}, nil
	}}
	svc := newEmbeddedServiceFixture(t, embeddedTUNFixtureConfig, core)
	if _, err := svc.Start(); err == nil || !strings.Contains(err.Error(), "Could not verify that embedded TUN was cleaned up") {
		t.Fatalf("unexpected TUN start error: %v", err)
	}
	assertEmbeddedOwnershipRetained(t, svc)
}

func TestEmbeddedCloseFailureRetainsOwnership(t *testing.T) {
	config := `{"inbounds":[{"type":"mixed","listen":"127.0.0.1","listen_port":17890}]}`
	calls := 0
	core := embeddedCoreFixture{newInstance: func([]byte) (EmbeddedCoreInstance, error) {
		calls++
		if calls == 1 { // preflight only constructs and closes
			return embeddedInstanceFixture{}, nil
		}
		return embeddedInstanceFixture{closeErr: errors.New("synthetic close failure")}, nil
	}}
	svc := newEmbeddedServiceFixture(t, config, core)
	if _, err := svc.Start(); err != nil {
		t.Fatal(err)
	}
	if _, err := svc.Stop(); err == nil || !strings.Contains(err.Error(), "synthetic close failure") {
		t.Fatalf("close error was lost: %v", err)
	}
	assertEmbeddedOwnershipRetained(t, svc)
	if calls != 2 {
		t.Fatalf("another instance was constructed after a failed close: %d", calls)
	}
}

func assertEmbeddedOwnershipRetained(t *testing.T, svc *SingboxService) {
	t.Helper()
	if status, _, _ := svc.embeddedRuntimeStatus(); status != model.RuntimeError {
		t.Fatalf("status after failure = %s", status)
	}
	if !svc.canFeedWatchdog(time.Now().Add(time.Hour)) {
		t.Fatal("a returned error was mistaken for a hung lifecycle call")
	}
	if _, err := svc.Stop(); err == nil || !svc.IsRunning() {
		t.Fatal("a second Close falsely proved the instance stopped")
	}
	if _, err := svc.Start(); err == nil {
		t.Fatal("started while a failed TUN instance still owns resources")
	}
	if runtime.GOOS == "linux" || runtime.GOOS == "windows" || runtime.GOOS == "darwin" {
		if _, err := RepairNetwork(svc.paths, true); !errors.Is(err, ErrNetworkRepairCoreRunning) {
			t.Fatalf("network repair ignored the ownership lock: %v", err)
		}
	}
}

func TestEmbeddedWatchdogStopsFeedingForStuckCall(t *testing.T) {
	core := &SingboxService{}
	finish := core.trackEmbeddedCall(embeddedCloseTimeout)
	if !core.canFeedWatchdog(time.Now()) {
		t.Fatal("ordinary in-progress close stopped the heartbeat")
	}
	late := time.Now().Add(time.Minute)
	if core.canFeedWatchdog(late) {
		t.Fatal("a stuck close kept the process heartbeat alive")
	}
	finish()
	if !core.canFeedWatchdog(late) {
		t.Fatal("the heartbeat did not recover after lifecycle progress")
	}
}

func TestEmbeddedReloadUsesPreflightSnapshot(t *testing.T) {
	config := func(port string) string {
		return `{"inbounds":[{"type":"mixed","listen":"127.0.0.1","listen_port":` + port + `}]}`
	}
	core := embeddedCoreFixture{newInstance: func(data []byte) (EmbeddedCoreInstance, error) {
		if mixedInboundPort(data) == 0 {
			return nil, errors.New("missing mixed port")
		}
		return embeddedInstanceFixture{}, nil
	}}
	svc := newEmbeddedServiceFixture(t, config("17890"), core)
	write := func(data string) {
		t.Helper()
		if err := os.WriteFile(svc.paths.ConfigPath, []byte(data), 0600); err != nil {
			t.Fatal(err)
		}
	}
	if _, err := svc.Start(); err != nil {
		t.Fatal(err)
	}
	write(config("17891"))
	svc.SetBeforeStopHook(func() { write(config("17892")) })
	if _, err := svc.ReloadConfig(); err != nil {
		t.Fatal(err)
	}
	if status, _, port := svc.embeddedRuntimeStatus(); status != model.RuntimeRunning || port != 17891 {
		t.Fatalf("restart used bytes other than the preflight snapshot: %s port=%d", status, port)
	}
	if data, err := os.ReadFile(svc.paths.ConfigPath); err != nil || string(data) != config("17892") {
		t.Fatal("restart overwrote another edit to the active file")
	}
	svc.SetBeforeStopHook(nil)
	if _, err := svc.Shutdown(); err != nil {
		t.Fatal(err)
	}
}

func TestStoppedReloadRequiresEmbeddedOwnership(t *testing.T) {
	if runtime.GOOS != "linux" && runtime.GOOS != "windows" && runtime.GOOS != "darwin" {
		t.Skip("platform has no interprocess core lease")
	}
	svc := newEmbeddedServiceFixture(t, `{}`, embeddedCoreFixture{
		newInstance: func([]byte) (EmbeddedCoreInstance, error) {
			t.Fatal("read candidate while another daemon owned the core lease")
			return nil, nil
		},
	})
	release, err := tryLockEmbeddedCore(svc.paths.EmbeddedCoreLockPath())
	if err != nil {
		t.Fatal(err)
	}
	defer release()
	if _, err := svc.ReloadConfig(); !errors.Is(err, ErrNetworkRepairCoreRunning) {
		t.Fatalf("stopped reload ignored the core lease: %v", err)
	}
}
