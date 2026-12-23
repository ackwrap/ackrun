//go:build linux && !android

package service

import (
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"golang.org/x/sys/unix"

	"github.com/ackwrap/ackrun/internal/paths"
)

func TestOpenWrtInstallerChecksInstalledPackage(t *testing.T) {
	for _, scenario := range []string{"upgrade", "unchanged", "unconfigured", "aborted"} {
		t.Run(scenario, func(t *testing.T) {
			root := t.TempDir()
			opkg := filepath.Join(root, "opkg")
			packagePath := filepath.Join(root, "fixture package.ipk")
			svc := &AppUpdateService{paths: &paths.Paths{DataDir: root}, lookPath: func(string) (string, error) { return opkg, nil }}
			const fake = `#!/bin/sh
case "$1" in
  install)
    [ "$#" = 2 ] && [ "$2" = "$FIXTURE" ] || exit 41
    [ "$SCENARIO" != aborted ] || exit 42
    ;;
  status)
    [ "$2" = ackwrap ] || exit 43
    version=1.6.6-1
    state=installed
    [ "$SCENARIO" != unchanged ] || version=1.6.5-1
    [ "$SCENARIO" != unconfigured ] || state=unpacked
    printf 'Package: ackwrap\nVersion: %s\nStatus: install user %s\n' "$version" "$state"
    ;;
  *) exit 44 ;;
esac
`
			for path, data := range map[string]string{
				opkg: fake, packagePath: "fixture", svc.paths.AppUpdateLockPath(): "locked",
				filepath.Join(root, "sleep"): "#!/bin/sh\n/bin/sleep 0.01\n",
			} {
				if err := os.WriteFile(path, []byte(data), 0700); err != nil {
					t.Fatal(err)
				}
			}
			script, err := svc.writeOpenWrtInstallerScript(packagePath, "1.6.6")
			if err != nil {
				t.Fatal(err)
			}
			defer os.Remove(script)
			cmd := exec.CommandContext(t.Context(), "/bin/sh", script)
			cmd.Env = []string{"PATH=" + root + ":/usr/bin:/bin", "FIXTURE=" + packagePath, "SCENARIO=" + scenario}
			err = cmd.Run()
			success := scenario == "upgrade"
			_, resultErr := os.Stat(svc.paths.AppUpdateResultPath())
			if (err == nil) != success || os.IsNotExist(resultErr) != success {
				t.Fatalf("installer result: %v, result marker: %v", err, resultErr)
			}
			if _, err := os.Stat(svc.paths.AppUpdateLockPath()); !os.IsNotExist(err) {
				t.Fatalf("update lock left behind: %v", err)
			}
		})
	}
}

func TestOpenWrtUpdateTUNWaitScope(t *testing.T) {
	p := paths.ForDataDir(t.TempDir())
	core := &SingboxService{paths: p, dnsmasqSupported: func() bool { return true }}
	// lo is always present. A zero budget distinguishes an occupied device
	// from an interface that does not exist, without changing host networking.
	if err := core.waitForTUNRelease("lo", 0); err == nil {
		t.Fatal("accepted a device still held after the deadline")
	}
	if core.IsRunning() || core.stopping {
		t.Fatal("a handoff timeout retained ownership of an unstarted core")
	}
	state := activeTUNState{Enabled: true, InterfaceName: "lo"}
	if err := core.waitForUpdateTUN(state); err != nil {
		t.Fatal("normal startup waited for an update", err)
	}
	if err := os.WriteFile(p.AppUpdateLockPath(), []byte("1\n"), 0600); err != nil {
		t.Fatal(err)
	}
	old := time.Now().Add(-time.Hour)
	if err := os.Chtimes(p.AppUpdateLockPath(), old, old); err != nil {
		t.Fatal(err)
	}
	if err := core.waitForUpdateTUN(state); err != nil {
		t.Fatal("stale lock blocked startup", err)
	}
	now := time.Now()
	if err := os.Chtimes(p.AppUpdateLockPath(), now, now); err != nil {
		t.Fatal(err)
	}
	core.BeginShutdown()
	if err := core.waitForUpdateTUN(state); err == nil {
		t.Fatal("shutdown did not cancel the update handoff")
	}
	if err := os.Remove(p.AppUpdateLockPath()); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(p.AppUpdateLogPath(), []byte("Installation complete\n"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := core.waitForUpdateTUN(state); err == nil {
		t.Fatal("missed the gap between lock removal and installer exit")
	}
	if err := os.Chtimes(p.AppUpdateLogPath(), old, old); err != nil {
		t.Fatal(err)
	}
	if err := core.waitForUpdateTUN(state); err != nil {
		t.Fatal("old log blocked ordinary startup", err)
	}
	if err := core.writeCoreRecoveryIntent(recoverRunning); err != nil {
		t.Fatal(err)
	}
	core.dnsmasqSupported = func() bool { return false }
	if err := core.waitForUpdateTUN(state); err != nil {
		t.Fatal("desktop update used the OpenWrt handoff", err)
	}
}

// Model the old daemon's non-CLOEXEC TUN and an installer that outlives it.
// Only the child inside a fresh network namespace may create interfaces.
func TestOpenWrtInstallerTUNHandoff(t *testing.T) {
	const parentNS = "ACKWRAP_UPDATE_TEST_PARENT_NETNS"
	ns, err := os.Readlink("/proc/self/ns/net")
	if err != nil {
		t.Fatal(err)
	}
	if parent := os.Getenv(parentNS); parent == "" {
		if _, err := os.Stat("/dev/net/tun"); err != nil {
			t.Skip("requires /dev/net/tun")
		}
		if err := exec.Command("unshare", "-Urn", "true").Run(); err != nil {
			t.Skip("requires unprivileged network namespaces")
		}
		binary, err := os.Executable()
		if err != nil {
			t.Fatal(err)
		}
		cmd := exec.CommandContext(t.Context(), "unshare", "-Urn", binary, "-test.run=^TestOpenWrtInstallerTUNHandoff$", "-test.v")
		cmd.Env = append(os.Environ(), parentNS+"="+ns)
		output, err := cmd.CombinedOutput()
		if err != nil {
			t.Fatalf("isolated handoff: %v\n%s", err, output)
		}
		t.Log(string(output))
		return
	} else if ns == parent {
		t.Fatal("refusing to use the parent network namespace")
	}

	const config = `{"log":{"disabled":true},"inbounds":[{"type":"tun","tag":"tun-in","interface_name":"tun0","address":["192.0.2.129/30"],"stack":"system","auto_route":false,"dns_mode":"disabled"}]}`
	for _, mode := range []string{"legacy", "legacy-unlocked", "shutdown", "protected"} {
		t.Run(mode, func(t *testing.T) {
			next := newEmbeddedServiceFixture(t, config, NewEmbeddedCore())
			next.dnsmasqSupported = func() bool { return true }
			if err := next.PreserveSelectedCoreConfig(); err != nil {
				t.Fatal(err)
			}
			if err := next.writeCoreRecoveryIntent(recoverRunning); err != nil {
				t.Fatal(err)
			}
			fd, err := unix.Open("/dev/net/tun", unix.O_RDWR, 0)
			if err != nil {
				t.Fatal(err)
			}
			device := os.NewFile(uintptr(fd), "tun")
			defer device.Close()
			req, err := unix.NewIfreq("tun0")
			if err != nil {
				t.Fatal(err)
			}
			req.SetUint16(unix.IFF_TUN | unix.IFF_NO_PI | unix.IFF_TUN_EXCL)
			if err := unix.IoctlIfreq(fd, unix.TUNSETIFF, req); err != nil {
				t.Fatal(err)
			}
			old := &SingboxService{embeddedRun: &embeddedRun{tun: true}}
			update := &AppUpdateService{paths: next.paths, core: old}
			if err := update.beginUpdate(); err != nil {
				t.Fatal(err)
			}
			installer := exec.CommandContext(t.Context(), "/bin/sh", "-c", "read -r done")
			input, err := installer.StdinPipe()
			if err != nil {
				t.Fatal(err)
			}
			defer input.Close()
			if mode != "protected" {
				err = installer.Start()
			} else {
				err = update.launchProtectedInstaller(installer.Start)
			}
			if err != nil {
				t.Fatal(err)
			}
			t.Cleanup(func() { _ = installer.Wait() })
			if _, err := net.InterfaceByName("tun0"); err != nil {
				t.Fatal("installer launch dropped the live core's TUN")
			}
			if err := device.Close(); err != nil {
				t.Fatal(err)
			}
			_, err = net.InterfaceByName("tun0")
			if mode != "protected" {
				if err != nil {
					t.Fatal("legacy installer did not inherit the device")
				}
				if mode == "legacy-unlocked" {
					if err := os.Remove(next.paths.AppUpdateLockPath()); err != nil {
						t.Fatal(err)
					}
				}
				if mode == "shutdown" {
					// Keep the installer alive until the canceled startup returns.
					start := time.Now()
					timer := time.AfterFunc(150*time.Millisecond, next.BeginShutdown)
					defer timer.Stop()
					err := next.StartIfConfigured(false)
					if err == nil || !strings.Contains(err.Error(), "closing") || next.IsRunning() || time.Since(start) > 2*time.Second {
						t.Fatalf("shutdown did not interrupt handoff promptly: %v", err)
					}
					return
				}
				timer := time.AfterFunc(200*time.Millisecond, func() { _ = input.Close() })
				defer timer.Stop()
			} else if err == nil {
				t.Fatal("installer kept the TUN after the old daemon closed it")
			}
			if err := next.StartIfConfigured(false); err != nil {
				t.Fatalf("replacement core could not acquire tun0 on its first start: %v", err)
			}
			if !next.IsRunning() {
				t.Fatal("automatic recovery skipped the running core")
			}
			// Don't run host DNS cache commands when closing the test instance.
			if err := next.embeddedRun.close(); err != nil {
				t.Fatal(err)
			}
		})
	}
}
