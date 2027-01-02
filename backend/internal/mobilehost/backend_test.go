package mobilehost

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/paths"
	"github.com/ackwrap/ackrun/internal/service"
	"github.com/ackwrap/ackrun/internal/store"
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

func TestIOSBackendHandoff(t *testing.T) {
	dir := t.TempDir()
	backend, err := startWithVPN(dir, stubMobileVPN{}, true)
	if err != nil {
		t.Fatal(err)
	}
	defer backend.Close()
	// A browser can open a TCP connection ahead of sending its first
	// request. It must not delay the extension taking the data directory.
	conn, err := net.DialTimeout("tcp", backend.listener.Addr().String(), time.Second)
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	deadline := time.Now().Add(time.Second)
	for {
		backend.listener.mu.Lock()
		connected := len(backend.listener.sockets) != 0
		backend.listener.mu.Unlock()
		if connected {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("management preconnection was not accepted")
		}
		time.Sleep(time.Millisecond)
	}
	start := time.Now()
	if err := backend.Close(); err != nil {
		t.Fatal(err)
	}
	elapsed := time.Since(start)
	start = time.Now()
	reopened, err := StartWithVPN(dir, stubMobileVPN{})
	if err != nil {
		t.Fatal(err)
	}
	defer reopened.Close()
	t.Logf("management handoff: stop=%v reopen=%v", elapsed, time.Since(start))
	if elapsed >= 2*time.Second {
		t.Fatal("unused management socket delayed VPN startup")
	}
}

func TestIOSHandoffDrainsActiveRequest(t *testing.T) {
	socket, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	listener := &localListener{Listener: socket, sockets: make(map[*localConn]struct{})}
	started, release := make(chan struct{}), make(chan struct{})
	server := &http.Server{Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		close(started)
		select {
		case <-release:
			w.WriteHeader(http.StatusNoContent)
		case <-r.Context().Done():
			t.Error("shutdown interrupted a save")
		}
	})}
	listener.enableHandoff(server)
	defer server.Close()
	go server.Serve(listener)
	result := make(chan error, 1)
	go func() {
		client := &http.Client{Timeout: 3 * time.Second}
		resp, err := client.Post("http://"+socket.Addr().String(), "text/plain", nil)
		if err == nil {
			resp.Body.Close()
			if resp.StatusCode != http.StatusNoContent {
				err = errors.New("save did not complete")
			}
		}
		result <- err
	}()
	select {
	case <-started:
	case <-time.After(2 * time.Second):
		t.Fatal("save did not start")
	}
	server.RegisterOnShutdown(func() { close(release) })
	ctx, cancel := context.WithTimeout(t.Context(), 2*time.Second)
	defer cancel()
	if err := server.Shutdown(ctx); err != nil {
		t.Fatal(err)
	}
	if err := <-result; err != nil {
		t.Fatal(err)
	}
}

func BenchmarkIOSBackendReopen(b *testing.B) {
	dir := b.TempDir()
	db, err := store.OpenApplication(paths.ForDataDir(dir).DBPath)
	if err != nil {
		b.Fatal(err)
	}
	sub, err := db.CreateSubscription(&model.SubscriptionRequest{Name: "fixture", URL: "manual://local"})
	if err != nil {
		b.Fatal(err)
	}
	nodes := make([]model.ParsedNode, 1000)
	for i := range nodes {
		nodes[i] = model.ParsedNode{
			Name: fmt.Sprintf("HK-%d", i), Type: "socks", Server: "192.0.2.1",
			ServerPort: 1000 + i, RawJSON: "{}",
		}
	}
	if err := db.UpsertSubscriptionNodes(sub.ID, nodes); err != nil {
		b.Fatal(err)
	}
	if err := db.Close(); err != nil {
		b.Fatal(err)
	}
	reopen := func() {
		backend, err := StartWithVPN(dir, stubMobileVPN{})
		if err != nil {
			b.Fatal(err)
		}
		if err := backend.Close(); err != nil {
			b.Fatal(err)
		}
	}
	reopen() // The containing app has already initialized the database.
	b.ReportAllocs()
	for b.Loop() {
		reopen()
	}
}

func TestConnectVPNMeshResumeOnFailure(t *testing.T) {
	// The Packet Tunnel can return as soon as there is no saved profile.
	emptyDir := filepath.Join(t.TempDir(), "empty")
	emptyBackend, err := StartWithVPN(emptyDir, stubMobileVPN{})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = emptyBackend.Close() })
	if err := emptyBackend.connectVPN(true); !errors.Is(err, service.ErrNoEnabledNodes) {
		t.Fatalf("ConnectVPN without mesh = %v, want ErrNoEnabledNodes", err)
	}
	if emptyBackend.MeshResumePending() {
		t.Fatal("Packet Tunnel returned with an outstanding resume")
	}

	// Android must return the failure to the serial worker while the mesh
	// retries, so the very next queued disconnect can cancel the attempt.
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
	for attempt := 1; attempt <= 2; attempt++ {
		if err := meshBackend.connectVPN(false); !errors.Is(err, service.ErrNoEnabledNodes) {
			t.Fatalf("ConnectVPN with mesh = %v, want ErrNoEnabledNodes", err)
		}
		if !meshBackend.MeshResumePending() {
			t.Fatalf("attempt %d lost pending recovery on proxy failure", attempt)
		}
		if err := meshBackend.DisconnectVPN(); err != nil || meshBackend.MeshResumePending() {
			t.Fatalf("attempt %d did not cancel recovery: %v", attempt, err)
		}
	}
}
