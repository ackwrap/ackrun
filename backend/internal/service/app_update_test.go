package service

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/ackwrap/ackrun/internal/buildinfo"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/paths"
)

func TestBuildAppUpdateRequestAttemptsRequiresConfiguredProxy(t *testing.T) {
	const releaseURL = "https://api.github.com/repos/ackwrap/ackrun/releases/latest"
	attempts, err := buildAppUpdateRequestAttempts(&model.UpdateSettingsResponse{Acceleration: "ghproxy"}, releaseURL)
	if err != nil {
		t.Fatal(err)
	}
	if len(attempts) == 0 || attempts[0].url != "https://gh-proxy.com/"+releaseURL {
		t.Fatalf("attempts = %+v", attempts)
	}
	for _, attempt := range attempts {
		if attempt.url == releaseURL {
			t.Fatal("configured update proxy must not fall back to a direct request")
		}
	}

	direct, err := buildAppUpdateRequestAttempts(&model.UpdateSettingsResponse{}, releaseURL)
	if err != nil {
		t.Fatal(err)
	}
	if len(direct) != 1 || direct[0].url != releaseURL {
		t.Fatalf("direct attempts = %+v", direct)
	}
}

func TestBuildUpdateRequestAttemptsSupportsGHFast(t *testing.T) {
	rawURL := "https://github.com/ackwrap/ackrun/releases/download/v1.2.3/ackwrap.ipk"
	attempts, err := buildUpdateRequestAttempts(&model.UpdateSettingsResponse{Acceleration: "ghfast"}, rawURL)
	if err != nil {
		t.Fatal(err)
	}
	if len(attempts) != 2 || attempts[0].name != "ghfast" || attempts[0].url != "https://ghfast.top/"+rawURL {
		t.Fatalf("ghfast attempts = %+v", attempts)
	}
}

func TestBuildAppUpdateDownloadAttemptsAllowsSlowOpenWrtDownloads(t *testing.T) {
	attempts, err := buildAppUpdateDownloadAttempts(&model.UpdateSettingsResponse{}, "https://github.com/ackwrap/ackrun/releases/download/v1.2.3/ackwrap.ipk")
	if err != nil {
		t.Fatal(err)
	}
	if len(attempts) != 1 || attempts[0].client.Timeout != appUpdateDownloadTimeout {
		t.Fatalf("download attempts = %+v", attempts)
	}
}

func TestFetchLatestAppRelease(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		if request.Header.Get("Accept") != "application/vnd.github+json" {
			t.Errorf("accept = %q", request.Header.Get("Accept"))
		}
		writer.Header().Set("Content-Type", "application/json")
		fmt.Fprint(writer, `{"tag_name":"v1.2.3","html_url":"https://example.com/release","published_at":"2026-07-21T00:00:00Z","assets":[{"name":"ackwrap_1.2.3-1_x86_64.ipk","digest":"sha256:abc","size":10,"browser_download_url":"https://example.com/file"}]}`)
	}))
	defer server.Close()

	release, err := fetchAppRelease(context.Background(), server.Client(), server.URL)
	if err != nil {
		t.Fatal(err)
	}
	if release.Version != "1.2.3" || release.PublishedAt == "" || len(release.Assets) != 1 ||
		release.Assets[0].Name != "ackwrap_1.2.3-1_x86_64.ipk" {
		t.Fatalf("release = %+v", release)
	}
}

func TestLinuxDesktopStatusWithoutAssetOrExternalCheck(t *testing.T) {
	svc := &AppUpdateService{goos: "linux", goarch: "amd64", managedService: true, paths: paths.ForDataDir(t.TempDir())}
	local := svc.InstallStatus()
	if local.PackageType != "desktop" || local.Platform != "linux" || local.Architecture != "amd64" {
		t.Fatalf("wrong local platform: %+v", local)
	}
	if s := svc.statusForRelease(&appRelease{Version: local.CurrentVersion}); s.PackageType != "desktop" || s.AssetName != "" {
		t.Fatalf("wrong platform without an update: %+v", s)
	}
}

func TestAppUpdateStatusUsesOpenWrtFilenameAndDigest(t *testing.T) {
	originalVersion := buildinfo.Version
	buildinfo.Version = "1.0.0"
	t.Cleanup(func() { buildinfo.Version = originalVersion })

	openWrtRelease := filepath.Join(t.TempDir(), "openwrt_release")
	if err := os.WriteFile(openWrtRelease, []byte("DISTRIB_ID='OpenWrt'\n"), 0600); err != nil {
		t.Fatal(err)
	}
	service := &AppUpdateService{
		goos:               "linux",
		goarch:             "amd64",
		openWrtReleasePath: openWrtRelease,
		lookPath: func(name string) (string, error) {
			return "/bin/" + name, nil
		},
	}
	for goarch, pkgarch := range map[string]string{"amd64": "x86_64", "arm64": "aarch64_generic"} {
		service.goarch = goarch
		name := "ackwrap_1.1.0-1_" + pkgarch + ".ipk"
		for _, test := range []struct {
			digest, message string
			canInstall      bool
		}{
			{strings.Repeat("x", 64), "valid SHA-256", false},
			{strings.Repeat("a", 64), "available for automatic installation", true},
		} {
			release := &appRelease{Version: "1.1.0", Assets: []appReleaseAsset{{
				Name: name, Digest: test.digest, Size: 10, DownloadURL: "https://example.com/fixture.ipk",
			}}}
			status := service.statusForRelease(release)
			if status.PackageType != "openwrt" || !status.UpdateAvailable || status.CanInstall != test.canInstall || status.AssetName != name || !strings.Contains(status.Message, test.message) {
				t.Fatalf("%s status = %+v", pkgarch, status)
			}
		}
	}
}

func TestAppUpdateRejectsReleaseMetadataRedirect(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/latest" {
			t.Error("release metadata redirected away from the official endpoint")
			return
		}
		http.Redirect(w, r, "/mirror", http.StatusFound)
	}))
	defer server.Close()
	svc := &AppUpdateService{releaseAPIURL: server.URL + "/latest"}
	if _, _, err := svc.check(context.Background()); err == nil || !strings.Contains(err.Error(), "302") {
		t.Fatalf("expected refused metadata redirect, got %v", err)
	}
}

func TestOpenWrtUpdateDownloadLogAndFailure(t *testing.T) {
	before := buildinfo.Version
	buildinfo.Version = "1.6.3"
	t.Cleanup(func() { buildinfo.Version = before })
	p := paths.ForDataDir(t.TempDir())
	db := openTestStore(t)
	if err := db.SetUpdateSettings(&model.UpdateSettings{}); err != nil {
		t.Fatal(err)
	}
	svc := NewAppUpdateService(db, p, nil, nil)
	svc.goos, svc.goarch = "linux", "amd64"
	svc.openWrtReleasePath = filepath.Join(p.DataDir, "openwrt_release")
	if err := os.WriteFile(svc.openWrtReleasePath, []byte("DISTRIB_ID='OpenWrt'\n"), 0600); err != nil {
		t.Fatal(err)
	}
	svc.lookPath = func(name string) (string, error) { return "/fixture/" + name, nil }
	svc.launchInstaller = func(string) error { t.Fatal("unexpected installer launch"); return nil }
	const name = "ackwrap_1.6.4-1_x86_64.ipk"
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/latest" {
			fmt.Fprintf(w, `{"tag_name":"v1.6.4","assets":[{"name":"%s","size":10,"digest":"sha256:%s","browser_download_url":"http://%s/package"}]}`, name, strings.Repeat("a", 64), r.Host)
			return
		}
		w.WriteHeader(http.StatusServiceUnavailable)
	}))
	defer server.Close()
	svc.releaseAPIURL = server.URL + "/latest"
	if _, err := svc.InstallVersion(context.Background(), "1.6.5"); !errors.Is(err, ErrAppUpdateVersionChanged) {
		t.Fatalf("unexpected error when release changed: %v", err)
	}
	if _, err := svc.Install(context.Background()); err == nil {
		t.Fatal("expected download failure")
	}
	status := svc.InstallStatus()
	if status.Updating || status.UpdateError == "" || !strings.Contains(status.InstallLog, "Preparing to install v1.6.4") || !strings.Contains(status.InstallLog, "Downloading "+name) {
		t.Fatalf("unexpected update status: %+v", status)
	}
}

func TestSlowMirrorLeavesTimeForVerifiedFallback(t *testing.T) {
	data := []byte("mock package")
	digest := sha256.Sum256(data)
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/slow" {
			<-r.Context().Done()
			return
		}
		w.Write(data)
	}))
	defer server.Close()
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	attempts := []updateRequestAttempt{
		{name: "slow", client: server.Client(), url: server.URL + "/slow"},
		{name: "fallback", client: server.Client(), url: server.URL + "/package"},
	}
	if err := downloadAppUpdateAsset(ctx, attempts, filepath.Join(t.TempDir(), "fixture"), appReleaseAsset{
		Size: int64(len(data)), Digest: hex.EncodeToString(digest[:]),
	}); err != nil {
		t.Fatal(err)
	}
}

func TestDownloadAppUpdateAssetVerifiesDigest(t *testing.T) {
	content := []byte("verified update package")
	digest := sha256.Sum256(content)
	server := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, _ *http.Request) {
		writer.Write(content)
	}))
	defer server.Close()
	destination := filepath.Join(t.TempDir(), "update.ipk")
	attempts := []updateRequestAttempt{{name: "test", url: server.URL, client: server.Client()}}
	asset := appReleaseAsset{Size: int64(len(content)), Digest: "sha256:" + hex.EncodeToString(digest[:])}
	if err := downloadAppUpdateAsset(context.Background(), attempts, destination, asset); err != nil {
		t.Fatal(err)
	}
	stored, err := os.ReadFile(destination)
	if err != nil {
		t.Fatal(err)
	}
	if string(stored) != string(content) {
		t.Fatalf("stored content = %q", stored)
	}
}

type appUpdateCoreStub struct {
	outbounds *updateOutbounds
	protect   func() error
}

func (core *appUpdateCoreStub) updateOutbounds() (*updateOutbounds, error) {
	return core.outbounds, nil
}

func (core *appUpdateCoreStub) withAppUpdateProtection(launch func() error) error {
	if core.protect != nil {
		if err := core.protect(); err != nil {
			return err
		}
	}
	return launch()
}

func TestAppUpdateProtectsNetworkBeforeDetachedInstaller(t *testing.T) {
	for _, fail := range []bool{false, true} {
		t.Run(fmt.Sprint(fail), func(t *testing.T) {
			var calls []string
			core := &SingboxService{
				embeddedRun: &embeddedRun{}, runningTUN: true,
				transitionGuard: transitionGuardStub{block: func() error {
					calls = append(calls, "protect")
					if fail {
						return errors.New("firewall unavailable")
					}
					return nil
				}},
			}
			svc := &AppUpdateService{core: core}
			err := svc.launchProtectedInstaller(func() error {
				if core.lifecycleMu.TryLock() {
					core.lifecycleMu.Unlock()
					t.Fatal("core can be replaced during installer handoff")
				}
				calls = append(calls, "launch")
				return nil
			})
			want := "protect,launch"
			if fail {
				want = "protect"
			}
			if (err != nil) != fail || strings.Join(calls, ",") != want {
				t.Fatalf("err=%v calls=%v", err, calls)
			}
		})
	}
}

func TestDiscardLegacyCoreRestoreMarker(t *testing.T) {
	dataDir := t.TempDir()
	p := &paths.Paths{DataDir: dataDir}
	if err := os.WriteFile(p.AppUpdateRestoreMarkerPath(), []byte("1\n"), 0600); err != nil {
		t.Fatal(err)
	}
	service := &AppUpdateService{paths: p}
	service.DiscardLegacyCoreRestoreMarker()
	if _, err := os.Stat(p.AppUpdateRestoreMarkerPath()); !os.IsNotExist(err) {
		t.Fatalf("restore marker still exists: %v", err)
	}
}

func TestAppUpdateLockBlocksConcurrentInstall(t *testing.T) {
	p := &paths.Paths{DataDir: t.TempDir()}
	first := &AppUpdateService{paths: p}
	second := &AppUpdateService{paths: p}
	if err := first.beginUpdate(); err != nil {
		t.Fatal(err)
	}
	if err := second.beginUpdate(); !errors.Is(err, ErrAppUpdateInProgress) {
		t.Fatalf("second beginUpdate error = %v", err)
	}
	os.Remove(p.AppUpdateLockPath())
}

func TestAppUpdateStatusReportsInstallerFailure(t *testing.T) {
	p := &paths.Paths{DataDir: t.TempDir()}
	if err := os.WriteFile(p.AppUpdateResultPath(), []byte("opkg install failed (exit 1)\n"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(p.AppUpdateLogPath(), []byte("[test] install failed\n"), 0600); err != nil {
		t.Fatal(err)
	}
	status := &model.AppUpdateStatus{CanInstall: true}
	service := &AppUpdateService{paths: p}
	service.applyInstallState(status)
	if status.UpdateError == "" || status.Message != "The previous update failed to install" || !strings.Contains(status.InstallLog, "install failed") {
		t.Fatalf("status = %+v", status)
	}
}

func TestAppUpdateInstallStatusUsesOnlyLocalState(t *testing.T) {
	originalVersion := buildinfo.Version
	buildinfo.Version = "v1.2.3"
	t.Cleanup(func() { buildinfo.Version = originalVersion })

	p := &paths.Paths{DataDir: t.TempDir()}
	if err := os.WriteFile(p.AppUpdateLockPath(), []byte("1\n"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(p.AppUpdateLogPath(), []byte("installing locally\n"), 0600); err != nil {
		t.Fatal(err)
	}
	status := (&AppUpdateService{paths: p}).InstallStatus()
	if status.CurrentVersion != "1.2.3" || !status.Updating || !strings.Contains(status.InstallLog, "installing locally") {
		t.Fatalf("install status = %+v", status)
	}
}

func TestEnsureNohupInstallsMissingDependency(t *testing.T) {
	p := &paths.Paths{DataDir: t.TempDir()}
	installed := false
	commands := make([]string, 0, 2)
	service := &AppUpdateService{
		paths: p,
		lookPath: func(name string) (string, error) {
			switch name {
			case "opkg":
				return "/bin/opkg", nil
			case "nohup":
				if installed {
					return "/usr/bin/nohup", nil
				}
			}
			return "", errors.New("not found")
		},
	}
	service.runCommand = func(_ context.Context, name string, args ...string) error {
		commands = append(commands, strings.Join(append([]string{name}, args...), " "))
		if len(args) == 2 && args[0] == "install" && args[1] == "coreutils-nohup" {
			installed = true
		}
		return nil
	}

	if err := service.ensureNohup(context.Background()); err != nil {
		t.Fatal(err)
	}
	want := []string{"/bin/opkg update", "/bin/opkg install coreutils-nohup"}
	if fmt.Sprint(commands) != fmt.Sprint(want) {
		t.Fatalf("commands = %v, want %v", commands, want)
	}
	logContent, err := os.ReadFile(p.AppUpdateLogPath())
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(logContent), "coreutils-nohup installed") {
		t.Fatalf("install log = %q", logContent)
	}
}

func TestEnsureNohupSkipsPackageManagerWhenAvailable(t *testing.T) {
	p := &paths.Paths{DataDir: t.TempDir()}
	service := &AppUpdateService{
		paths: p,
		lookPath: func(name string) (string, error) {
			if name == "nohup" {
				return "/usr/bin/nohup", nil
			}
			return "", errors.New("unexpected lookup")
		},
		runCommand: func(context.Context, string, ...string) error {
			t.Fatal("package manager must not run when nohup is available")
			return nil
		},
	}
	if err := service.ensureNohup(context.Background()); err != nil {
		t.Fatal(err)
	}
}

func TestEnsureNohupStopsWhenPackageIndexRefreshFails(t *testing.T) {
	p := &paths.Paths{DataDir: t.TempDir()}
	installCalled := false
	service := &AppUpdateService{
		paths: p,
		lookPath: func(name string) (string, error) {
			if name == "opkg" {
				return "/bin/opkg", nil
			}
			return "", errors.New("not found")
		},
		runCommand: func(_ context.Context, _ string, args ...string) error {
			if len(args) > 0 && args[0] == "install" {
				installCalled = true
			}
			return errors.New("refresh failed")
		},
	}
	err := service.ensureNohup(context.Background())
	if err == nil || !strings.Contains(err.Error(), "Could not refresh the OpenWrt package index") {
		t.Fatalf("ensureNohup error = %v", err)
	}
	if installCalled {
		t.Fatal("coreutils-nohup install must not run after opkg update fails")
	}
}

func TestReadInstallLogReturnsBoundedTail(t *testing.T) {
	p := &paths.Paths{DataDir: t.TempDir()}
	content := strings.Repeat("old\n", appUpdateLogMaxSize/4) + "latest entry\n"
	if err := os.WriteFile(p.AppUpdateLogPath(), []byte(content), 0600); err != nil {
		t.Fatal(err)
	}
	logContent := (&AppUpdateService{paths: p}).readInstallLog()
	if !strings.HasPrefix(logContent, "[Earlier logs truncated]\n") || !strings.Contains(logContent, "latest entry") {
		t.Fatalf("bounded install log = %q", logContent)
	}
}

func TestOpenWrtInstallerScriptRecordsLifecycleAndCleansLock(t *testing.T) {
	p := &paths.Paths{DataDir: t.TempDir()}
	service := &AppUpdateService{
		paths: p,
		lookPath: func(name string) (string, error) {
			if name == "opkg" {
				return "/bin/opkg", nil
			}
			return "", errors.New("not found")
		},
	}
	scriptPath, err := service.writeOpenWrtInstallerScript(filepath.Join(t.TempDir(), "update.ipk"), "1.6.6")
	if err != nil {
		t.Fatal(err)
	}
	defer os.Remove(scriptPath)
	content, err := os.ReadFile(scriptPath)
	if err != nil {
		t.Fatal(err)
	}
	script := string(content)
	for _, expected := range []string{
		p.AppUpdateLogPath(),
		p.AppUpdateResultPath(),
		p.AppUpdateLockPath(),
		"trap finish 0",
		"date '+%Y-%m-%dT%H:%M:%S%z'",
		"Running opkg install",
		`"$opkg" install "$package"`,
		`"$opkg" status ackwrap`,
		`expected='1.6.6-1'`,
		"Installation complete",
		`opkg_pid=""`,
		`opkg_pid=$!`,
		`kill "$opkg_pid"`,
		`touch "$lock"`,
		`wait "$opkg_pid"`,
		`opkg_status=$?`,
		`exit "$opkg_status"`,
		`rm -f "$package" "$lock" "$0"`,
	} {
		if !strings.Contains(script, expected) {
			t.Fatalf("installer script does not contain %q:\n%s", expected, script)
		}
	}
	if strings.Contains(script, `: > "$log"`) {
		t.Fatal("installer script must preserve preflight and download log entries")
	}
	if strings.Contains(script, "--force-reinstall") {
		t.Fatal("forced removal can race the previous daemon's firewall cleanup")
	}
}
