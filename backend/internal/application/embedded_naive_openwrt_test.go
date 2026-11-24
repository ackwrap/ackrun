//go:build linux && cgo && with_musl && with_naive_outbound

package application

import (
	"bytes"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/json"
	"encoding/pem"
	"fmt"
	"io"
	"math/big"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"path/filepath"
	"strconv"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/paths"
	"github.com/ackwrap/ackrun/internal/service"
)

func TestEmbeddedNaiveOpenWrt(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("ACKWRAP_DATA_DIR", dir)
	t.Setenv("ACKWRAP_BINARY_DIR", filepath.Join(dir, "empty-bin"))
	assertListenerReleased(t, "127.0.0.1:9097")
	mixed, clash := reserveEmbeddedTestPort(t), reserveEmbeddedTestPort(t)
	app, err := New(Options{Paths: paths.Default()})
	checkNaiveFixture(t, err)
	t.Cleanup(func() { checkNaiveFixture(t, app.Close()) })
	checkNaiveFixture(t, app.store.SetProxyMode("global"))
	checkNaiveFixture(t, app.store.SetNTPSettings(&model.NTPSettings{Enabled: false}))
	checkNaiveFixture(t, app.store.SetDNSGlobalSettings(&model.DNSGlobalSettings{Enabled: false}))
	checkNaiveFixture(t, app.store.SetExperimentalSettings(&model.ExperimentalSettings{
		ClashAPIEnabled: true, ClashAPIPort: strconv.Itoa(clash.Addr().(*net.TCPAddr).Port),
	}))

	peerPort, root, rejected := startEmbeddedNaivePeer(t)
	var hits atomic.Int32
	const payload = "forwarded by embedded NaiveProxy"
	// The node's 127.0.0.1 is in the generated direct-bypass rules. Use a
	// different loopback address for the destination so the selector is used.
	origin, err := net.Listen("tcp4", "127.0.0.2:0")
	checkNaiveFixture(t, err)
	t.Cleanup(func() { _ = origin.Close() })
	server := &http.Server{Handler: http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		hits.Add(1)
		_, _ = io.WriteString(w, payload)
	})}
	t.Cleanup(func() { _ = server.Close() })
	go func() { _ = server.Serve(origin) }()

	const fixture = `{"type":"naive","tag":%q,"server":"127.0.0.1","server_port":%d,
		"username":"fixture","password":%q,
		"tls":{"enabled":true,"server_name":"naive.example.test","certificate":[%q]}}`
	good := fmt.Sprintf(fixture, "naive-good", peerPort, "fixture-only", root)
	bad := fmt.Sprintf(fixture, "naive-bad", peerPort, "wrong-password", root)
	_, err = service.NewNodeService(app.store).Import(model.NodeImportRequest{
		Content: fmt.Sprintf(`{"outbounds":[%s,%s]}`, good, bad),
	})
	checkNaiveFixture(t, err)
	nodes, err := app.store.ListEnabledNodes()
	checkNaiveFixture(t, err)
	uids := make(map[string]string)
	for _, node := range nodes {
		uids[node.Name] = node.UID
	}
	if uids["naive-good"] == "" || uids["naive-bad"] == "" {
		t.Fatal("both NaiveProxy nodes must be imported and enabled")
	}
	selector := &model.ProxyCollection{
		Type: "selector", SourceType: "manual", Enabled: true,
		NodeUIDs: fmt.Sprintf("[%q]", uids["naive-good"]), ReferencedGroupIDs: "[]",
	}
	_, err = app.store.CreateRouteRuleWithCollection(&model.RouteRuleRequest{
		Name: "Fixture proxy", Enabled: true, RuleType: "ip_cidr", Values: []string{"127.0.0.2/32"}, Outbound: "proxy",
	}, selector)
	checkNaiveFixture(t, err)

	post := func(path string, body any) []byte {
		t.Helper()
		data, err := json.Marshal(body)
		checkNaiveFixture(t, err)
		req := httptest.NewRequest(http.MethodPost, "/api/v1"+path, bytes.NewReader(data))
		req.Header.Set("Content-Type", "application/json")
		rec := httptest.NewRecorder()
		app.Handler().ServeHTTP(rec, req)
		if rec.Code != http.StatusOK {
			var response model.ErrorResponse
			_ = json.Unmarshal(rec.Body.Bytes(), &response)
			t.Fatalf("POST %s: HTTP %d, %s", path, rec.Code, response.Error.Message)
		}
		return rec.Body.Bytes()
	}
	generate := func(mode string) {
		t.Helper()
		checkNaiveFixture(t, app.store.SetInboundMode(mode))
		body := post("/config/generate", model.ConfigGenerateRequest{
			DefaultOutbound: "proxy", InboundListen: "127.0.0.1", InboundPort: mixed.Addr().(*net.TCPAddr).Port,
		})
		var config model.ConfigGenerateResponse
		checkNaiveFixture(t, json.Unmarshal(body, &config))
		if !config.Valid {
			t.Fatalf("%s NaiveProxy config did not validate: %s", mode, config.Error)
		}
	}
	for _, mode := range []string{"tun", "tun_mixed", "mixed"} {
		generate(mode) // In particular: don't open TUN during validation.
	}
	apply := model.ConfigApplyRequest{FileName: "naive-fixture.json"}
	post("/config/apply", apply)
	checkNaiveFixture(t, mixed.Close())
	checkNaiveFixture(t, clash.Close())
	post("/core/start", nil)

	proxy := &url.URL{Scheme: "http", Host: mixed.Addr().String()}
	client := &http.Client{
		Transport: &http.Transport{Proxy: http.ProxyURL(proxy), DisableKeepAlives: true},
		Timeout:   5 * time.Second,
	}
	endpoint := "http://" + origin.Addr().String()
	response, err := client.Get(endpoint)
	checkNaiveFixture(t, err)
	reply, err := io.ReadAll(response.Body)
	_ = response.Body.Close()
	checkNaiveFixture(t, err)
	if response.StatusCode != http.StatusOK || string(reply) != payload || hits.Load() != 1 {
		t.Fatalf("NaiveProxy loopback: HTTP %d, origin hits %d", response.StatusCode, hits.Load())
	}

	selector.NodeUIDs = fmt.Sprintf("[%q]", uids["naive-bad"])
	checkNaiveFixture(t, app.store.UpdateProxyCollection(selector.ID, selector))
	generate("mixed")
	post("/config/apply", apply)
	post("/core/reload-config", nil)
	response, err = client.Get(endpoint)
	if err == nil {
		_ = response.Body.Close()
		if response.StatusCode < http.StatusBadRequest {
			t.Fatalf("invalid NaiveProxy credentials returned HTTP %d", response.StatusCode)
		}
	}
	select {
	case <-rejected:
	case <-time.After(5 * time.Second):
		t.Fatalf("NaiveProxy peer did not reject credentials: %v", err)
	}
	if hits.Load() != 1 {
		t.Fatal("a failed NaiveProxy connection reached the origin")
	}
	post("/core/stop", nil)
	assertListenerReleased(t, mixed.Addr().String())
}

func startEmbeddedNaivePeer(t *testing.T) (port int, root string, rejected <-chan struct{}) {
	t.Helper()
	rootKey, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	checkNaiveFixture(t, err)
	serverKey, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	checkNaiveFixture(t, err)
	ca := &x509.Certificate{
		Subject:      pkix.Name{CommonName: "NaiveProxy fixture root"},
		SerialNumber: big.NewInt(1), NotBefore: time.Now().Add(-time.Hour), NotAfter: time.Now().Add(time.Hour),
		IsCA: true, BasicConstraintsValid: true, KeyUsage: x509.KeyUsageCertSign,
	}
	caDER, err := x509.CreateCertificate(rand.Reader, ca, ca, &rootKey.PublicKey, rootKey)
	checkNaiveFixture(t, err)
	leaf := &x509.Certificate{
		SerialNumber: big.NewInt(2), NotBefore: ca.NotBefore, NotAfter: ca.NotAfter,
		DNSNames: []string{"naive.example.test"}, ExtKeyUsage: []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
		KeyUsage: x509.KeyUsageDigitalSignature,
	}
	leafDER, err := x509.CreateCertificate(rand.Reader, leaf, ca, &serverKey.PublicKey, rootKey)
	checkNaiveFixture(t, err)
	keyDER, err := x509.MarshalPKCS8PrivateKey(serverKey)
	checkNaiveFixture(t, err)
	listener := reserveEmbeddedTestPort(t)
	port = listener.Addr().(*net.TCPAddr).Port
	checkNaiveFixture(t, listener.Close())
	config := fmt.Appendf(nil, `{
		"inbounds":[{"type":"naive","listen":"127.0.0.1","listen_port":%d,"network":"tcp",
			"users":[{"username":"fixture","password":"fixture-only"}],
			"tls":{"enabled":true,"alpn":["h2"],"certificate":[%q],"key":[%q]}}],
		"outbounds":[{"type":"direct","tag":"direct"}],"route":{"final":"direct"}
	}`, port, pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: leafDER}),
		pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: keyDER}))
	authFailure := make(chan struct{}, 1)
	peer, err := service.NewEmbeddedCore().New(t.Context(), config, func(_, line string) {
		if strings.Contains(line, "authorization failed") {
			select {
			case authFailure <- struct{}{}:
			default:
			}
		}
	})
	checkNaiveFixture(t, err)
	t.Cleanup(func() { checkNaiveFixture(t, peer.Close()) })
	checkNaiveFixture(t, peer.Start())
	return port, string(pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: caDER})), authFailure
}

func checkNaiveFixture(t *testing.T, err error) {
	t.Helper()
	if err != nil {
		t.Fatal(err)
	}
}
