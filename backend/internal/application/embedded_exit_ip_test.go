package application

import (
	"bufio"
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"encoding/json"
	"errors"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/service"
	"github.com/sagernet/sing-box/adapter"
	singservice "github.com/sagernet/sing/service"
)

func TestEmbeddedExitIPLeavesRunningSelectorAndClashAPIAlone(t *testing.T) {
	f := newEmbeddedBridgeFixture(t)
	const clashSecret = "embedded-bridge-fixture-clash"
	proxy := newSyntheticExitIPProxy(t)
	node := f.node(proxy.Listener.Addr().(*net.TCPAddr).Port)
	// The loaded config may still have the old tag after a database rename.
	tag := "Loaded name-" + node.UID
	clash := reserveEmbeddedTestPort(t)
	clashAddr := clash.Addr().String()
	if err := f.app.store.SetExperimentalSettings(&model.ExperimentalSettings{
		ClashAPIEnabled: true, ClashAPIPort: strconv.Itoa(clash.Addr().(*net.TCPAddr).Port), ClashAPISecret: clashSecret,
	}); err != nil {
		t.Fatal(err)
	}
	f.config(map[string]any{
		"experimental": map[string]any{"clash_api": map[string]any{
			"external_controller": clashAddr, "secret": clashSecret,
		}},
		"outbounds": []map[string]any{
			{"type": "block", "tag": "reject"},
			{"type": "http", "tag": tag, "server": node.Server, "server_port": node.ServerPort},
			{"type": "selector", "tag": "choice", "outbounds": []string{"reject", tag}, "default": "reject"},
		},
		"route": map[string]any{"final": "choice"},
	})
	if err := clash.Close(); err != nil {
		t.Fatal(err)
	}
	f.api(http.MethodPost, "/core/start", nil, bridgeAdminToken, http.StatusOK)

	nodeEndpoint := "/nodes/" + node.UID + "/exit-ip?geo_provider=disable-geoip"
	clashBase := "http://" + clashAddr + "/proxies/"
	clashExitIP := clashBase + url.PathEscape(tag) + "/exit-ip"
	f.api(http.MethodPost, nodeEndpoint, nil, clashSecret, http.StatusUnauthorized)
	f.core(http.MethodGet, clashExitIP+"?ip_version=4", bridgeAdminToken, http.StatusUnauthorized)
	f.core(http.MethodGet, clashExitIP+"?ip_version=4&url=unexpected", clashSecret, http.StatusBadRequest)
	if proxy.probes[0].Load() != 0 || proxy.probes[1].Load() != 0 {
		t.Fatal("rejected requests still contacted the probe target")
	}
	var failure struct {
		Error struct {
			Code    string                       `json:"code"`
			Details model.NodeExitIPErrorDetails `json:"details"`
		} `json:"error"`
	}
	body := f.api(http.MethodPost, nodeEndpoint, nil, bridgeAdminToken, http.StatusBadGateway)
	want := model.NodeExitIPErrorDetails{
		Stage: "outbound_connect", Reason: "tls_certificate", CoreStatus: http.StatusBadGateway,
	}
	if err := json.Unmarshal(body, &failure); err != nil || failure.Error.Code != "NODE_EXIT_IP_FAILED" || failure.Error.Details != want {
		t.Fatalf("exit IP failure lost its stage and status: %+v, %v", failure.Error, err)
	}
	var ipv6Failure model.NodeExitIPErrorDetails
	body = f.core(http.MethodGet, clashExitIP+"?ip_version=6", clashSecret, http.StatusBadGateway)
	if err := json.Unmarshal(body, &ipv6Failure); err != nil || ipv6Failure.Stage != want.Stage || ipv6Failure.Reason != want.Reason {
		t.Fatalf("Clash IPv6 probe lost its error stage: %+v, %v", ipv6Failure, err)
	}
	var selector struct {
		Now string `json:"now"`
	}
	body = f.core(http.MethodGet, clashBase+"choice", clashSecret, http.StatusOK)
	if err := json.Unmarshal(body, &selector); err != nil || selector.Now != "reject" {
		t.Fatalf("probing mutated the selector: %+v, %v", selector, err)
	}
	if ipv4, ipv6 := proxy.probes[0].Load(), proxy.probes[1].Load(); ipv4 != 1 || ipv6 != 1 {
		t.Fatalf("synthetic probes: IPv4 = %d, IPv6 = %d, want one of each", ipv4, ipv6)
	}
}

func TestEmbeddedExitIPWithDisabledNodeAndStoppedCore(t *testing.T) {
	f := newEmbeddedBridgeFixture(t)
	proxy := newSyntheticExitIPProxy(t)
	node := f.node(proxy.Listener.Addr().(*net.TCPAddr).Port)
	if err := f.app.store.SetNodeEnabled(node.UID, false); err != nil {
		t.Fatal(err)
	}
	node.Enabled = false
	var clashRequests atomic.Int32
	trap := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		clashRequests.Add(1)
		w.WriteHeader(http.StatusForbidden)
	}))
	t.Cleanup(trap.Close)
	if err := f.app.store.SetExperimentalSettings(&model.ExperimentalSettings{
		ClashAPIEnabled: true, ClashAPIPort: strconv.Itoa(trap.Listener.Addr().(*net.TCPAddr).Port),
	}); err != nil {
		t.Fatal(err)
	}
	// Give only this test request trust for the synthetic upstream, without
	// changing the system trust store or the TLS policy of external Clash.
	ctx := singservice.ContextWith[adapter.CertificateStore](t.Context(), fixtureExitIPRoots{pool: proxy.pool})
	endpoint := "/nodes/" + node.UID + "/exit-ip?geo_provider=disable-geoip"
	body := f.apiWithContext(ctx, http.MethodPost, endpoint, nil, bridgeAdminToken, http.StatusOK)
	var result model.NodeExitIPResponse
	if err := json.Unmarshal(body, &result); err != nil || result.UID != node.UID || result.ExitIP != "203.0.113.42" || result.Matched {
		t.Fatalf("unexpected exit IP result: %+v, %v", result, err)
	}
	proxy.expectResponseClosed(t)
	ip, err := f.app.singbox.ProbeNodeExitIP(ctx, node, true)
	if err != nil || ip.String() != "2001:db8::42" {
		t.Fatalf("IPv6 exit IP = %v, error = %v", ip, err)
	}
	proxy.expectResponseClosed(t)

	proxy.status.Store(http.StatusServiceUnavailable)
	_, err = f.app.singbox.ProbeNodeExitIP(ctx, node, false)
	details := service.ExitIPFailureDetails(err)
	if details == nil || details.Stage != "http_status" || details.Reason != "upstream_http_status" ||
		details.CoreStatus != http.StatusBadGateway || details.UpstreamStatus != http.StatusServiceUnavailable {
		t.Fatalf("unexpected probe failure: %+v, %v", details, err)
	}
	proxy.expectResponseClosed(t)

	f.config(map[string]any{
		"outbounds": []map[string]any{{"type": "block", "tag": "reject"}},
		"route":     map[string]any{"final": "reject"},
	})
	f.api(http.MethodPost, "/core/start", nil, bridgeAdminToken, http.StatusOK)
	proxy.hold.Store(true)
	probeCtx, cancel := context.WithCancel(ctx)
	defer cancel()
	pending := make(chan error, 1)
	go func() {
		_, err := f.app.singbox.ProbeNodeExitIP(probeCtx, node, false)
		pending <- err
	}()
	select {
	case <-proxy.dialStarted:
	case <-time.After(3 * time.Second):
		t.Fatal("probe did not reach its CONNECT handshake")
	}
	f.api(http.MethodPost, "/core/stop", nil, bridgeAdminToken, http.StatusOK)
	select {
	case err := <-pending:
		t.Fatalf("stopping the managed core affected the isolated probe: %v", err)
	case <-time.After(50 * time.Millisecond):
	}
	cancel()
	select {
	case err := <-pending:
		if !errors.Is(err, context.Canceled) {
			t.Fatalf("canceled probe returned %v", err)
		}
	case <-time.After(3 * time.Second):
		t.Fatal("exit IP probe did not return after cancellation")
	}
	select {
	case <-proxy.dialClosed:
	case <-time.After(3 * time.Second):
		t.Fatal("cancellation did not close the pending CONNECT socket")
	}
	if got := clashRequests.Load(); got != 0 {
		t.Fatalf("exit IP triggered %d Clash HTTP requests", got)
	}
}

type fixtureExitIPRoots struct {
	adapter.CertificateStore
	pool *x509.CertPool
}

func (r fixtureExitIPRoots) Pool() *x509.CertPool { return r.pool }

type syntheticExitIPProxy struct {
	*httptest.Server
	pool           *x509.CertPool
	probes         [2]atomic.Int32
	status         atomic.Int32
	hold           atomic.Bool
	dialStarted    chan struct{}
	dialClosed     chan struct{}
	responseClosed chan struct{}
}

func (p *syntheticExitIPProxy) expectResponseClosed(t *testing.T) {
	t.Helper()
	select {
	case <-p.responseClosed:
	case <-time.After(3 * time.Second):
		t.Fatal("exit IP probe left a connection open after receiving the response")
	}
}

// Terminate the fixed probe's CONNECT tunnel locally. No traffic goes to
// the public probe addresses, and TLS succeeds only with the test roots.
func newSyntheticExitIPProxy(t *testing.T) *syntheticExitIPProxy {
	t.Helper()
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	const ipv4, ipv6 = "1.1.1.1", "2606:4700:4700::1111"
	certificate := &x509.Certificate{
		NotBefore:   time.Now().Add(-time.Hour),
		NotAfter:    time.Now().Add(time.Hour),
		IPAddresses: []net.IP{net.ParseIP(ipv4), net.ParseIP(ipv6)},
		ExtKeyUsage: []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
	}
	der, err := x509.CreateCertificate(rand.Reader, certificate, certificate, &key.PublicKey, key)
	if err != nil {
		t.Fatal(err)
	}
	leaf, err := x509.ParseCertificate(der)
	if err != nil {
		t.Fatal(err)
	}
	tlsConfig := &tls.Config{Certificates: []tls.Certificate{{Certificate: [][]byte{der}, PrivateKey: key}}}
	proxy := &syntheticExitIPProxy{
		pool: x509.NewCertPool(), dialStarted: make(chan struct{}, 1), dialClosed: make(chan struct{}, 1),
		responseClosed: make(chan struct{}, 1),
	}
	proxy.pool.AddCert(leaf)
	proxy.status.Store(http.StatusOK)
	var requests sync.WaitGroup
	proxy.Server = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		requests.Add(1)
		defer requests.Done()
		family := -1
		switch r.Host {
		case net.JoinHostPort(ipv4, "443"):
			family = 0
		case net.JoinHostPort(ipv6, "443"):
			family = 1
		}
		if r.Method != http.MethodConnect || family < 0 {
			t.Errorf("unexpected exit IP CONNECT destination: %s %s", r.Method, r.Host)
			w.WriteHeader(http.StatusForbidden)
			return
		}
		conn, rw, err := http.NewResponseController(w).Hijack()
		if err != nil {
			t.Error(err)
			return
		}
		defer conn.Close()
		if err := conn.SetDeadline(time.Now().Add(5 * time.Second)); err != nil {
			t.Error(err)
			return
		}
		proxy.probes[family].Add(1)
		if proxy.hold.Load() {
			proxy.dialStarted <- struct{}{}
			if _, err := rw.ReadByte(); !errors.Is(err, io.EOF) && !errors.Is(err, net.ErrClosed) {
				t.Errorf("CONNECT socket did not close cleanly: %v", err)
			}
			proxy.dialClosed <- struct{}{}
			return
		}
		if _, err := rw.WriteString("HTTP/1.1 200 Connection Established\r\n\r\n"); err != nil {
			t.Error(err)
			return
		}
		if err := rw.Flush(); err != nil {
			t.Error(err)
			return
		}
		tunnel := tls.Server(conn, tlsConfig)
		if err := tunnel.Handshake(); err != nil {
			// The default-trust test intentionally rejects this certificate.
			return
		}
		req, err := http.ReadRequest(bufio.NewReader(tunnel))
		if err != nil {
			t.Error(err)
			return
		}
		if req.Method != http.MethodGet || req.URL.Path != "/cdn-cgi/trace" {
			t.Errorf("unexpected exit IP probe: %s %s", req.Method, req.URL.Path)
			return
		}
		content := [...]string{"ip=203.0.113.42\n", "ip=2001:db8::42\n"}[family]
		resp := &http.Response{
			StatusCode: int(proxy.status.Load()), ProtoMajor: 1, ProtoMinor: 1,
			Body: io.NopCloser(strings.NewReader(content)), ContentLength: int64(len(content)),
		}
		if err := resp.Write(tunnel); err != nil {
			t.Error(err)
			return
		}
		var next [1]byte
		if _, err := tunnel.Read(next[:]); !errors.Is(err, io.EOF) && !errors.Is(err, net.ErrClosed) {
			t.Errorf("probe response connection did not close cleanly: %v", err)
		}
		proxy.responseClosed <- struct{}{}
	}))
	t.Cleanup(func() {
		proxy.Server.Close()
		requests.Wait()
	})
	return proxy
}
