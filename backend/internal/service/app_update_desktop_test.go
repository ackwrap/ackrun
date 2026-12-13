package service

import (
	"crypto/sha256"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"

	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/paths"
)

func TestDesktopUpdatePackageNames(t *testing.T) {
	const version = "1.2.3"
	for _, test := range []struct{ os, arch, format, want string }{
		{"windows", "amd64", "", "ackwrap_1.2.3_windows_amd64.exe"},
		{"linux", "amd64", "deb", "ackwrap_1.2.3_linux_amd64.deb"},
		{"linux", "amd64", "rpm", "ackwrap_1.2.3_linux_amd64.rpm"},
		{"darwin", "amd64", "", "ackwrap_1.2.3_macos_amd64.pkg"},
		{"darwin", "arm64", "", "ackwrap_1.2.3_macos_arm64.pkg"},
		{"linux", "amd64", "", ""},
		{"windows", "arm64", "", ""},
	} {
		if got := desktopPackageName(version, test.os, test.arch, test.format); got != test.want {
			t.Errorf("%s/%s/%s: got %q, want %q", test.os, test.arch, test.format, got, test.want)
		}
	}
}

func TestDesktopUpdateDoesNotTouchCoreBeforeChecksumVerification(t *testing.T) {
	payload := []byte("synthetic installer")
	host := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write(payload)
	}))
	t.Cleanup(host.Close)
	block := errors.New("fake core stops installer launch")
	for _, test := range []struct {
		name, digest string
		verify       bool
	}{
		{"wrong content", "sha256:" + strings.Repeat("a", 64), false},
		{"verified content", fmt.Sprintf("sha256:%x", sha256.Sum256(payload)), true},
	} {
		t.Run(test.name, func(t *testing.T) {
			dir := t.TempDir()
			protected := false
			svc := AppUpdateService{
				goos: "windows", paths: paths.ForDataDir(dir),
				lookPath: func(name string) (string, error) { return filepath.Join(dir, name), nil },
				core: &appUpdateCoreStub{protect: func() error {
					protected = true
					return block
				}},
			}
			attempts := []updateRequestAttempt{{url: host.URL, client: host.Client()}}
			asset := appReleaseAsset{
				Name: "ackwrap_1.2.3_windows_amd64.exe", Size: int64(len(payload)), Digest: test.digest,
			}
			err := svc.stageDesktopUpdate(attempts, asset)
			if err == nil || protected != test.verify || errors.Is(err, block) != test.verify {
				t.Fatalf("unexpected preparation or protection: protected=%t, error=%v", protected, err)
			}
			staged, err := filepath.Glob(filepath.Join(dir, "ackwrap-*"))
			if err != nil || len(staged) != 0 {
				t.Fatalf("failed preparation left staged files: %v", staged)
			}
		})
	}
}

func TestDesktopUpdateRequiresManagedServiceAndVerifiedOfficialAsset(t *testing.T) {
	const version = "1.2.3"
	name := desktopPackageName(version, "windows", "amd64", "")
	asset := appReleaseAsset{
		Name:        name,
		Size:        42,
		Digest:      "sha256:" + strings.Repeat("a", 64),
		DownloadURL: officialAppReleaseBase + "v" + version + "/" + name,
	}
	for _, test := range []struct {
		name    string
		managed bool
		change  func(*appReleaseAsset)
		want    bool
	}{
		{"official EXE", true, nil, true},
		{"standalone process", false, nil, false},
		{"wrong installer", true, func(asset *appReleaseAsset) { asset.Name += ".msi" }, false},
		{"missing checksum", true, func(asset *appReleaseAsset) { asset.Digest = "" }, false},
		{"external URL", true, func(asset *appReleaseAsset) { asset.DownloadURL = "https://example.test/" + name }, false},
	} {
		t.Run(test.name, func(t *testing.T) {
			pkg := asset
			if test.change != nil {
				test.change(&pkg)
			}
			svc := AppUpdateService{
				goos: "windows", goarch: "amd64", managedService: test.managed,
				lookPath: func(name string) (string, error) {
					return filepath.Join(t.TempDir(), name), nil
				},
			}
			status := &model.AppUpdateStatus{}
			svc.addDesktopPackage(status, &appRelease{Version: version, Assets: []appReleaseAsset{pkg}})
			if status.CanInstall != test.want {
				t.Fatalf("can install = %t: %s", status.CanInstall, status.Message)
			}
		})
	}
}

func TestMobileUpdateReportsGitHubReleasesGuidance(t *testing.T) {
	const want = "Automatic updates are unavailable on mobile; install the latest package from GitHub Releases"
	for _, goos := range []string{"android", "ios"} {
		svc := AppUpdateService{goos: goos, goarch: "arm64"}
		status := &model.AppUpdateStatus{}
		svc.addDesktopPackage(status, &appRelease{Version: "9.9.9"})
		if status.CanInstall || status.Message != want {
			t.Fatalf("%s: canInstall=%t message=%q, want %q", goos, status.CanInstall, status.Message, want)
		}
	}
}
