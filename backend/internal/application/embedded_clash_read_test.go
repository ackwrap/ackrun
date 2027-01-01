package application

import (
	"encoding/json"
	"errors"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"strconv"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

func seedLegacyClashSettings(t *testing.T, app *Application, port string) {
	t.Helper()
	_, err := app.store.DB().Exec(`INSERT OR REPLACE INTO app_settings(key, value, updated_at) VALUES
		('experimental.clash_api.enabled', 'true', 1),
		('experimental.clash_api.port', ?, 1),
		('experimental.clash_api.secret', 'fixture-old-secret', 1)`, port)
	if err != nil {
		t.Fatal(err)
	}
}

func TestExperimentalCacheSettingsIgnoreRetiredController(t *testing.T) {
	f := newEmbeddedBridgeFixture(t)
	seedLegacyClashSettings(t, f.app, "19092")
	const path = "/settings/experimental"
	for _, oldClient := range []bool{false, true} {
		body := map[string]any{
			"cache_file_enabled": true, "cache_file_store_fakeip": oldClient, "cache_file_store_dns": !oldClient,
		}
		if oldClient {
			body["clash_api_enabled"] = true
			body["clash_api_port"] = "9090"
			body["clash_api_secret"] = ""
		}
		f.api(http.MethodPut, path, body, bridgeAdminToken, http.StatusOK)
		data := f.api(http.MethodGet, path, nil, bridgeAdminToken, http.StatusOK)
		var response map[string]any
		if json.Unmarshal(data, &response) != nil || response["cache_file_enabled"] != true ||
			response["cache_file_store_fakeip"] != oldClient || response["cache_file_store_dns"] != !oldClient ||
			response["clash_api_enabled"] != true || response["clash_api_port"] != "9090" {
			t.Fatal("cache settings or legacy response shape changed")
		}
		if _, ok := response["clash_api_secret"]; ok {
			t.Fatal("legacy secret exposed")
		}
		var count int
		err := f.app.store.DB().QueryRow(`SELECT COUNT(*) FROM app_settings WHERE key LIKE 'experimental.clash_api.%' AND updated_at = 1`).Scan(&count)
		if err != nil || count != 3 {
			t.Fatal("cache write modified retired controller settings")
		}
	}
}

func TestEmbeddedClashReadsUseTheCurrentInstance(t *testing.T) {
	f := newEmbeddedBridgeFixture(t)
	const clashSecret = "fixture-clash-secret"
	var requests atomic.Int32
	trap := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		requests.Add(1)
		w.WriteHeader(http.StatusForbidden)
	}))
	t.Cleanup(trap.Close)
	seedLegacyClashSettings(t, f.app, strconv.Itoa(trap.Listener.Addr().(*net.TCPAddr).Port))
	writeConfig := func(tag, controller string) {
		config := map[string]any{
			"outbounds": []map[string]any{{"type": "direct", "tag": tag}},
			"route":     map[string]any{"final": tag},
		}
		if controller != "" {
			config["experimental"] = map[string]any{"clash_api": map[string]any{
				"external_controller": controller, "secret": clashSecret,
			}}
		}
		f.config(config)
	}
	assertProxies := func(data []byte, tag string) {
		t.Helper()
		var snapshot struct {
			Proxies map[string]struct{ Name, Now string }
		}
		if err := json.Unmarshal(data, &snapshot); err != nil ||
			snapshot.Proxies["GLOBAL"].Now != tag || snapshot.Proxies[tag].Name != tag {
			t.Fatalf("invalid proxy snapshot for %q: %v", tag, err)
		}
	}
	writeConfig("first-fixture", "")
	if _, _, ok := f.app.VPNTrafficTotals(); ok {
		t.Fatal("stopped core returned VPN traffic")
	}
	f.api(http.MethodGet, "/clash/proxies", nil, bridgeAdminToken, http.StatusBadGateway)
	f.api(http.MethodPost, "/core/start", nil, bridgeAdminToken, http.StatusOK)
	f.api(http.MethodGet, "/clash/proxies", nil, clashSecret, http.StatusUnauthorized)
	assertProxies(f.api(http.MethodGet, "/clash/proxies", nil, bridgeAdminToken, http.StatusOK), "first-fixture")
	var connections struct {
		Connections   json.RawMessage
		DownloadTotal *int64
		UploadTotal   *int64
	}
	body := f.api(http.MethodGet, "/clash/connections", nil, bridgeAdminToken, http.StatusOK)
	if err := json.Unmarshal(body, &connections); err != nil || connections.DownloadTotal == nil ||
		connections.UploadTotal == nil || string(connections.Connections) != "[]" {
		t.Fatalf("invalid connections snapshot: %v", err)
	}
	if up, down, ok := f.app.VPNTrafficTotals(); !ok || up != *connections.UploadTotal || down != *connections.DownloadTotal {
		t.Fatal("native counters and the connection snapshot disagree")
	}
	f.api(http.MethodDelete, "/clash/connections", nil, bridgeAdminToken, http.StatusNotFound)
	f.api(http.MethodGet, "/clash/configs", nil, bridgeAdminToken, http.StatusNotFound)

	server := httptest.NewServer(f.app.Handler())
	t.Cleanup(server.Close)
	dial := websocket.Dialer{HandshakeTimeout: 3 * time.Second}
	url := "ws" + strings.TrimPrefix(server.URL, "http") + "/api/v1/clash"
	headers := http.Header{}
	headers.Set("Cookie", (&http.Cookie{Name: "ackwrap_api_token", Value: bridgeAdminToken}).String())
	expectReject := func(endpoint string, auth http.Header, status int) {
		t.Helper()
		conn, resp, err := dial.Dial(endpoint, auth)
		if conn != nil {
			_ = conn.Close()
		}
		if resp != nil {
			defer resp.Body.Close()
		}
		if err == nil || resp == nil || resp.StatusCode != status {
			t.Fatalf("expected failed websocket handshake with status %d; got error %v", status, err)
		}
	}
	expectReject(url+"/traffic", nil, http.StatusUnauthorized)
	expectReject(url+"/connections?interval=0", headers, http.StatusBadRequest)
	traffic, _, err := dial.Dial(url+"/traffic", headers)
	if err != nil {
		t.Fatal(err)
	}
	defer traffic.Close()
	_ = traffic.SetReadDeadline(time.Now().Add(4 * time.Second))
	var sample struct{ Up, Down *int64 }
	if err := traffic.ReadJSON(&sample); err != nil || sample.Up == nil || sample.Down == nil {
		t.Fatalf("invalid websocket traffic sample: %v", err)
	}
	stream, _, err := dial.Dial(url+"/connections?interval=10000", headers)
	if err != nil {
		t.Fatal(err)
	}
	defer stream.Close()
	_ = stream.SetReadDeadline(time.Now().Add(3 * time.Second))
	if err := stream.ReadJSON(&connections); err != nil {
		t.Fatalf("missing initial connections snapshot: %v", err)
	}

	// Reload closes both live streams, and subsequent reads use the newly
	// loaded core instead of the settings database's unrelated port.
	listener := reserveEmbeddedTestPort(t)
	addr := listener.Addr().String()
	if err := listener.Close(); err != nil {
		t.Fatal(err)
	}
	writeConfig("second-fixture", addr)
	f.approveRestart()
	for _, conn := range []*websocket.Conn{traffic, stream} {
		_ = conn.SetReadDeadline(time.Now().Add(2 * time.Second))
		for {
			_, _, err := conn.ReadMessage()
			if err != nil {
				var closeErr *websocket.CloseError
				if !errors.As(err, &closeErr) {
					t.Fatalf("stream did not close on instance replacement: %v", err)
				}
				break
			}
		}
	}
	assertProxies(f.api(http.MethodGet, "/clash/proxies", nil, bridgeAdminToken, http.StatusOK), "second-fixture")
	f.core(http.MethodGet, "http://"+addr+"/proxies", bridgeAdminToken, http.StatusUnauthorized)
	assertProxies(f.core(http.MethodGet, "http://"+addr+"/proxies", clashSecret, http.StatusOK), "second-fixture")
	expectReject("ws://"+addr+"/connections?token="+bridgeAdminToken, nil, http.StatusUnauthorized)
	external, _, err := dial.Dial("ws://"+addr+"/connections?token="+clashSecret, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer external.Close()
	_ = external.SetReadDeadline(time.Now().Add(3 * time.Second))
	if err := external.ReadJSON(&connections); err != nil {
		t.Fatalf("external connection stream: %v", err)
	}

	request, err := http.NewRequestWithContext(t.Context(), http.MethodGet, server.URL+"/api/v1/clash/traffic", nil)
	if err != nil {
		t.Fatal(err)
	}
	request.Header.Set("Authorization", "Bearer "+bridgeAdminToken)
	response, err := f.client.Do(request)
	if err != nil {
		t.Fatal(err)
	}
	defer response.Body.Close()
	decoder := json.NewDecoder(response.Body)
	sample = struct{ Up, Down *int64 }{}
	if err := decoder.Decode(&sample); err != nil || response.StatusCode != http.StatusOK || sample.Up == nil || sample.Down == nil {
		t.Fatalf("invalid HTTP traffic sample: %v", err)
	}
	f.api(http.MethodPost, "/core/stop", nil, bridgeAdminToken, http.StatusOK)
	for {
		if err := decoder.Decode(&sample); err == io.EOF {
			break
		} else if err != nil {
			t.Fatalf("HTTP stream did not end on stop: %v", err)
		}
	}
	f.api(http.MethodGet, "/clash/traffic", nil, bridgeAdminToken, http.StatusBadGateway)
	if got := requests.Load(); got != 0 {
		t.Fatalf("unexpected loopback Clash requests: %d", got)
	}
}
