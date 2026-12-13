package application

import (
	"bytes"
	"errors"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/gin-gonic/gin"

	"github.com/ackwrap/ackrun/internal/paths"
)

func testApplication(t *testing.T) *Application {
	t.Helper()
	dataDir := t.TempDir()
	t.Setenv("ACKWRAP_DATA_DIR", dataDir)
	t.Setenv("ACKWRAP_BINARY_DIR", filepath.Join(dataDir, "bin"))
	app, err := New(Options{Paths: paths.Default()})
	if err != nil {
		t.Fatal(err)
	}
	return app
}

func TestApplicationLifecycleIsIdempotent(t *testing.T) {
	app := testApplication(t)
	if err := app.Start(); err != nil {
		t.Fatal(err)
	}
	if err := app.Start(); err != nil {
		t.Fatalf("second Start() error = %v", err)
	}
	app.PrepareShutdown()
	app.PrepareShutdown()
	if err := app.Start(); !errors.Is(err, ErrClosed) {
		t.Fatalf("Start() after shutdown error = %v, want %v", err, ErrClosed)
	}
	if err := app.Close(); err != nil {
		t.Fatal(err)
	}
	if err := app.Close(); err != nil {
		t.Fatalf("second Close() error = %v", err)
	}
}

func TestPrepareShutdownInterruptsAutomaticCoreStart(t *testing.T) {
	app := testApplication(t)
	defer app.Close()
	if err := os.WriteFile(paths.Default().ConfigPath, []byte(`{"log":{"disabled":true}}`), 0600); err != nil {
		t.Fatal(err)
	}
	entered, release := make(chan struct{}), make(chan struct{})
	app.singbox.SetStartHooks(func() error {
		close(entered)
		<-release
		return nil
	}, nil)
	result := make(chan error, 1)
	go func() { result <- app.StartCoreIfConfigured() }()
	select {
	case err := <-result:
		t.Fatalf("automatic start skipped the startup hook: %v", err)
	case <-entered:
	}
	// The hook holds both lifecycle locks. When it returns, startup must
	// already see the shutdown request, before it can bind any listeners.
	time.AfterFunc(100*time.Millisecond, func() { close(release) })
	app.PrepareShutdown()
	if err := <-result; err == nil || !strings.Contains(err.Error(), "closing") {
		t.Fatalf("automatic start did not observe shutdown: %v", err)
	}
}

func TestApplicationServesEmbeddedSPAAndAssets(t *testing.T) {
	app := testApplication(t)
	defer app.Close()

	indexRecorder := httptest.NewRecorder()
	app.Handler().ServeHTTP(indexRecorder, httptest.NewRequest(http.MethodGet, "/nodes", nil))
	if indexRecorder.Code != http.StatusOK || !strings.Contains(indexRecorder.Body.String(), `<div id="root"></div>`) {
		t.Fatalf("SPA response = %d %s", indexRecorder.Code, indexRecorder.Body.String())
	}
	assetRecorder := httptest.NewRecorder()
	app.Handler().ServeHTTP(assetRecorder, httptest.NewRequest(http.MethodGet, "/favicon.png", nil))
	if assetRecorder.Code != http.StatusOK || assetRecorder.Body.Len() == 0 || !strings.HasPrefix(assetRecorder.Header().Get("Content-Type"), "image/png") {
		t.Fatalf("asset response = %d type=%q size=%d", assetRecorder.Code, assetRecorder.Header().Get("Content-Type"), assetRecorder.Body.Len())
	}
	apiRecorder := httptest.NewRecorder()
	app.Handler().ServeHTTP(apiRecorder, httptest.NewRequest(http.MethodGet, "/api/v1/missing", nil))
	if apiRecorder.Code != http.StatusNotFound || !strings.Contains(apiRecorder.Body.String(), "NOT_FOUND") {
		t.Fatalf("API fallback = %d %s", apiRecorder.Code, apiRecorder.Body.String())
	}
}

func TestApplicationKeepsSharedClashRoutesWithoutExternalPanels(t *testing.T) {
	app := testApplication(t)
	defer app.Close()

	for _, request := range []struct{ method, path string }{
		{http.MethodGet, "/api/v1/clash-status"},
		{http.MethodGet, "/api/v1/clash/rules"},
		{http.MethodGet, "/api/v1/clash/configs"},
		{http.MethodPatch, "/api/v1/clash/configs"},
		{http.MethodDelete, "/api/v1/clash/connections"},
		{http.MethodDelete, "/api/v1/clash/connections/example"},
		{http.MethodGet, "/api/v1/clash/proxies/example"},
		{http.MethodGet, "/api/v1/clash/proxies/example/other"},
		{http.MethodGet, "/api/v1/clash/group/example"},
		{http.MethodGet, "/api/v1/setup"},
		{http.MethodPost, "/api/v1/setup"},
		{http.MethodGet, "/api/v1/setup/options"},
		{http.MethodPut, "/api/v1/setup/options"},
		{http.MethodGet, "/api/v1/settings/dashboards"},
		{http.MethodPost, "/api/v1/settings/dashboards/check"},
		{http.MethodPost, "/api/v1/settings/dashboards/example/install"},
		{http.MethodDelete, "/api/v1/settings/dashboards/example"},
	} {
		recorder := httptest.NewRecorder()
		app.Handler().ServeHTTP(recorder, httptest.NewRequest(request.method, request.path, nil))
		if recorder.Code != http.StatusNotFound {
			t.Errorf("%s %s status = %d, want 404", request.method, request.path, recorder.Code)
		}
	}

	want := map[string]bool{
		"GET /api/v1/clash/traffic":       false,
		"GET /api/v1/clash/connections":   false,
		"GET /api/v1/clash/proxies":       false,
		"GET /api/v1/clash/proxies/*name": false,
		"PUT /api/v1/clash/proxies/*name": false,
		"GET /api/v1/clash/group/*name":   false,
	}
	for _, route := range app.Handler().(*gin.Engine).Routes() {
		if !strings.HasPrefix(route.Path, "/api/v1/clash/") {
			continue
		}
		key := route.Method + " " + route.Path
		if _, exists := want[key]; !exists {
			t.Errorf("unexpected Clash route: %s", key)
		} else {
			want[key] = true
		}
	}
	for route, found := range want {
		if !found {
			t.Errorf("shared route missing: %s", route)
		}
	}
}

func TestGeneralSettingsAPIControlsCoreAutoStart(t *testing.T) {
	app := testApplication(t)
	defer app.Close()

	getRecorder := httptest.NewRecorder()
	app.Handler().ServeHTTP(getRecorder, httptest.NewRequest(http.MethodGet, "/api/v1/settings/general", nil))
	if getRecorder.Code != http.StatusOK || !strings.Contains(getRecorder.Body.String(), `"auto_start_core":true`) || !strings.Contains(getRecorder.Body.String(), `"dnsmasq_takeover_enabled":true`) {
		t.Fatalf("default general settings response = %d %s", getRecorder.Code, getRecorder.Body.String())
	}

	putRecorder := httptest.NewRecorder()
	app.Handler().ServeHTTP(putRecorder, httptest.NewRequest(http.MethodPut, "/api/v1/settings/general", strings.NewReader(`{"auto_start_core":false}`)))
	if putRecorder.Code != http.StatusOK {
		t.Fatalf("update general settings response = %d %s", putRecorder.Code, putRecorder.Body.String())
	}
	settings, err := app.store.GetGeneralSettings()
	if err != nil {
		t.Fatal(err)
	}
	if settings.AutoStartCore {
		t.Fatal("core auto-start was not disabled through the API")
	}
	if !settings.DNSMasqTakeoverEnabled {
		t.Fatal("partial general settings update disabled dnsmasq takeover")
	}
	if err := app.StartCoreIfConfigured(); err != nil {
		t.Fatalf("disabled core auto-start returned error: %v", err)
	}
}

func TestGeneralSettingsAPIPingBypassRoundTrip(t *testing.T) {
	app := testApplication(t)
	defer app.Close()
	for _, enabled := range []string{"true", "false"} {
		putRecorder := httptest.NewRecorder()
		app.Handler().ServeHTTP(putRecorder, httptest.NewRequest(http.MethodPut, "/api/v1/settings/general", strings.NewReader(`{"real_ip_ping_bypass_enabled":`+enabled+`}`)))
		if putRecorder.Code != http.StatusOK {
			t.Fatalf("Ping bypass update failed: %d %s", putRecorder.Code, putRecorder.Body.String())
		}
		getRecorder := httptest.NewRecorder()
		app.Handler().ServeHTTP(getRecorder, httptest.NewRequest(http.MethodGet, "/api/v1/settings/general", nil))
		if getRecorder.Code != http.StatusOK || !strings.Contains(getRecorder.Body.String(), `"real_ip_ping_bypass_enabled":`+enabled) {
			t.Fatalf("Ping bypass state not returned: %d %s", getRecorder.Code, getRecorder.Body.String())
		}
		settings, err := app.store.GetGeneralSettings()
		if err != nil || !settings.AutoStartCore || !settings.DNSMasqTakeoverEnabled {
			t.Fatalf("Ping update changed unrelated settings: %+v, err=%v", settings, err)
		}
	}
}

func TestAccessTokenRedactingWriter(t *testing.T) {
	var output bytes.Buffer
	writer := accessTokenRedactingWriter{Writer: &output}
	input := []byte("GET /?access_token=secret-value HTTP/1.1\n")
	if written, err := writer.Write(input); err != nil || written != len(input) {
		t.Fatalf("Write() = %d, %v", written, err)
	}
	if got := output.String(); strings.Contains(got, "secret-value") || !strings.Contains(got, "access_token=[REDACTED]") {
		t.Fatalf("access log was not redacted: %q", got)
	}
}

func TestGinAccessLogRedactsQueryToken(t *testing.T) {
	for _, requestPath := range []string{
		"/?access_token=secret-value",
		"/?access%5Ftoken=secret-value",
		"/?%61%63%63%65%73%73%5f%74%6f%6b%65%6e=secret-value",
	} {
		t.Run(requestPath, func(t *testing.T) {
			gin.SetMode(gin.TestMode)
			var output bytes.Buffer
			router := gin.New()
			router.Use(gin.LoggerWithWriter(accessTokenRedactingWriter{Writer: &output}))
			router.GET("/", func(c *gin.Context) { c.Status(http.StatusNoContent) })

			recorder := httptest.NewRecorder()
			router.ServeHTTP(recorder, httptest.NewRequest(http.MethodGet, requestPath, nil))
			if got := output.String(); strings.Contains(got, "secret-value") || !strings.Contains(got, "[REDACTED]") {
				t.Fatalf("Gin access log was not redacted: %q", got)
			}
		})
	}
}
