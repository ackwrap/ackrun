//go:build (linux && !android) || windows || (darwin && !ios)

package service

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"sync/atomic"
	"testing"

	"github.com/ackwrap/acktier/pkg/client"
	"github.com/ackwrap/acktier/pkg/trustednode"
	"github.com/ackwrap/acktier/pkg/types"

	"github.com/ackwrap/ackrun/internal/acktier"
	"github.com/ackwrap/ackrun/internal/paths"
)

func TestAckTierStartUsesPairedCenterWithoutSavedPreferences(t *testing.T) {
	var attempts atomic.Int32
	center := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodGet && r.URL.Path == "/api/v1/trusted-node/challenge" {
			attempts.Add(1)
		}
		w.WriteHeader(http.StatusServiceUnavailable)
	}))
	defer center.Close()

	p := &paths.Paths{DataDir: t.TempDir()}
	svc := NewSingboxService(p, nil, nil, nil)
	dir := p.AckTierTrustedNodeDir()
	if err := trustednode.Prepare(dir); err != nil {
		t.Fatal(err)
	}
	if err := trustednode.SaveConnection(dir, center.URL); err != nil {
		t.Fatal(err)
	}
	// A prepared signer and saved URL alone are not a completed pairing.
	prefs, err := svc.AckTierPreferences()
	if err != nil || prefs.ServerURL != "" {
		t.Fatalf("unpaired center became a startup default: %q, %v", prefs.ServerURL, err)
	}
	// Simulate the persisted publication marker of an existing installation.
	// The center will reject authorization, so no packet device is needed.
	if err := os.WriteFile(filepath.Join(dir, trustednode.PublicationFile), []byte(`{}`), 0o600); err != nil {
		t.Fatal(err)
	}

	prefs, err = svc.AckTierPreferences()
	if err != nil || prefs.ServerURL != center.URL {
		t.Fatalf("paired center was not exposed as the startup default: %q, %v", prefs.ServerURL, err)
	}
	status, err := svc.StartAckTier(t.Context(), acktier.Config{})
	if !errors.Is(err, errAckTierTrustedLocalJoin) || attempts.Load() != 1 || status.Status != "stopped" {
		t.Fatalf("expected local enrollment before starting data plane: status=%q attempts=%d err=%v", status.Status, attempts.Load(), err)
	}

	other := acktier.Config{ServerURL: "https://other.example.test"}
	enrollLocal, err := svc.prepareAckTierConfig(&other, prefs)
	if err != nil || enrollLocal || other.OwnerTrustFile != "" {
		t.Fatalf("another center inherited the paired signer: enroll=%t trust=%q err=%v", enrollLocal, other.OwnerTrustFile, err)
	}
}

func TestAckTierResetLocalEnrollmentClearsPairedCenter(t *testing.T) {
	p := &paths.Paths{DataDir: t.TempDir()}
	mesh := NewSingboxService(p, nil, nil, nil)
	listeners := client.TransportListeners{UDP: "127.0.0.1:12345", TCP: "127.0.0.1:12346"}
	if err := mesh.writeAckTierPreferences(acktier.Preferences{
		TLSCAFile: "/fixture/center.pem", AllowInsecureHTTP: true,
		TransportListeners: &listeners, RelayMode: types.RelayModeAuto,
	}); err != nil {
		t.Fatal(err)
	}
	dir := p.AckTierTrustedNodeDir()
	if err := trustednode.Prepare(dir); err != nil {
		t.Fatal(err)
	}
	const center = "https://former-center.example.invalid"
	if err := trustednode.SaveConnection(dir, center); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, trustednode.PublicationFile), []byte(`{}`), 0o600); err != nil {
		t.Fatal(err)
	}
	for _, path := range []string{p.AckTierStatePath(), p.AckTierOwnerTrustPath(), p.AckTierResumePath()} {
		if err := os.WriteFile(path, []byte(`{}`), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	ctx, cancel := context.WithCancel(t.Context())
	renewalCtx, stopRenewal := context.WithCancel(ctx)
	renewalDone := make(chan struct{})
	signer := &AckTierTrustedNodeService{
		dir: dir, mesh: mesh, ctx: ctx, cancel: cancel,
		stopRenewal: stopRenewal, renewalDone: renewalDone,
	}
	defer signer.Close()
	go func() {
		<-renewalCtx.Done()
		close(renewalDone)
	}()

	before, err := mesh.AckTierPreferences()
	if err != nil || before.ServerURL != center {
		t.Fatalf("expected signer fallback before reset, got %q: %v", before.ServerURL, err)
	}
	for range 2 {
		if err := signer.ResetLocalEnrollment(); err != nil {
			t.Fatal(err)
		}
	}
	status, err := signer.Status()
	if err != nil || status.Paired || status.CenterURL != "" || status.Policy != nil {
		t.Fatalf("former signer is still registered after reset: paired=%t err=%v", status.Paired, err)
	}
	if signer.renewalDone != nil || renewalCtx.Err() == nil {
		t.Fatal("old signer renewal was not stopped")
	}
	after, err := mesh.AckTierPreferences()
	if err != nil || after.ServerURL != "" || after.TLSCAFile != "" || after.AllowInsecureHTTP || after.OwnerTrustConfigured ||
		after.Listeners() != listeners || after.RelayMode != before.RelayMode {
		t.Fatalf("reset retained center settings or changed listeners: %+v, %v", after, err)
	}
	if _, err := mesh.StartAckTier(t.Context(), acktier.Config{}); !errors.Is(err, ErrInvalidAckTierConfig) {
		t.Fatalf("starting without a new center should fail validation: %v", err)
	}
	for _, path := range []string{dir, signer.detachedSignerDir(), p.AckTierStatePath(), p.AckTierOwnerTrustPath(), p.AckTierResumePath()} {
		if _, err := os.Stat(path); !errors.Is(err, os.ErrNotExist) {
			t.Fatalf("active state remains at %s: %v", filepath.Base(path), err)
		}
	}
}
