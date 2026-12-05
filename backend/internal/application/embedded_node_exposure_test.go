package application

import (
	"crypto/x509"
	"encoding/json"
	"encoding/pem"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/ackwrap/ackrun/internal/model"
)

func TestEmbeddedNodeExposureSyncAndRollback(t *testing.T) {
	f := newEmbeddedBridgeFixture(t)
	const (
		content     = "only the requested outbound reaches this origin"
		entries     = "/advanced/node-exposures"
		exposureURL = "https://" + bridgeRuntimeAddr + "/api/v1/node-exposures"
	)
	origin := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		_, _ = io.WriteString(w, content)
	}))
	t.Cleanup(origin.Close)
	node := f.node(origin.Listener.Addr().(*net.TCPAddr).Port)

	// The real Runtime API is TLS-only. The previous (plaintext HTTP)
	// client could not start, synchronize, or mutate this instance.
	tlsFixture := httptest.NewTLSServer(http.NotFoundHandler())
	defer tlsFixture.Close()
	pair := tlsFixture.TLS.Certificates[0]
	key, err := x509.MarshalPKCS8PrivateKey(pair.PrivateKey)
	if err != nil {
		t.Fatal(err)
	}
	api := f.runtimeAPIConfig()
	api["tls"] = map[string]any{
		"enabled":     true,
		"certificate": string(pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: pair.Certificate[0]})),
		"key":         string(pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: key})),
	}
	f.client.Transport.(*http.Transport).TLSClientConfig = tlsFixture.Client().Transport.(*http.Transport).TLSClientConfig.Clone()
	f.config(map[string]any{
		"services": []map[string]any{api},
		"outbounds": []map[string]any{
			{"type": "block", "tag": "reject"},
			{"type": "direct", "tag": "Fixture-node-" + node.UID},
		},
		"route": map[string]any{"final": "reject"},
	})

	listener := reserveEmbeddedTestPort(t)
	address := listener.Addr().String()
	port := listener.Addr().(*net.TCPAddr).Port
	entry := model.NodeExposureRequest{
		Name: "Node exposure fixture", SubscriptionID: node.SubscriptionID, NodeUID: node.UID,
		InboundType: "mixed", Listen: "127.0.0.1", ListenPort: port, Enabled: true,
		Username: "fixture", Password: "test-only-password",
	}
	f.api(http.MethodPost, entries, entry, "", http.StatusUnauthorized)
	var saved model.NodeExposure
	body := f.api(http.MethodPost, entries, entry, bridgeAdminToken, http.StatusOK)
	if err := json.Unmarshal(body, &saved); err != nil || saved.ID == 0 || !saved.HasPassword || strings.Contains(string(body), entry.Password) {
		t.Fatalf("invalid or unredacted saved exposure: %v", err)
	}
	id := "/" + strconv.FormatInt(saved.ID, 10)
	// The entry is saved before start. A real bind failure during sync must
	// prevent readiness, close the partially started core and allow retry.
	body = f.api(http.MethodPost, "/core/start", nil, bridgeAdminToken, http.StatusInternalServerError)
	if !strings.Contains(string(body), "Could not synchronize the running core") || f.app.singbox.IsRunning() {
		t.Fatal("failed exposure sync did not roll back core startup")
	}
	assertListenerReleased(t, bridgeRuntimeAddr)
	if err := listener.Close(); err != nil {
		t.Fatal(err)
	}
	f.api(http.MethodPost, "/core/start", nil, bridgeAdminToken, http.StatusOK)

	f.core(http.MethodDelete, exposureURL+id, bridgeAdminToken, http.StatusUnauthorized)
	var active struct {
		Items []struct {
			ID string `json:"id"`
		} `json:"items"`
	}
	body = f.core(http.MethodGet, exposureURL, f.runtimeToken, http.StatusOK)
	if err := json.Unmarshal(body, &active); err != nil || len(active.Items) != 1 || active.Items[0].ID != id[1:] {
		t.Fatalf("runtime API did not list the synchronized exposure: %v", err)
	}

	assertForwarding := func(user *url.Userinfo, status int) {
		t.Helper()
		proxy := &url.URL{Scheme: "http", Host: address, User: user}
		client := &http.Client{
			Transport: &http.Transport{Proxy: http.ProxyURL(proxy), DisableKeepAlives: true},
			Timeout:   5 * time.Second,
		}
		req, err := http.NewRequestWithContext(t.Context(), http.MethodGet, origin.URL, nil)
		if err != nil {
			t.Fatal(err)
		}
		// Keep the connection open long enough to read a 407 instead of
		// racing the proxy's handshake-failure close on Windows.
		req.Header.Set("Proxy-Connection", "keep-alive")
		resp, err := client.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		defer resp.Body.Close()
		reply, err := io.ReadAll(resp.Body)
		if err != nil || resp.StatusCode != status || status == http.StatusOK && string(reply) != content {
			t.Fatalf("exposed listener returned %d, want %d (read error: %v)", resp.StatusCode, status, err)
		}
	}
	assertForwarding(nil, http.StatusProxyAuthRequired)
	credentials := url.UserPassword(entry.Username, entry.Password)
	assertForwarding(credentials, http.StatusOK)

	busy := reserveEmbeddedTestPort(t)
	replacement := entry
	replacement.ListenPort = busy.Addr().(*net.TCPAddr).Port
	replacement.Password = "unsaved-fixture-password"
	var failure model.ErrorResponse
	body = f.api(http.MethodPut, entries+id, replacement, bridgeAdminToken, http.StatusInternalServerError)
	if err := json.Unmarshal(body, &failure); err != nil || failure.Error.Code != "NODE_EXPOSURE_APPLY_FAILED" ||
		strings.Contains(string(body), replacement.Password) || strings.Contains(string(body), entry.Password) {
		t.Fatalf("invalid or unredacted exposure conflict: %v", err)
	}
	current, err := f.app.store.GetNodeExposure(saved.ID)
	if err != nil || current.ListenPort != port || current.Password != entry.Password {
		t.Fatalf("exposure database rollback failed: %v", err)
	}
	assertForwarding(credentials, http.StatusOK)
	f.api(http.MethodDelete, entries+id, nil, bridgeAdminToken, http.StatusOK)
	assertListenerReleased(t, address)
	f.core(http.MethodDelete, exposureURL+id, f.runtimeToken, http.StatusNotFound)

	// Creating on a running core updates the same controller immediately.
	body = f.api(http.MethodPost, entries, entry, bridgeAdminToken, http.StatusOK)
	if err := json.Unmarshal(body, &saved); err != nil || saved.ID == 0 {
		t.Fatalf("invalid live exposure: %v", err)
	}
	assertForwarding(credentials, http.StatusOK)
	f.api(http.MethodPost, "/core/stop", nil, bridgeAdminToken, http.StatusOK)
	assertListenerReleased(t, address)
}
