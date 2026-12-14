package mobilehost

import (
	"encoding/json"
	"errors"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/paths"
	"github.com/ackwrap/ackrun/internal/service"
	"github.com/gorilla/websocket"
)

func TestHostedBackendLifecycle(t *testing.T) {
	dataDir := filepath.Join(t.TempDir(), "app")
	backend, err := Start(dataDir)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = backend.Close() })
	if err := backend.ConnectVPN(); err == nil {
		t.Fatal("a backend without a native VPN host must not report a VPN connection")
	}
	if !strings.HasPrefix(backend.Endpoint, "http://127.0.0.1:") || len(backend.Token) < 20 {
		t.Fatal("expected a loopback endpoint and a private token")
	}
	client := &http.Client{Timeout: 3 * time.Second}
	request := func(backend *Backend, authenticated bool) *http.Response {
		t.Helper()
		req, err := http.NewRequest(http.MethodGet, backend.Endpoint+"/api/v1/runtime", nil)
		if err != nil {
			t.Fatal(err)
		}
		if authenticated {
			req.Header.Set("Authorization", "Bearer "+backend.Token)
		}
		res, err := client.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { _ = res.Body.Close() })
		return res
	}

	if res := request(backend, false); res.StatusCode != http.StatusUnauthorized {
		t.Fatalf("unauthenticated runtime status = %d", res.StatusCode)
	}
	res := request(backend, true)
	var status model.RuntimeResponse
	if err := json.NewDecoder(res.Body).Decode(&status); err != nil {
		t.Fatal(err)
	}
	if res.StatusCode != http.StatusOK || status.CoreMode != "embedded" {
		t.Fatalf("unexpected runtime: status=%d core mode=%s", res.StatusCode, status.CoreMode)
	}
	conn, _, err := websocket.DefaultDialer.Dial(
		"ws://"+strings.TrimPrefix(backend.Endpoint, "http://")+"/api/v1/realtime/ws",
		http.Header{"Authorization": {"Bearer " + backend.Token}},
	)
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	if err := backend.Close(); err != nil {
		t.Fatal(err)
	}
	if err := conn.SetReadDeadline(time.Now().Add(time.Second)); err != nil {
		t.Fatal(err)
	}
	for {
		if _, _, err := conn.ReadMessage(); err != nil {
			if timeout, _ := err.(interface{ Timeout() bool }); timeout != nil && timeout.Timeout() {
				t.Fatal("live WebSocket was not closed with the backend")
			}
			break
		}
	}

	reopened, err := Start(dataDir)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = reopened.Close() })
	if reopened.Token == backend.Token {
		t.Fatal("backend token was reused on restart")
	}
	if res := request(reopened, true); res.StatusCode != http.StatusOK {
		t.Fatalf("reopened runtime status = %d", res.StatusCode)
	}
}

type stubMobileVPN struct{}

func (stubMobileVPN) Open(service.MobileTunnelSettings) (int, error) {
	return -1, errors.New("unused")
}
func (stubMobileVPN) Protect(int) error { return nil }
func (stubMobileVPN) Close() error      { return nil }

func TestConnectVPNWaitsForSavedMeshResumeOnFailure(t *testing.T) {
	prevWait, prevTimeout := waitForMeshOnConnectFailure, meshConnectWaitTimeout
	waitForMeshOnConnectFailure = true
	meshConnectWaitTimeout = 150 * time.Millisecond
	t.Cleanup(func() {
		waitForMeshOnConnectFailure = prevWait
		meshConnectWaitTimeout = prevTimeout
	})

	// Without a saved mesh profile, a proxy startup failure returns promptly.
	emptyDir := filepath.Join(t.TempDir(), "empty")
	emptyBackend, err := StartWithVPN(emptyDir, stubMobileVPN{})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = emptyBackend.Close() })
	start := time.Now()
	if err := emptyBackend.ConnectVPN(); !errors.Is(err, service.ErrNoEnabledNodes) {
		t.Fatalf("ConnectVPN without mesh = %v, want ErrNoEnabledNodes", err)
	}
	if elapsed := time.Since(start); elapsed >= meshConnectWaitTimeout {
		t.Fatalf("ConnectVPN waited %v without a saved mesh profile", elapsed)
	}

	// With a saved mesh profile in its retry window, ConnectVPN waits before
	// returning so a mobile host does not tear down the foreground service early.
	meshDir := filepath.Join(t.TempDir(), "mesh")
	if err := os.MkdirAll(meshDir, 0700); err != nil {
		t.Fatal(err)
	}
	p := paths.ForDataDir(meshDir)
	if err := os.MkdirAll(filepath.Dir(p.AckTierResumePath()), 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(p.AckTierResumePath(), []byte("https://mesh.invalid\n"), 0600); err != nil {
		t.Fatal(err)
	}
	meshBackend, err := StartWithVPN(meshDir, stubMobileVPN{})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = meshBackend.Close() })
	start = time.Now()
	if err := meshBackend.ConnectVPN(); !errors.Is(err, service.ErrNoEnabledNodes) {
		t.Fatalf("ConnectVPN with mesh = %v, want ErrNoEnabledNodes", err)
	}
	if elapsed := time.Since(start); elapsed < 100*time.Millisecond {
		t.Fatalf("ConnectVPN returned after %v before waiting for saved mesh resume", elapsed)
	}
}
