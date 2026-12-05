package service

import (
	"archive/tar"
	"bytes"
	"compress/gzip"
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"sync/atomic"
	"testing"

	"github.com/ackwrap/ackrun/internal/buildinfo"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/paths"
	"github.com/ackwrap/ackrun/internal/store"
)

func TestInstallVerifiesEmbeddedIPKBeforeTouchingNetwork(t *testing.T) {
	originalVersion := buildinfo.Version
	buildinfo.Version = "0.0.0-stage7.process-rules"
	t.Cleanup(func() { buildinfo.Version = originalVersion })

	for _, test := range []struct {
		name, label, marker, goarch, assetArch, packageArch string
		accepted                                            bool
	}{
		{"legacy amd64", "", "", "amd64", "x86_64", "x86_64", false},
		{"legacy arm64", "", "", "arm64", "aarch64_generic", "aarch64_generic", false},
		{"mislabeled legacy", embeddedUpdateProfile, "", "amd64", "x86_64", "x86_64", false},
		{"unknown profile", "", "ackwrap-embedded-v2", "arm64", "aarch64_generic", "aarch64_generic", false},
		{"wrong arch", "", embeddedUpdateProfile, "amd64", "x86_64", "aarch64_generic", false},
		{"embedded amd64", "", embeddedUpdateProfile, "amd64", "x86_64", "x86_64", true},
		{"embedded arm64", "", embeddedUpdateProfile, "arm64", "aarch64_generic", "aarch64_generic", true},
		{"previous release with label", embeddedUpdateProfile, embeddedUpdateProfile, "amd64", "x86_64", "x86_64", true},
	} {
		t.Run(test.name, func(t *testing.T) {
			const version = "1.5.1"
			control := fmt.Sprintf("Package: ackwrap\nVersion: %s-1\nArchitecture: %s\n", version, test.packageArch)
			if test.marker != "" {
				control += "X-Ackwrap-Runtime: " + test.marker + "\n"
			}
			type entry struct {
				name string
				data []byte
			}
			gzipTar := func(entries ...entry) []byte {
				t.Helper()
				var buffer bytes.Buffer
				gz := gzip.NewWriter(&buffer)
				tw := tar.NewWriter(gz)
				for _, item := range entries {
					if err := tw.WriteHeader(&tar.Header{Name: item.name, Size: int64(len(item.data)), Mode: 0644}); err != nil {
						t.Fatal(err)
					}
					if _, err := tw.Write(item.data); err != nil {
						t.Fatal(err)
					}
				}
				if err := errors.Join(tw.Close(), gz.Close()); err != nil {
					t.Fatal(err)
				}
				return buffer.Bytes()
			}
			payload := gzipTar(
				entry{"debian-binary", []byte("2.0\n")},
				entry{"control.tar.gz", gzipTar(entry{"control", []byte(control)})},
				entry{"data.tar.gz", gzipTar()},
			)
			digest := fmt.Sprintf("sha256:%x", sha256.Sum256(payload))
			var downloaded atomic.Int32
			server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				if r.URL.Path == "/asset.ipk" {
					downloaded.Add(1)
					_, _ = w.Write(payload)
					return
				}
				_ = json.NewEncoder(w).Encode(map[string]any{
					"tag_name": "v" + version,
					"assets": []map[string]any{{
						"name":                 "ackwrap_" + version + "-1_" + test.assetArch + ".ipk",
						"label":                test.label,
						"digest":               digest,
						"size":                 len(payload),
						"browser_download_url": "http://" + r.Host + "/asset.ipk",
					}},
				})
			}))
			t.Cleanup(server.Close)
			dir := t.TempDir()
			t.Setenv("TMPDIR", dir)
			t.Setenv("TMP", dir)
			t.Setenv("TEMP", dir)
			p := &paths.Paths{DataDir: dir}
			db, err := store.Open(filepath.Join(dir, "test.db"))
			if err != nil {
				t.Fatal(err)
			}
			defer db.Close()
			if err := db.SetUpdateSettings(&model.UpdateSettings{}); err != nil {
				t.Fatal(err)
			}
			marker := filepath.Join(dir, "openwrt_release")
			if err := os.WriteFile(marker, []byte("fixture"), 0600); err != nil {
				t.Fatal(err)
			}
			protected, launched := false, false
			nohupInstalled := false
			core := &appUpdateCoreStub{protect: func() error { protected = true; return nil }}
			svc := NewAppUpdateService(db, p, core, nil)
			svc.goos, svc.goarch, svc.releaseAPIURL, svc.openWrtReleasePath = "linux", test.goarch, server.URL, marker
			svc.lookPath = func(name string) (string, error) {
				if name == "nohup" && !nohupInstalled {
					return "", os.ErrNotExist
				}
				return "/synthetic/" + name, nil
			}
			svc.runCommand = func(_ context.Context, _ string, args ...string) error {
				nohupInstalled = args[0] == "install"
				return nil
			}
			svc.launchInstaller = func(string) error {
				launched = true
				return nil
			}
			result, err := svc.Install(t.Context())
			if test.accepted {
				if err != nil || result == nil || !result.Success {
					t.Fatalf("marked IPK rejected: %v", err)
				}
			} else if !errors.Is(err, ErrAppUpdateUnsupported) {
				t.Fatalf("unsafe update did not return unsupported: %v", err)
			}
			if downloaded.Load() != 1 || launched != test.accepted || protected != test.accepted || nohupInstalled != test.accepted {
				t.Fatalf("unexpected side effects: downloads=%d dependency=%t protection=%t installer=%t", downloaded.Load(), nohupInstalled, protected, launched)
			}
		})
	}
}
