package application

import (
	"encoding/json"
	"encoding/pem"
	"errors"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/paths"
	"github.com/ackwrap/ackrun/internal/service"
)

func TestEmbeddedRuntimeOperationsUseCurrentInstanceWithoutClashHTTP(t *testing.T) {
	t.Setenv("ACKWRAP_DATA_DIR", t.TempDir())
	const managerToken = "runtime-fixture-ackwrap-token"
	p := paths.Default()
	app, err := New(Options{Paths: p, APIToken: managerToken})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = app.Close() })

	// The configured Clash port points at a trap, and the actual Box has no
	// Clash listener. None of the migrated operations should call the trap.
	var clashRequests atomic.Int32
	trap := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		clashRequests.Add(1)
		w.WriteHeader(http.StatusForbidden)
	}))
	defer trap.Close()
	_, trapPort, err := net.SplitHostPort(trap.Listener.Addr().String())
	if err != nil {
		t.Fatal(err)
	}
	if err := app.store.SetExperimentalSettings(&model.ExperimentalSettings{
		ClashAPIEnabled: true, ClashAPIPort: trapPort, ClashAPISecret: "runtime-fixture-unused-clash-token",
	}); err != nil {
		t.Fatal(err)
	}

	const testGroup = "Test / selector?#%"
	probeStarted := make(chan struct{})
	probe := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		if req.Method != http.MethodHead {
			t.Errorf("probe method = %s, want HEAD", req.Method)
		}
		if req.URL.Path == "/hold" {
			close(probeStarted)
			<-req.Context().Done()
			return
		}
		time.Sleep(5 * time.Millisecond)
		w.WriteHeader(http.StatusNoContent)
	}))
	defer probe.Close()
	cert := pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: probe.Certificate().Raw})
	origin := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		_, _ = io.WriteString(w, "synthetic traffic through the selected outbound")
	}))
	defer origin.Close()
	mixed := reserveEmbeddedTestPort(t)
	mixedAddr := mixed.Addr().String()
	mixedPort := mixed.Addr().(*net.TCPAddr).Port
	_ = mixed.Close()
	coreToken, err := service.LoadOrCreateCoreAPIToken(p)
	if err != nil {
		t.Fatal(err)
	}
	config, err := json.Marshal(map[string]any{
		"certificate":  map[string]any{"store": "none", "certificate": string(cert)},
		"inbounds":     []map[string]any{{"type": "mixed", "tag": "mixed", "listen": "127.0.0.1", "listen_port": mixedPort}},
		"route":        map[string]any{"final": testGroup},
		"experimental": map[string]any{"clash_api": map[string]any{}},
		"services":     []map[string]any{{"type": "api", "tag": "ackwrap-runtime-api", "listen": "127.0.0.1", "listen_port": 9097, "secret": coreToken}},
		"outbounds": []map[string]any{
			{"type": "direct", "tag": "probe-out"},
			{"type": "block", "tag": "reject"},
			{"type": "selector", "tag": testGroup, "outbounds": []string{"reject", "probe-out"}},
		},
	})
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(p.ConfigPath, config, 0600); err != nil {
		t.Fatal(err)
	}
	request := func(method, path, body string, authenticated bool, want int) []byte {
		t.Helper()
		req := httptest.NewRequest(method, "/api/v1"+path, strings.NewReader(body))
		if authenticated {
			req.Header.Set("Authorization", "Bearer "+managerToken)
		}
		response := httptest.NewRecorder()
		app.Handler().ServeHTTP(response, req)
		if response.Code != want {
			t.Fatalf("%s %s returned %d, want %d: %s", method, path, response.Code, want, response.Body)
		}
		return response.Body.Bytes()
	}

	request(http.MethodPost, "/core/start", "", true, http.StatusOK)
	request(http.MethodGet, "/runtime/network", "", false, http.StatusUnauthorized)
	request(http.MethodGet, "/runtime/network", "", true, http.StatusOK)
	if delay, err := app.singbox.ProbeOutboundDelay("probe-out", probe.URL); err != nil || delay <= 0 {
		t.Fatalf("library probe = %d, err = %v, want positive delay", delay, err)
	}
	if _, err := app.singbox.ProbeOutboundDelay("missing", probe.URL); !errors.Is(err, service.ErrCoreOutboundNotFound) {
		t.Fatalf("missing outbound error = %v", err)
	}
	selection := "/clash/proxies/" + url.PathEscape(testGroup)
	request(http.MethodPut, selection, `{"name":"probe-out"}`, false, http.StatusUnauthorized)
	request(http.MethodPut, selection, `{"name":"missing"}`, true, http.StatusBadRequest)
	request(http.MethodPut, selection, `{"name":"probe-out"}`, true, http.StatusNoContent)

	app.runtime.SampleTraffic()
	proxy, _ := url.Parse("http://" + mixedAddr)
	// Send the TLS handshake and request through the CONNECT tunnel so the
	// tracker sees upload traffic even when the HTTP request has no body.
	client := origin.Client()
	transport := client.Transport.(*http.Transport).Clone()
	transport.Proxy = http.ProxyURL(proxy)
	transport.DisableKeepAlives = true
	client.Transport = transport
	client.Timeout = 3 * time.Second
	response, err := client.Get(origin.URL)
	if err != nil {
		t.Fatal(err)
	}
	reply, readErr := io.ReadAll(response.Body)
	_ = response.Body.Close()
	if readErr != nil || string(reply) != "synthetic traffic through the selected outbound" {
		t.Fatalf("selector did not affect the running core: status = %d, error = %v", response.StatusCode, readErr)
	}
	app.runtime.SampleTraffic()
	var summary model.ControlSummary
	if err := json.Unmarshal(request(http.MethodGet, "/runtime/summary", "", true, http.StatusOK), &summary); err != nil {
		t.Fatal(err)
	}
	if summary.TrafficError != "" || summary.MonthlyTraffic.DownloadBytes == 0 || summary.MonthlyTraffic.UploadBytes == 0 {
		t.Fatalf("in-process traffic sample missing: %+v", summary)
	}

	inFlight := make(chan error, 1)
	go func() {
		_, err := app.singbox.ProbeOutboundDelay("probe-out", probe.URL+"/hold")
		inFlight <- err
	}()
	select {
	case <-probeStarted:
	case <-time.After(3 * time.Second):
		t.Fatal("blocking probe did not reach its target")
	}
	request(http.MethodPost, "/core/stop", "", true, http.StatusOK)
	select {
	case err := <-inFlight:
		if !errors.Is(err, service.ErrCoreNotReady) {
			t.Fatalf("in-flight probe after stop = %v, want not ready", err)
		}
	case <-time.After(3 * time.Second):
		t.Fatal("stopped core did not cancel its in-flight probe")
	}
	request(http.MethodPut, selection, `{"name":"probe-out"}`, true, http.StatusBadGateway)
	if _, err := app.singbox.ProbeOutboundDelay("probe-out", probe.URL); !errors.Is(err, service.ErrCoreNotReady) {
		t.Fatalf("stopped core probe error = %v", err)
	}
	if got := clashRequests.Load(); got != 0 {
		t.Fatalf("migrated operations made %d Clash HTTP requests", got)
	}
}
