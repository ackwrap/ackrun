package main

import (
	"os"
	"path/filepath"
	"testing"
)

func TestUpgradeWindowsServicePath(t *testing.T) {
	root := "C:\\Program Files\\Ackwrap"
	if !installedWindowsService(root, "\"C:\\Program Files\\Ackwrap\\ackwrap.exe\" --system-service") {
		t.Fatal("rejected the installed service")
	}
	for _, cmd := range []string{
		"C:\\preview\\ackwrap.exe --system-service",
		"\"C:\\Program Files\\Ackwrap\\ackwrap.exe\" --other",
		"\"C:\\Program Files\\Ackwrap\\ackwrap.exe\" --system-service extra",
	} {
		if installedWindowsService(root, cmd) {
			t.Errorf("unexpected match for %q", cmd)
		}
	}
}

func TestUpgradePanelCleanup(t *testing.T) {
	root := t.TempDir()
	write := func(name string) {
		t.Helper()
		if err := os.MkdirAll(filepath.Dir(name), 0755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(name, []byte("fixture"), 0600); err != nil {
			t.Fatal(err)
		}
	}
	present := func(name string) {
		t.Helper()
		if _, err := os.Stat(name); err != nil {
			t.Fatal(err)
		}
	}
	version := "1.6.3-ai.preview.1223.2"
	bundle := func(name string) string {
		dir := filepath.Join(root, "Panel", name)
		for _, f := range []string{panelExecutable, "flutter_windows.dll", "data/app.so", "data/icudtl.dat", "data/flutter_assets/test"} {
			write(filepath.Join(dir, f))
		}
		return dir
	}
	write(filepath.Join(root, "ackwrap.exe"))
	conn := filepath.Join(root, "PanelConnections", "test.json")
	write(conn)
	old := bundle("1.6.3-ai.preview.1223.1")
	repair := bundle(version + "-previous")
	unmanaged := bundle("Debug")
	partial := filepath.Join(root, "Panel", "1.0.0", panelExecutable)
	write(partial)
	other := filepath.Join(bundle("1.6.0"), "notes.txt")
	write(other)
	plugin := filepath.Join(root, "Panel", "1.6.0", "private.dll")
	write(plugin)
	for _, v := range []string{version, "dev", "../Panel"} {
		if err := cleanupPreviousPanels(root, v); err == nil {
			t.Fatalf("expected refusal for uninstalled or invalid version %q", v)
		}
		present(filepath.Join(old, panelExecutable))
	}
	current := bundle(version)
	for i := 0; i < 2; i++ {
		if err := cleanupPreviousPanels(root, version); err != nil {
			t.Fatal(err)
		}
		for _, name := range []string{old, repair} {
			if _, err := os.Stat(name); !os.IsNotExist(err) {
				t.Fatalf("old bundle still present: %s (%v)", name, err)
			}
		}
		for _, name := range []string{conn, partial, other, plugin, filepath.Join(current, panelExecutable), filepath.Join(unmanaged, panelExecutable)} {
			present(name)
		}
	}
}

func TestUpgradeRejectsRedirectedPanel(t *testing.T) {
	root := t.TempDir()
	if err := os.WriteFile(filepath.Join(root, "ackwrap.exe"), nil, 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(t.TempDir(), filepath.Join(root, "Panel")); err != nil {
		t.Skipf("directory symlinks unavailable: %v", err)
	}
	if err := checkUpgradePaths(root, "1.0.0"); err == nil {
		t.Fatal("accepted a link to a different panel root")
	}
}
