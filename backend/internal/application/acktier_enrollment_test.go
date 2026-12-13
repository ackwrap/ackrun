//go:build linux || windows || darwin || android || ios

package application

import (
	"crypto/ed25519"
	"encoding/hex"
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
	trustPath := paths.Default().AckTierOwnerTrustPath()
	if err := os.WriteFile(statePath, []byte(`{"fixture":"local enrollment"}`), 0600); err != nil {
		t.Fatal(err)
	}
	call := func(method, path, body string, want int) *httptest.ResponseRecorder {
		t.Helper()
		req := httptest.NewRequest(method, "http://127.0.0.1/api/v1/acktier/"+path, strings.NewReader(body))
		req.RemoteAddr = "127.0.0.1:12345"
		req.Header.Set("Content-Type", "application/json")
		recorder := httptest.NewRecorder()
		app.Handler().ServeHTTP(recorder, req)
		if recorder.Code != want {
			t.Fatalf("%s %s: got %d, want %d: %s", method, path, recorder.Code, want, recorder.Body.String())
		}
		return recorder
	}

	// Defaults check: UPnP & LAN discovery default to true, relay_mode to off.
	initialRec := call(http.MethodGet, "preferences", "", http.StatusOK)
	var initial acktier.Preferences
	if err := json.Unmarshal(initialRec.Body.Bytes(), &initial); err != nil {
		t.Fatal(err)
	}
	if !initial.UPnPEnabled() || !initial.LANDiscoveryEnabled() || initial.EffectiveRelayMode() != "off" || initial.OwnerTrustConfigured {
		t.Fatalf("unexpected default preferences: %+v", initial)
	}

	call(http.MethodPut, "preferences", `{"server_url":"http://mesh.example.invalid","hostname":"fixture","udp_listen":"127.0.0.1:12345","allow_insecure_http":true,"enable_upnp":false,"relay_mode":"auto","relay_max_mbps":150}`, http.StatusOK)
	call(http.MethodPut, "transport-listeners", `{"hy2":"127.0.0.1:12346"}`, http.StatusBadRequest)
	call(http.MethodPut, "transport-listeners", `{"udp":"","hy2":"127.0.0.1:65536","anytls":"","tcp":""}`, http.StatusBadRequest)
	call(http.MethodPut, "transport-listeners", `{"udp":"","hy2":"127.0.0.1:12346","anytls":"","tcp":""}`, http.StatusOK)
	call(http.MethodPut, "preferences", `{"server_url":"http://mesh.example.invalid","hostname":"changed"}`, http.StatusOK)

	// Save trust & verify invalid trust rejected.
	call(http.MethodPut, "trust", `{"content":"{\"publicKey\":\"bad\",\"minimumVersion\":0}"}`, http.StatusBadRequest)
	pub, _, err := ed25519.GenerateKey(nil)
	if err != nil {
		t.Fatal(err)
	}
	trustBody, _ := json.Marshal(map[string]any{"content": `{"publicKey":"` + hex.EncodeToString(pub) + `","minimumVersion":1}`})
	call(http.MethodPut, "trust", string(trustBody), http.StatusOK)

	configuredRec := call(http.MethodGet, "preferences", "", http.StatusOK)
	var configured acktier.Preferences
	if err := json.Unmarshal(configuredRec.Body.Bytes(), &configured); err != nil {
		t.Fatal(err)
	}
	if !configured.OwnerTrustConfigured || configured.UPnPEnabled() || !configured.LANDiscoveryEnabled() ||
		configured.RelayMode != "auto" || configured.RelayMaxMbps != 150 || !configured.AllowInsecureHTTP {
		t.Fatalf("expected preserved advanced preferences and configured trust, got: %+v", configured)
	}

	// Peer transport validation & unauthorized guard when stopped.
	call(http.MethodPut, "peer-transport", `{"peer":"fixture-key","protocol":"invalid"}`, http.StatusBadRequest)
	call(http.MethodPut, "peer-transport", `{"peer":"fixture-key","protocol":"hy2"}`, http.StatusConflict)
	call(http.MethodPut, "peer-transport", `{"peer":"fixture-key","protocol":"auto"}`, http.StatusConflict)
	peer, relay := strings.Repeat("1", 64), strings.Repeat("2", 64)
	call(http.MethodPut, "peer-relay", `{"peer":"`+peer+`","peerRelay":"`+peer+`"}`, http.StatusBadRequest)
	call(http.MethodPut, "peer-relay", `{"peer":"`+peer+`","peerRelay":"`+relay+`"}`, http.StatusConflict)
	call(http.MethodPut, "peer-relay", `{"peer":"`+peer+`","peerRelay":"auto"}`, http.StatusConflict)
	hops := `[{"peer":"` + relay + `","protocol":"udp"},{"peer":"` + peer + `","protocol":"tcp"}]`
	call(http.MethodPut, "peer-relay", `{"peer":"`+peer+`","peerRelay":"`+relay+`","hops":`+hops+`}`, http.StatusConflict)
	call(http.MethodPut, "peer-relay", `{"peer":"`+peer+`","peerRelay":"auto","hops":`+hops+`}`, http.StatusBadRequest)
	mismatchedHops := `[{"peer":"` + peer + `","protocol":"udp"}]`
	call(http.MethodPut, "peer-relay", `{"peer":"`+peer+`","peerRelay":"`+relay+`","hops":`+mismatchedHops+`}`, http.StatusBadRequest)

	call(http.MethodDelete, "enrollment", `{"confirm":false}`, http.StatusBadRequest)
	if _, err := os.Stat(statePath); err != nil {
		t.Fatalf("unconfirmed delete changed node state: %v", err)
	}
	for range 2 {
		call(http.MethodDelete, "enrollment", `{"confirm":true}`, http.StatusOK)
	}
	for _, removed := range []string{statePath, trustPath} {
		if _, err := os.Stat(removed); !errors.Is(err, os.ErrNotExist) {
			t.Fatalf("local state remains (%s): %v", removed, err)
		}
	}
	call(http.MethodPost, "restart", "", http.StatusBadRequest)

	recorder := call(http.MethodGet, "preferences", "", http.StatusOK)
	var got acktier.Preferences
	if err := json.Unmarshal(recorder.Body.Bytes(), &got); err != nil {
		t.Fatal(err)
	}
	listeners := got.Listeners()
	if got.ServerURL != "" || got.Hostname != "" || got.UDPListen != "127.0.0.1:12345" ||
		got.OwnerTrustConfigured || got.RelayMode != "auto" || got.RelayMaxMbps != 150 ||
		listeners.HY2 != "127.0.0.1:12346" || listeners.UDP != "" || listeners.TCP != "" || listeners.AnyTLS != "" {
		t.Fatalf("unexpected remaining preferences: %+v", got)
	}
}
