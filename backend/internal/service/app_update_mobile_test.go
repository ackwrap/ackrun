package service

import (
	"context"
	"crypto/sha256"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/paths"
)

type stubMobileUpdater struct {
	installed string
	calls     int
	err       error
	onInstall func()
}

func (u *stubMobileUpdater) InstallMobilePackage(path string) error {
	u.calls++
	u.installed = path
	if u.onInstall != nil {
		u.onInstall()
	}
	return u.err
}

func runAndroidUpdate(t *testing.T, svc *AppUpdateService, attempts []updateRequestAttempt, asset appReleaseAsset, version string) {
	t.Helper()
	if err := svc.startAndroidUpdate(attempts, asset, version); err != nil {
		t.Fatal(err)
	}
	svc.mu.Lock()
	done := svc.mobileDone
	svc.mu.Unlock()
	if done != nil {
		select {
		case <-done:
		case <-time.After(5 * time.Second):
			t.Fatal("Android update did not finish")
		}
	}
}

func TestAndroidUpdateShutdown(t *testing.T) {
	payload := []byte("PK\x03\x04synthetic")
	asset := appReleaseAsset{Name: "test.apk", Size: int64(len(payload)), Digest: fmt.Sprintf("sha256:%x", sha256.Sum256(payload))}
	for _, phase := range []string{"download", "installer"} {
		t.Run(phase, func(t *testing.T) {
			started := make(chan struct{})
			release := make(chan struct{})
			server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				if phase == "download" {
					close(started)
					select {
					case <-r.Context().Done():
					case <-release:
					}
					return
				}
				_, _ = w.Write(payload)
			}))
			defer server.Close()
			unblock := sync.OnceFunc(func() { close(release) })
			defer unblock()
			updater := &stubMobileUpdater{onInstall: func() {
				if phase == "installer" {
					close(started)
					<-release
				}
			}}
			svc := &AppUpdateService{goos: "android", paths: paths.ForDataDir(t.TempDir()), mobileUpdater: updater}
			if err := svc.beginUpdate(); err != nil {
				t.Fatal(err)
			}
			attempts := []updateRequestAttempt{{name: "fixture", url: server.URL, client: server.Client()}}
			if err := svc.startAndroidUpdate(attempts, asset, "1.6.0"); err != nil {
				t.Fatal(err)
			}
			select {
			case <-started:
			case <-time.After(5 * time.Second):
				t.Fatal("worker did not reach expected phase")
			}
			stopped := make(chan struct{})
			go func() { svc.StopMobileUpdates(); close(stopped) }()
			if phase == "installer" {
				select {
				case <-stopped:
					t.Fatal("shutdown returned during native callback")
				case <-time.After(50 * time.Millisecond):
				}
				unblock()
			}
			select {
			case <-stopped:
			case <-time.After(5 * time.Second):
				t.Fatal("shutdown did not drain worker")
			}
			if svc.installInProgress() || (phase == "download" && updater.calls != 0) {
				t.Fatalf("lock retained or unexpected callback: calls=%d", updater.calls)
			}
			if err := svc.startAndroidUpdate(attempts, asset, "1.6.0"); !errors.Is(err, context.Canceled) {
				t.Fatalf("new update after shutdown: %v", err)
			}
		})
	}
}

func TestAndroidUpdatePackageCandidatesAndMatching(t *testing.T) {
	const version = "1.6.0"
	digest := "sha256:" + strings.Repeat("b", 64)

	cases := []struct {
		name      string
		goos      string
		goarch    string
		assets    []appReleaseAsset
		wantAsset string
		wantCan   bool
	}{
		{
			name:   "flutter arm64 matches beta APK",
			goos:   "android",
			goarch: "arm64",
			assets: []appReleaseAsset{{
				Name:        "ackwrap_1.6.0_android_flutter_arm64-v8a_beta.apk",
				Size:        1024,
				Digest:      digest,
				DownloadURL: officialAppReleaseBase + "v1.6.0/ackwrap_1.6.0_android_flutter_arm64-v8a_beta.apk",
			}},
			wantAsset: "ackwrap_1.6.0_android_flutter_arm64-v8a_beta.apk",
			wantCan:   true,
		},
		{
			name:   "flutter amd64 prefers stable APK over beta",
			goos:   "android",
			goarch: "amd64",
			assets: []appReleaseAsset{
				{
					Name:        "ackwrap_1.6.0_android_flutter_x86_64_beta.apk",
					Size:        1024,
					Digest:      digest,
					DownloadURL: officialAppReleaseBase + "v1.6.0/ackwrap_1.6.0_android_flutter_x86_64_beta.apk",
				},
				{
					Name:        "ackwrap_1.6.0_android_flutter_x86_64.apk",
					Size:        2048,
					Digest:      digest,
					DownloadURL: officialAppReleaseBase + "v1.6.0/ackwrap_1.6.0_android_flutter_x86_64.apk",
				},
			},
			wantAsset: "ackwrap_1.6.0_android_flutter_x86_64.apk",
			wantCan:   true,
		},
		{
			name:   "ignores packages for the retired Android app",
			goos:   "android",
			goarch: "arm64",
			assets: []appReleaseAsset{{
				Name:        "ackwrap_1.6.0_android_webview_arm64-v8a.apk",
				Size:        1024,
				Digest:      digest,
				DownloadURL: officialAppReleaseBase + "v1.6.0/ackwrap_1.6.0_android_webview_arm64-v8a.apk",
			}},
			wantAsset: "ackwrap_1.6.0_android_flutter_arm64-v8a.apk",
		},
		{
			name:   "rejects untrusted download URL",
			goos:   "android",
			goarch: "arm64",
			assets: []appReleaseAsset{{
				Name:        "ackwrap_1.6.0_android_flutter_arm64-v8a_beta.apk",
				Size:        1024,
				Digest:      digest,
				DownloadURL: "https://evil.example/ackwrap_1.6.0_android_flutter_arm64-v8a_beta.apk",
			}},
			wantAsset: "ackwrap_1.6.0_android_flutter_arm64-v8a_beta.apk",
			wantCan:   false,
		},
		{
			name:    "unsupported 32-bit arm arch",
			goos:    "android",
			goarch:  "arm",
			assets:  nil,
			wantCan: false,
		},
		{
			name:    "iOS remains manual update even if updater stubbed",
			goos:    "ios",
			goarch:  "arm64",
			assets:  nil,
			wantCan: false,
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			svc := AppUpdateService{
				goos:          tc.goos,
				goarch:        tc.goarch,
				mobileUpdater: &stubMobileUpdater{},
			}
			status := &model.AppUpdateStatus{}
			svc.addDesktopPackage(status, &appRelease{Version: version, Assets: tc.assets})
			if status.CanInstall != tc.wantCan {
				t.Fatalf("CanInstall = %t, want %t (message=%q)", status.CanInstall, tc.wantCan, status.Message)
			}
			if tc.wantAsset != "" && status.AssetName != tc.wantAsset {
				t.Fatalf("AssetName = %q, want %q", status.AssetName, tc.wantAsset)
			}
		})
	}
}

func TestAndroidUpdateStagesVerifiedAPKReusesCacheAndReleasesLock(t *testing.T) {
	apkPayload := append([]byte{'P', 'K', 0x03, 0x04}, []byte("synthetic-signed-android-apk-body")...)
	apkDigest := fmt.Sprintf("sha256:%x", sha256.Sum256(apkPayload))

	var downloads atomic.Int32
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		downloads.Add(1)
		_, _ = w.Write(apkPayload)
	}))
	t.Cleanup(server.Close)

	t.Run("rejects checksum mismatch before launching installer", func(t *testing.T) {
		dir := t.TempDir()
		updater := &stubMobileUpdater{}
		svc := AppUpdateService{
			goos:          "android",
			goarch:        "amd64",
			paths:         paths.ForDataDir(dir),
			mobileUpdater: updater,
		}
		if err := svc.beginUpdate(); err != nil {
			t.Fatalf("beginUpdate: %v", err)
		}
		runAndroidUpdate(t, &svc,
			[]updateRequestAttempt{{name: "test", url: server.URL, client: server.Client()}},
			appReleaseAsset{
				Name:   "ackwrap_1.6.0_android_flutter_x86_64_beta.apk",
				Size:   int64(len(apkPayload)),
				Digest: "sha256:" + strings.Repeat("0", 64),
			},
			"1.6.0",
		)
		if updater.calls != 0 {
			t.Fatalf("installer called on invalid checksum: %d", updater.calls)
		}
		installStatus := svc.InstallStatus()
		if installStatus.Updating {
			t.Fatalf("update lock was not released after failure")
		}
		if !strings.Contains(installStatus.UpdateError, "SHA-256") {
			t.Fatalf("expected SHA-256 failure, got %q", installStatus.UpdateError)
		}
	})

	t.Run("stages verified APK, prunes stale files, reuses cache, and releases lock", func(t *testing.T) {
		downloads.Store(0)
		dir := t.TempDir()
		updatesDir := filepath.Join(dir, "updates")
		if err := os.MkdirAll(updatesDir, 0700); err != nil {
			t.Fatalf("mkdir updates: %v", err)
		}
		stalePath := filepath.Join(updatesDir, "ackwrap_1.5.0_android_flutter_x86_64_beta.apk")
		if err := os.WriteFile(stalePath, []byte("old"), 0600); err != nil {
			t.Fatalf("write stale apk: %v", err)
		}

		updater := &stubMobileUpdater{}
		svc := AppUpdateService{
			goos:          "android",
			goarch:        "amd64",
			paths:         paths.ForDataDir(dir),
			mobileUpdater: updater,
		}
		asset := appReleaseAsset{
			Name:   "ackwrap_1.6.0_android_flutter_x86_64_beta.apk",
			Size:   int64(len(apkPayload)),
			Digest: apkDigest,
		}
		attempts := []updateRequestAttempt{{name: "test", url: server.URL, client: server.Client()}}

		if err := svc.beginUpdate(); err != nil {
			t.Fatalf("beginUpdate: %v", err)
		}
		updater.err = errors.New("installer unavailable")
		runAndroidUpdate(t, &svc, attempts, asset, "1.6.0")
		failed := svc.InstallStatus()
		if failed.Updating || !strings.Contains(failed.UpdateError, "installer unavailable") ||
			strings.Contains(failed.InstallLog, "Android system installer opened") {
			t.Fatalf("incorrect installer failure status: %+v", failed)
		}
		updater.err = nil
		if err := svc.beginUpdate(); err != nil {
			t.Fatal(err)
		}
		runAndroidUpdate(t, &svc, attempts, asset, "1.6.0")

		wantPath := filepath.Join(updatesDir, asset.Name)
		if updater.calls != 2 || updater.installed != wantPath {
			t.Fatalf("unexpected installer call: calls=%d path=%q want=%q", updater.calls, updater.installed, wantPath)
		}
		if _, err := os.Stat(stalePath); !os.IsNotExist(err) {
			t.Fatalf("stale APK was not pruned: err=%v", err)
		}
		installStatus := svc.InstallStatus()
		if installStatus.Updating || installStatus.UpdateError != "" {
			t.Fatalf("unexpected install status: updating=%t error=%q", installStatus.Updating, installStatus.UpdateError)
		}
		if !strings.Contains(installStatus.InstallLog, "Android system installer opened") {
			t.Fatalf("missing installer milestone in log: %q", installStatus.InstallLog)
		}
		if got := downloads.Load(); got != 1 {
			t.Fatalf("downloads = %d, want 1", got)
		}

		// Re-running for the same verified asset reuses the staged APK without re-downloading.
		if err := svc.beginUpdate(); err != nil {
			t.Fatalf("second beginUpdate: %v", err)
		}
		runAndroidUpdate(t, &svc, attempts, asset, "1.6.0")
		if updater.calls != 3 {
			t.Fatalf("second installer call count = %d, want 2", updater.calls)
		}
		if got := downloads.Load(); got != 1 {
			t.Fatalf("expected cached APK reuse without second download, got downloads=%d", got)
		}
	})
}
