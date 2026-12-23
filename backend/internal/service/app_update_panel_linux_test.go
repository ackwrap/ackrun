//go:build linux && !android

package service

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

func TestLinuxUpdaterReopensManagedPanel(t *testing.T) {
	// Run the actual detached script against a synthetic process tree and an
	// older installer that only closes the old panel and starts the service.
	const mock = `
sleep() { :; }
id() { echo testuser; }
timeout() {
  [ ! -e lock ] || echo premature >> calls
  echo "$*" >> calls
}
install_fixture() {
  [ "${ACKWRAP_UPDATER_REOPENS_PANEL:-}" = 1 ] || return 2
  rm -f proc/123/exe proc/124/exe
  case "$1" in
    failure) return 3 ;;
    missing_bus) rm -f run/user/1000/bus ;;
    reopened) ln usr/lib/ackwrap/panel/ackwrap_desktop proc/123/exe ;;
  esac
}
`
	for _, mode := range []string{"success", "failure", "reopened", "missing_bus"} {
		t.Run(mode, func(t *testing.T) {
			dir := t.TempDir()
			write := func(name, content string) {
				t.Helper()
				path := filepath.Join(dir, name)
				if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
					t.Fatal(err)
				}
				if err := os.WriteFile(path, []byte(content), 0700); err != nil {
					t.Fatal(err)
				}
			}
			const panel = "usr/lib/ackwrap/panel/ackwrap_desktop"
			for _, name := range []string{panel, "run/user/1000/bus", "run/ackwrap-panel/1000.json", "run/ackwrap-panel/management.sock", "lock", "calls"} {
				write(name, "")
			}
			for _, pid := range []string{"123", "124"} {
				write("proc/"+pid+"/status", "Uid:\t1000\t1000\t1000\t1000\n")
				if err := os.Link(filepath.Join(dir, panel), filepath.Join(dir, "proc", pid, "exe")); err != nil {
					t.Fatal(err)
				}
			}
			script := strings.NewReplacer("/usr/", "./usr/", "/proc/", "./proc/", "/run/", "./run/", "-S ", "-f ").Replace(desktopUpdateScript)
			write("installer.sh", mock+script)
			cmd := exec.Command("/bin/sh", "installer.sh", "package", "log", "result", "lock", "install_fixture", mode)
			cmd.Dir = dir
			if output, err := cmd.CombinedOutput(); (err != nil) != (mode == "failure") {
				t.Fatalf("installer: %v %s", err, output)
			}
			log, err := os.ReadFile(filepath.Join(dir, "log"))
			if err != nil || strings.Contains(string(log), "Could not reopen") != (mode == "missing_bus") {
				t.Fatalf("unexpected relaunch diagnostics: %q, %v", log, err)
			}
			calls, err := os.ReadFile(filepath.Join(dir, "calls"))
			want := ""
			if mode == "success" {
				want = "10s systemd-run --user --machine=testuser@.host --quiet --collect -- ./" + panel + " --managed-service\n"
			}
			if err != nil || string(calls) != want {
				t.Fatalf("relaunch %q, want %q: %v", calls, want, err)
			}
		})
	}
}
