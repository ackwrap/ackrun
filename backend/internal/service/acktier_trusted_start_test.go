//go:build linux || windows || darwin

package service

import (
	"errors"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"sync/atomic"
	"testing"

	"github.com/ackwrap/acktier/pkg/trustednode"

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
