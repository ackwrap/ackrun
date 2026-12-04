package mobilehost

import (
	"encoding/json"
	"net/http"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/ackwrap/ackrun/internal/model"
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
