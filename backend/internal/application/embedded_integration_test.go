package application

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"

	"github.com/gorilla/websocket"

	"github.com/ackwrap/ackrun/internal/buildinfo"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/paths"
	"github.com/ackwrap/ackrun/internal/service"
)

func TestEmbeddedApplicationLifecycle(t *testing.T) {
	const coreVersion = "1.14.12"
	originalVersion := buildinfo.Version
	buildinfo.Version = "1.6.9"
	t.Cleanup(func() { buildinfo.Version = originalVersion })
	dataDir := t.TempDir()
	t.Setenv("ACKWRAP_DATA_DIR", dataDir)
	legacyDir := filepath.Join(dataDir, "unusable-legacy-bin")
	if err := os.WriteFile(legacyDir, nil, 0600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("ACKWRAP_BINARY_DIR", legacyDir)
	p := paths.Default()
	app, err := New(Options{Paths: p})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = app.Close() })

	origin := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		_, _ = io.WriteString(w, "forwarded by the embedded core")
	}))
	t.Cleanup(origin.Close)
	assertListenerReleased(t, "127.0.0.1:9097")
	mixed := reserveEmbeddedTestPort(t)
	clash := reserveEmbeddedTestPort(t)
	mixedAddr, clashAddr := mixed.Addr().String(), clash.Addr().String()
	mixedPort := mixed.Addr().(*net.TCPAddr).Port
	_ = mixed.Close()
	_ = clash.Close()
	coreSecret, err := service.LoadOrCreateCoreAPIToken(p)
	if err != nil {
		t.Fatal(err)
	}
	writeConfig := func(port int, debug string) {
		t.Helper()
		config := fmt.Sprintf(`{
			"log":{"level":"info"},
			"inbounds":[{"type":"mixed","tag":"mixed","listen":"127.0.0.1","listen_port":%d}],
			"outbounds":[{"type":"direct","tag":"direct"},{"type":"selector","tag":"proxy","outbounds":["direct"]}],
			"route":{"final":"direct"},
			"experimental":{"clash_api":{"external_controller":%q}%s},
			"services":[{"type":"api","tag":"ackwrap-runtime-api","listen":"127.0.0.1","listen_port":9097,"secret":%q}]
		}`, port, clashAddr, debug, coreSecret)
		if err := os.WriteFile(p.ConfigPath, []byte(config), 0600); err != nil {
			t.Fatal(err)
		}
	}
	request := func(method, path string, status int) string {
		t.Helper()
		rec := httptest.NewRecorder()
		app.Handler().ServeHTTP(rec, httptest.NewRequest(method, "/api/v1"+path, nil))
		if rec.Code != status {
			t.Fatalf("%s %s = %d, want %d", method, path, rec.Code, status)
		}
		return rec.Body.String()
	}
	assertRunning := func() {
		t.Helper()
		body := request(http.MethodGet, "/runtime", http.StatusOK)
		var status model.RuntimeResponse
		if err := json.Unmarshal([]byte(body), &status); err != nil {
			t.Fatal(err)
		}
		if status.Status != model.RuntimeRunning || status.CoreMode != "embedded" || status.Version != coreVersion ||
			status.ProxyPort != mixedPort || status.CoreUptimeSeconds == nil || strings.Contains(body, `"pid"`) {
			t.Fatalf("unexpected running status: %+v", status)
		}
		proxy, _ := url.Parse("http://" + mixedAddr)
		client := &http.Client{Transport: &http.Transport{Proxy: http.ProxyURL(proxy), DisableKeepAlives: true}, Timeout: 5 * time.Second}
		resp, err := client.Get(origin.URL)
		if err != nil {
			t.Fatal(err)
		}
		defer resp.Body.Close()
		reply, err := io.ReadAll(resp.Body)
		if err != nil || resp.StatusCode != http.StatusOK || string(reply) != "forwarded by the embedded core" {
			t.Fatalf("loopback forwarding returned %d, %q, %v", resp.StatusCode, reply, err)
		}
	}

	writeConfig(mixedPort, "")
	if body := request(http.MethodGet, "/config/status?validate=true", http.StatusOK); !strings.Contains(body, `"valid":true`) {
		t.Fatal("the active config was not checked by the embedded library")
	}
	request(http.MethodPost, "/core/start", http.StatusOK)
	assertRunning() // startup still requires the patched node-exposure API to sync
	const insightsPath = "/runtime/traffic-insights"
	var insights model.TrafficInsightsResponse
	bodyInsights := request(http.MethodGet, insightsPath+"?dimension=outbound&direction=direct&limit=1", http.StatusOK)
	if json.Unmarshal([]byte(bodyInsights), &insights) != nil || !insights.CoreRunning ||
		insights.Dimension != "outbound" || insights.Direction != "direct" ||
		len(insights.Rows) != 1 || insights.Rows[0].Key != "direct" || insights.Rows[0].Connections == 0 {
		t.Fatal("traffic insights did not report the loopback exchange")
	}
	if reset := request(http.MethodDelete, insightsPath, http.StatusOK); !strings.Contains(reset, `"success":true`) {
		t.Fatal("could not clear traffic insights")
	}
	var takeover model.RuntimeNetworkStatus
	if body := request(http.MethodGet, "/runtime/network", http.StatusOK); json.Unmarshal([]byte(body), &takeover) != nil ||
		takeover.TUN.Status != "inactive" || takeover.DNSMasq.Status != "inactive" {
		t.Fatal("Mixed was incorrectly reported as using TUN or dnsmasq takeover")
	}
	assertEmbeddedWebSocketStatus(t, app.Handler())
	checkDynamicEmbeddedInbound(t, coreSecret, origin.URL)
	request(http.MethodGet, "/clash/proxies", http.StatusOK)

	if logs := request(http.MethodGet, "/logs/core", http.StatusOK); !strings.Contains(logs, "sing-box started") || strings.Contains(logs, coreSecret) {
		t.Fatal("core log callback is missing or contains its private token")
	}
	client := &http.Client{Transport: &http.Transport{Proxy: nil, DisableKeepAlives: true}, Timeout: 5 * time.Second}
	response, err := client.Get("http://" + clashAddr + "/version")
	if err != nil {
		t.Fatal(err)
	}
	_ = response.Body.Close()
	if response.StatusCode != http.StatusOK {
		t.Fatalf("Clash API /version = %d", response.StatusCode)
	}
	if runtime.GOOS == "linux" || runtime.GOOS == "windows" || runtime.GOOS == "darwin" {
		if _, err := service.RepairNetwork(p, true); !errors.Is(err, service.ErrNetworkRepairCoreRunning) {
			t.Fatalf("forced repair should reject the live library instance: %v", err)
		}
	}
	var installed model.InstallStateResponse
	if body := request(http.MethodGet, "/installer/sing-box", http.StatusOK); json.Unmarshal([]byte(body), &installed) != nil ||
		installed.Status != model.InstallDone || installed.Version != coreVersion {
		t.Fatal("compatibility status did not report the linked core")
	}
	request(http.MethodPost, "/installer/sing-box/install", http.StatusConflict)

	writeConfig(mixedPort, `,"debug":{"gc_percent":50}`)
	request(http.MethodPost, "/core/reload-config", http.StatusInternalServerError)
	assertRunning() // an invalid candidate must not stop the current one

	busy := reserveEmbeddedTestPort(t)
	writeConfig(busy.Addr().(*net.TCPAddr).Port, "")
	request(http.MethodPost, "/core/reload-config", http.StatusConflict)
	assertRunning()
	var review service.ConfigReconcileState
	if err := json.Unmarshal([]byte(request(http.MethodGet, "/config/reconcile", http.StatusOK)), &review); err != nil || review.Changes == nil || !review.Changes.Restart || review.Revision == "" {
		t.Fatal("missing port conflict restart review")
	}
	rec := httptest.NewRecorder()
	app.Handler().ServeHTTP(rec, httptest.NewRequest(http.MethodPost, "/api/v1/config/reconcile", strings.NewReader(fmt.Sprintf(`{"revision":%q}`, review.Revision))))
	var failed service.ConfigReconcileState
	if rec.Code != http.StatusOK || json.Unmarshal(rec.Body.Bytes(), &failed) != nil || failed.Status != "failed" || failed.Applied != "" {
		t.Fatal("port-conflict reload did not restore the running snapshot")
	}
	assertRunning()

	// Manual restart must not approve an edit made since the review.
	next := reserveEmbeddedTestPort(t)
	nextAddr := next.Addr().String()
	nextPort := next.Addr().(*net.TCPAddr).Port
	_ = next.Close()
	request(http.MethodPost, "/core/reload-config", http.StatusConflict)
	writeConfig(nextPort, "")
	request(http.MethodPost, "/core/restart", http.StatusConflict)
	assertRunning()
	request(http.MethodPost, "/core/restart", http.StatusOK)
	assertListenerReleased(t, mixedAddr)
	mixedAddr, mixedPort = nextAddr, nextPort
	assertRunning()
	var restarted service.ConfigReconcileState
	if err := json.Unmarshal([]byte(request(http.MethodGet, "/config/reconcile", http.StatusOK)), &restarted); err != nil ||
		restarted.Status != "succeeded" || restarted.Applied != "restart" || restarted.Revision != "" {
		t.Fatalf("manual restart left a pending review: %+v", restarted)
	}
	writeConfig(busy.Addr().(*net.TCPAddr).Port, "")
	request(http.MethodPost, "/core/reload-config", http.StatusConflict)
	request(http.MethodPost, "/core/restart", http.StatusInternalServerError)
	if err := json.Unmarshal([]byte(request(http.MethodGet, "/config/reconcile", http.StatusOK)), &restarted); err != nil ||
		restarted.Status != "failed" || restarted.Error == "" {
		t.Fatal("failed manual restart lost its retry state")
	}
	assertRunning()

	writeConfig(mixedPort, "")
	request(http.MethodPost, "/core/restart", http.StatusOK)
	assertRunning()

	// A package upgrade already interrupts the core. Start the reviewed
	// listener directly, without ever binding the previous port again.
	upgraded := reserveEmbeddedTestPort(t)
	newAddr, newPort := upgraded.Addr().String(), upgraded.Addr().(*net.TCPAddr).Port
	_ = upgraded.Close()
	writeConfig(newPort, "")
	request(http.MethodPost, "/core/reload-config", http.StatusConflict)
	if err := app.Close(); err != nil {
		t.Fatal(err)
	}
	occupied, err := net.Listen("tcp", mixedAddr)
	if err != nil {
		t.Fatal(err)
	}
	defer occupied.Close()
	buildinfo.Version = "1.6.10"
	reopened, err := New(Options{Paths: p})
	if err != nil {
		t.Fatal(err)
	}
	app = reopened
	if err := app.StartCoreIfConfigured(); err != nil {
		t.Fatal(err)
	}
	mixedAddr, mixedPort = newAddr, newPort
	assertRunning()
	if state := app.reconcile.State(); state.Status != "succeeded" || state.Revision != "" {
		t.Fatalf("upgrade left a pending restart: %+v", state)
	}
	if _, err := os.Stat(p.ConfigReconcilePath()); !os.IsNotExist(err) {
		t.Fatal("completed upgrade review survived on disk")
	}
	request(http.MethodPost, "/core/stop", http.StatusOK)
	if reset := request(http.MethodDelete, insightsPath, http.StatusConflict); !strings.Contains(reset, `"code":"CORE_NOT_READY"`) {
		t.Fatal("resetting a stopped core did not return the readiness error")
	}
	assertListenerReleased(t, mixedAddr)
	assertListenerReleased(t, clashAddr)
	assertListenerReleased(t, "127.0.0.1:9097")
	if err := app.StartCoreIfConfigured(); err != nil {
		t.Fatal(err)
	}
	if runtime.GOOS == "linux" {
		if body := request(http.MethodGet, "/runtime", http.StatusOK); !strings.Contains(body, `"status":"stopped"`) {
			t.Fatal("launch-time recovery overrode an explicit stop")
		}
		request(http.MethodPost, "/core/start", http.StatusOK)
	}
	assertRunning()
	if err := app.Close(); err != nil {
		t.Fatal(err)
	}
	request(http.MethodPost, "/core/start", http.StatusInternalServerError)
	assertListenerReleased(t, mixedAddr)
	assertListenerReleased(t, "127.0.0.1:9097")
}

func TestEmbeddedGeneratedInboundModes(t *testing.T) {
	f := newEmbeddedBridgeFixture(t)
	f.node(1080)
	app := f.app
	for _, mode := range []string{"mixed", "tun", "tun_mixed"} {
		t.Run(mode, func(t *testing.T) {
			if err := app.store.SetInboundMode(mode); err != nil {
				t.Fatal(err)
			}
			body := `{"default_outbound":"direct","inbound_listen":"127.0.0.1","inbound_port":17890}`
			req := httptest.NewRequest(http.MethodPost, "/api/v1/config/generate", strings.NewReader(body))
			req.Header.Set("Content-Type", "application/json")
			req.Header.Set("Authorization", "Bearer "+bridgeAdminToken)
			rec := httptest.NewRecorder()
			app.Handler().ServeHTTP(rec, req)
			var response struct {
				Valid bool   `json:"valid"`
				Error string `json:"error"`
			}
			if rec.Code != http.StatusOK || json.Unmarshal(rec.Body.Bytes(), &response) != nil || !response.Valid {
				t.Fatalf("generated %s config was not validated: HTTP %d, %s", mode, rec.Code, response.Error)
			}
		})
	}
}

func checkDynamicEmbeddedInbound(t *testing.T, token, origin string) {
	t.Helper()
	listener := reserveEmbeddedTestPort(t)
	address := listener.Addr().String()
	port := listener.Addr().(*net.TCPAddr).Port
	_ = listener.Close()
	apiURL := "http://127.0.0.1:9097/api/v1"
	client := &http.Client{Transport: &http.Transport{Proxy: nil, DisableKeepAlives: true}, Timeout: 5 * time.Second}
	call := func(method, path, content string, code int) {
		t.Helper()
		req, err := http.NewRequestWithContext(t.Context(), method, apiURL+path, strings.NewReader(content))
		if err != nil {
			t.Fatal(err)
		}
		req.Header.Set("Authorization", "Bearer "+token)
		req.Header.Set("Content-Type", "application/json")
		response, err := client.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		_ = response.Body.Close()
		if response.StatusCode != code {
			t.Fatalf("runtime API %s = %d, want %d", method, response.StatusCode, code)
		}
	}
	call(http.MethodGet, "/health", "", http.StatusOK)
	call(http.MethodPut, "/node-exposures/1000", fmt.Sprintf(`{"inbound":{"type":"mixed","listen":"127.0.0.1","listen_port":%d},"outbound_tag":"direct"}`, port), http.StatusOK)
	proxy, _ := url.Parse("http://" + address)
	throughExposure := &http.Client{Transport: &http.Transport{Proxy: http.ProxyURL(proxy), DisableKeepAlives: true}, Timeout: 5 * time.Second}
	response, err := throughExposure.Get(origin)
	if err != nil {
		t.Fatal(err)
	}
	defer response.Body.Close()
	reply, err := io.ReadAll(response.Body)
	if err != nil || string(reply) != "forwarded by the embedded core" {
		t.Fatal("dynamic node exposure did not forward to the loopback origin")
	}
	call(http.MethodDelete, "/node-exposures/1000", "", http.StatusNoContent)
	assertListenerReleased(t, address)
}

func reserveEmbeddedTestPort(t *testing.T) net.Listener {
	t.Helper()
	listener, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = listener.Close() })
	return listener
}

func assertListenerReleased(t *testing.T, address string) {
	t.Helper()
	var err error
	for i := 0; i < 10; i++ {
		var listener net.Listener
		if listener, err = net.Listen("tcp4", address); err == nil {
			_ = listener.Close()
			return
		}
		time.Sleep(10 * time.Millisecond)
	}
	_, port, _ := net.SplitHostPort(address)
	t.Fatalf("port %s unavailable: %v", port, err)
}

func assertEmbeddedWebSocketStatus(t *testing.T, handler http.Handler) {
	t.Helper()
	server := httptest.NewServer(handler)
	defer server.Close()
	dialer := websocket.Dialer{HandshakeTimeout: 5 * time.Second}
	conn, _, err := dialer.Dial("ws"+strings.TrimPrefix(server.URL, "http")+"/api/v1/realtime/ws", nil)
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	if err := conn.SetReadDeadline(time.Now().Add(5 * time.Second)); err != nil {
		t.Fatal(err)
	}
	for i := 0; i < 4; i++ {
		var event struct {
			Type string
			Data json.RawMessage
		}
		if err := conn.ReadJSON(&event); err != nil {
			t.Fatal(err)
		}
		if event.Type == "core.status" {
			if !strings.Contains(string(event.Data), `"status":"running"`) || !strings.Contains(string(event.Data), `"pid":0`) {
				t.Fatal("WebSocket did not report a running pidless core")
			}
			return
		}
	}
	t.Fatal("WebSocket has no initial core.status")
}
