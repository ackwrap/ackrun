package application

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"slices"
	"strings"
	"testing"

	"github.com/ackwrap/ackrun/internal/i18n"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/paths"
)

func TestAPILanguageSetting(t *testing.T) {
	app := testApplication(t)
	defer app.Close()
	const endpoint = "/api/v1/settings/language"
	request := func(app *Application, method, path, body string, status int) *httptest.ResponseRecorder {
		t.Helper()
		req := httptest.NewRequest(method, path, strings.NewReader(body))
		req.Header.Set("Content-Type", "application/json")
		rec := httptest.NewRecorder()
		app.Handler().ServeHTTP(rec, req)
		if rec.Code != status {
			t.Fatalf("%s %s = %d, want %d: %s", method, path, rec.Code, status, rec.Body)
		}
		return rec
	}
	assertLanguage := func(rec *httptest.ResponseRecorder, want i18n.Language) {
		t.Helper()
		var settings model.LanguageSettings
		if err := json.Unmarshal(rec.Body.Bytes(), &settings); err != nil {
			t.Fatal(err)
		}
		if settings.Language != want || !slices.Equal(settings.SupportedLanguages, []i18n.Language{"zh", "en"}) {
			t.Fatalf("language settings = %+v, want selected language %s with zh and en available", settings, want)
		}
		if rec.Header().Get("Cache-Control") != "no-store" {
			t.Fatal("language setting response must not be cached")
		}
	}
	assertError := func(rec *httptest.ResponseRecorder, language i18n.Language, code, message string) {
		t.Helper()
		var response model.ErrorResponse
		if err := json.Unmarshal(rec.Body.Bytes(), &response); err != nil {
			t.Fatal(err)
		}
		if response.Error.Code != code || response.Error.Message != message || rec.Header().Get("Content-Language") != string(language) {
			t.Fatalf("language, code, message = %q, %q, %q", rec.Header().Get("Content-Language"), response.Error.Code, response.Error.Message)
		}
	}
	assertAction := func(language i18n.Language, message string) {
		t.Helper()
		rec := request(app, http.MethodDelete, "/api/v1/logs/core", "", http.StatusOK)
		var response model.ActionResponse
		if err := json.Unmarshal(rec.Body.Bytes(), &response); err != nil {
			t.Fatal(err)
		}
		if !response.Success || response.Message != message || rec.Header().Get("Content-Language") != string(language) {
			t.Fatalf("language and action = %q, %+v", rec.Header().Get("Content-Language"), response)
		}
	}
	assertNetworkStatus := func(language i18n.Language, message string) {
		t.Helper()
		rec := request(app, http.MethodGet, "/api/v1/runtime/network", "", http.StatusOK)
		var status model.RuntimeNetworkStatus
		if err := json.Unmarshal(rec.Body.Bytes(), &status); err != nil {
			t.Fatal(err)
		}
		if status.TUN.Status != "unknown" || status.TUN.Message != message ||
			status.DNSMasq.Status != "unknown" || status.DNSMasq.Message != message ||
			rec.Header().Get("Content-Language") != string(language) {
			t.Fatalf("language and network status = %q, %+v", rec.Header().Get("Content-Language"), status)
		}
	}

	assertLanguage(request(app, http.MethodGet, endpoint, "", http.StatusOK), i18n.Chinese)
	assertAction(i18n.Chinese, "已清除核心日志")
	assertNetworkStatus(i18n.Chinese, "核心未就绪")
	assertError(request(app, http.MethodGet, "/api/v1/missing", "", http.StatusNotFound), i18n.Chinese, "NOT_FOUND", "接口不存在")

	assertLanguage(request(app, http.MethodPut, endpoint, `{"language":"en"}`, http.StatusOK), i18n.English)
	assertAction(i18n.English, "Core logs cleared")
	assertNetworkStatus(i18n.English, "The core is not ready")
	assertError(request(app, http.MethodPut, "/api/v1/settings/inbound-mode", `{"mode":"unsupported"}`, http.StatusBadRequest), i18n.English, "INVALID_MODE", "The mode must be tun, mixed, or tun_mixed")
	assertError(request(app, http.MethodPut, endpoint, `{"language":"fr"}`, http.StatusBadRequest), i18n.English, "LANGUAGE_INVALID", "Choose zh (Chinese) or en (English)")
	assertError(request(app, http.MethodPut, endpoint, `{"language":`, http.StatusBadRequest), i18n.English, "INVALID_REQUEST", "Invalid request")

	invalid := request(app, http.MethodPut, "/api/v1/settings/update", `{"acceleration":5}`, http.StatusBadRequest)
	assertError(invalid, i18n.English, "SETTINGS_INVALID", "Invalid settings")
	var response model.ErrorResponse
	if err := json.Unmarshal(invalid.Body.Bytes(), &response); err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(response.Error.Diagnostic, "acceleration") {
		t.Fatalf("validation response lost the original cause: %+v", response)
	}

	assertLanguage(request(app, http.MethodPut, endpoint, `{"language":"zh"}`, http.StatusOK), i18n.Chinese)
	assertAction(i18n.Chinese, "已清除核心日志")
	assertLanguage(request(app, http.MethodPut, endpoint, `{"language":"en"}`, http.StatusOK), i18n.English)
	assertLanguage(request(app, http.MethodGet, endpoint, "", http.StatusOK), i18n.English)

	if err := app.Close(); err != nil {
		t.Fatal(err)
	}
	reopened, err := New(Options{Paths: paths.Default(), APIToken: "test-language-token"})
	if err != nil {
		t.Fatal(err)
	}
	defer reopened.Close()
	assertError(request(reopened, http.MethodPut, endpoint, `{"language":"zh"}`, http.StatusUnauthorized), i18n.English, "UNAUTHORIZED", "A valid API token is required")
	req := httptest.NewRequest(http.MethodGet, endpoint, nil)
	req.Header.Set("Authorization", "Bearer test-language-token")
	rec := httptest.NewRecorder()
	reopened.Handler().ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("authenticated GET %s = %d: %s", endpoint, rec.Code, rec.Body)
	}
	assertLanguage(rec, i18n.English)
}
