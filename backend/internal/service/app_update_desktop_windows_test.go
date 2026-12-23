package service

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/ackwrap/ackrun/internal/paths"
)

func TestWindowsInstallerLifecycle(t *testing.T) {
	for _, exit := range []string{"0", "10", "invalid"} {
		t.Run(exit, func(t *testing.T) {
			dir := t.TempDir()
			p := paths.ForDataDir(dir)
			svc := AppUpdateService{paths: p, goos: "windows"}
			if err := svc.beginUpdate(); err != nil {
				t.Fatal(err)
			}
			script := filepath.Join(dir, "test installer.ps1")
			pkg := filepath.Join(dir, "fake update.exe")
			if err := os.WriteFile(pkg, []byte("fixture"), 0600); err != nil {
				t.Fatal(err)
			}
			// Neither the installer nor SCM can run. Exercise the real detached launcher,
			// polling, failure record and finalizer using a fake process and local files.
			mock := `function Start-Sleep {}
function Start-Service { throw 'unexpected service call' }
function Start-Process {
    $p = [PSCustomObject]@{ExitCode = ` + exit + `; Ticks = 0}
    $p | Add-Member -MemberType ScriptMethod -Name WaitForExit -Value { param($ms) $this.Ticks++; return $this.Ticks -gt 9 }
    return $p
}
`
			body := strings.Replace(desktopUpdateScript, "$exitCode = 1", mock+"$exitCode = 1", 1)
			body = strings.ReplaceAll(body, "Start-Service -Name Ackwrap -ErrorAction SilentlyContinue", "$null = 1")
			if exit == "invalid" {
				body = "param( invalid script !!!"
			}
			if err := os.WriteFile(script, []byte(body), 0600); err != nil {
				t.Fatal(err)
			}
			path, err := exec.LookPath("powershell.exe")
			if err != nil {
				t.Fatal(err)
			}
			cmd := desktopUpdateProcess(path, []string{script, pkg, p.AppUpdateLogPath(), p.AppUpdateResultPath(), p.AppUpdateLockPath(), pkg})
			if err := svc.startDesktopInstaller(cmd, script, pkg); err != nil {
				t.Fatal(err)
			}
			deadline := time.Now().Add(15 * time.Second)
			for svc.installInProgress() && time.Now().Before(deadline) {
				time.Sleep(25 * time.Millisecond)
			}
			status := svc.InstallStatus()
			if status.Updating || (status.UpdateError != "") != (exit != "0") {
				t.Fatalf("exit %s: %+v", exit, status)
			}
			for _, file := range []string{script, pkg} {
				if _, err := os.Stat(file); !os.IsNotExist(err) {
					t.Fatalf("staging not cleaned: %v", err)
				}
			}
			if exit != "invalid" && !strings.Contains(status.InstallLog, "System installer is still running") {
				t.Fatal(status.InstallLog)
			}
		})
	}
}
