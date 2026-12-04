//go:build linux || windows || darwin

package application

import (
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"testing"

	"github.com/ackwrap/ackrun/internal/acktier"
	"github.com/ackwrap/ackrun/internal/paths"
)

func TestAckTierEnrollmentDeletionPreservesTransportPreferences(t *testing.T) {
	app := testApplication(t)
	defer app.Close()
	statePath := paths.Default().AckTierStatePath()
	if err := os.WriteFile(statePath, []byte(`{"fixture":"local enrollment"}`), 0600); err != nil {
		t.Fatal(err)
	}
	call := func(method, path, body string, want int) *httptest.ResponseRecorder {
		t.Helper()
		req := httptest.NewRequest(method, "/api/v1/acktier/"+path, strings.NewReader(body))
		req.RemoteAddr = "127.0.0.1:12345"
		req.Header.Set("Content-Type", "application/json")
		recorder := httptest.NewRecorder()
		app.Handler().ServeHTTP(recorder, req)
		if recorder.Code != want {
			t.Fatalf("%s %s: got %d, want %d: %s", method, path, recorder.Code, want, recorder.Body.String())
		}
		return recorder
	}
	call(http.MethodPut, "preferences", `{"server_url":"https://mesh.example.invalid","hostname":"fixture","udp_listen":"127.0.0.1:12345"}`, http.StatusOK)
	call(http.MethodPut, "transport-listeners", `{"hy2":"127.0.0.1:12346"}`, http.StatusBadRequest)
	call(http.MethodPut, "transport-listeners", `{"udp":"","hy2":"127.0.0.1:65536","anytls":"","tcp":""}`, http.StatusBadRequest)
	call(http.MethodPut, "transport-listeners", `{"udp":"","hy2":"127.0.0.1:12346","anytls":"","tcp":""}`, http.StatusOK)
	call(http.MethodPut, "preferences", `{"server_url":"https://mesh.example.invalid","hostname":"changed"}`, http.StatusOK)
	call(http.MethodDelete, "enrollment", `{"confirm":false}`, http.StatusBadRequest)
	if _, err := os.Stat(statePath); err != nil {
		t.Fatalf("unconfirmed delete changed node state: %v", err)
	}
	for range 2 {
		call(http.MethodDelete, "enrollment", `{"confirm":true}`, http.StatusOK)
	}
	if _, err := os.Stat(statePath); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("local node state remains: %v", err)
	}
	recorder := call(http.MethodGet, "preferences", "", http.StatusOK)
	var got acktier.Preferences
	if err := json.Unmarshal(recorder.Body.Bytes(), &got); err != nil {
		t.Fatal(err)
	}
	listeners := got.Listeners()
	if got.ServerURL != "" || got.Hostname != "" || got.UDPListen != "127.0.0.1:12345" ||
		listeners.HY2 != "127.0.0.1:12346" || listeners.UDP != "" || listeners.TCP != "" || listeners.AnyTLS != "" {
		t.Fatalf("unexpected remaining preferences: %+v", got)
	}
}
