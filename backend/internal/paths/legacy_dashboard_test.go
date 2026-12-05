package paths

import (
	"os"
	"path/filepath"
	"testing"
)

func TestCleanLegacyDashboardFiles(t *testing.T) {
	p := ForDataDir(t.TempDir())
	remove := []string{
		"dash/metacubexd",
		"dash/zashboard.old",
		"dash/.yacd-tmp-123",
		"downloads/dashboard-456.zip",
	}
	keep := []string{
		"dash/yacd/index.html",
		"dash/custom/.ackwrap-dashboard.json",
		"dash/.yacd-tmp-local/index.html",
		"downloads/dashboard-custom.zip",
		"downloads/dashboard-789.zip/nested",
		"downloads/other.zip",
	}
	files := append([]string{
		"dash/metacubexd/.ackwrap-dashboard.json",
		"dash/metacubexd/assets/panel.js",
		"dash/zashboard.old/.ackwrap-dashboard.json",
		"dash/.yacd-tmp-123/index.html",
		"downloads/dashboard-456.zip",
	}, keep...)
	for _, name := range files {
		path := filepath.Join(p.DataDir, name)
		if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte("fixture"), 0600); err != nil {
			t.Fatal(err)
		}
	}

	count, err := p.CleanLegacyDashboardFiles()
	if err != nil || count != len(remove) {
		t.Fatalf("cleanup removed %d entries, want %d: %v", count, len(remove), err)
	}
	for _, name := range remove {
		if _, err := os.Lstat(filepath.Join(p.DataDir, name)); !os.IsNotExist(err) {
			t.Errorf("removed file %s is still present: %v", name, err)
		}
	}
	for _, name := range keep {
		if _, err := os.Stat(filepath.Join(p.DataDir, name)); err != nil {
			t.Errorf("preserved file %s is missing: %v", name, err)
		}
	}
	if count, err := p.CleanLegacyDashboardFiles(); err != nil || count != 0 {
		t.Fatalf("repeated cleanup = %d, %v", count, err)
	}
}

func TestCleanLegacyDashboardFilesSkipsSymlinkedDirectories(t *testing.T) {
	p := ForDataDir(t.TempDir())
	target := t.TempDir()
	archive := filepath.Join(target, "dashboard-123.zip")
	if err := os.WriteFile(archive, []byte("preserve"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(target, p.DownloadsDir); err != nil {
		t.Skipf("directory symlink unavailable: %v", err)
	}
	if count, err := p.CleanLegacyDashboardFiles(); err != nil || count != 0 {
		t.Fatalf("cleanup of linked directory = %d, %v", count, err)
	}
	if _, err := os.Stat(archive); err != nil {
		t.Fatal(err)
	}
}
