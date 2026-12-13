package service

import (
	"context"
	"crypto/tls"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"sync/atomic"
	"syscall"
	"testing"
	"time"

	"github.com/ackwrap/ackrun/internal/store"
)

func startLocalConnectProxy(t *testing.T, hits *atomic.Int32) int {
	t.Helper()
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodConnect {
			http.Error(w, "CONNECT required", http.StatusBadRequest)
			return
		}
		if hits != nil {
			hits.Add(1)
		}
		upstream, err := net.DialTimeout("tcp", r.Host, 2*time.Second)
		if err != nil {
			http.Error(w, err.Error(), http.StatusBadGateway)
			return
		}
		clientConn, rw, err := w.(http.Hijacker).Hijack()
		if err != nil {
			_ = upstream.Close()
			return
		}
		go func() {
			defer clientConn.Close()
			defer upstream.Close()
			if _, err := rw.WriteString("HTTP/1.1 200 Connection Established\r\n\r\n"); err != nil {
				return
			}
			if err := rw.Flush(); err != nil {
				return
			}
			done := make(chan struct{}, 2)
			go func() {
				_, _ = io.Copy(upstream, rw.Reader)
				if tc, ok := upstream.(*net.TCPConn); ok {
					_ = tc.CloseWrite()
				}
				done <- struct{}{}
			}()
			go func() {
				_, _ = io.Copy(clientConn, upstream)
				if tc, ok := clientConn.(*net.TCPConn); ok {
					_ = tc.CloseWrite()
				}
				done <- struct{}{}
			}()
			<-done
			<-done
		}()
	}))
	t.Cleanup(server.Close)
	return server.Listener.Addr().(*net.TCPAddr).Port
}

func TestNetworkCheckupDoesNotFallBackDuringShutdown(t *testing.T) {
	var requests atomic.Int32
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		requests.Add(1)
		w.WriteHeader(http.StatusNoContent)
	}))
	defer server.Close()
	sb := newEmbeddedServiceFixture(t, `{}`, NewEmbeddedCore())
	rt := &RuntimeService{singbox: sb}
	cfg := networkCheckupConfig{targets: []checkupTargetSpec{{URL: server.URL}}}
	resp, err := rt.runNetworkCheckup(t.Context(), cfg)
	if err != nil || resp.CoreRunning || resp.ProbePath != "direct" || requests.Load() != 1 {
		t.Fatalf("stopped core should allow a host check: %v", err)
	}
	sb.BeginShutdown()
	if _, err := rt.runNetworkCheckup(t.Context(), cfg); !errors.Is(err, ErrCoreNotReady) || requests.Load() != 1 {
		t.Fatalf("checkup used the host during shutdown: requests=%d, err=%v", requests.Load(), err)
	}
}

func TestNetworkCheckupCancelsWithRunningCore(t *testing.T) {
	entered, release := make(chan struct{}), make(chan struct{})
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		close(entered)
		select {
		case <-r.Context().Done():
		case <-release:
		}
	}))
	defer server.Close()
	defer close(release)
	sb := newEmbeddedServiceFixture(t, `{"outbounds":[{"type":"direct","tag":"direct"}]}`, NewEmbeddedCore())
	if _, err := sb.Start(); err != nil {
		t.Fatal(err)
	}
	defer sb.Shutdown()
	rt := &RuntimeService{singbox: sb}
	done := make(chan error, 1)
	go func() {
		_, err := rt.runNetworkCheckup(t.Context(), networkCheckupConfig{targets: []checkupTargetSpec{{URL: server.URL}}})
		done <- err
	}()
	select {
	case <-entered:
	case err := <-done:
		t.Fatalf("checkup finished before reaching target: %v", err)
	case <-time.After(3 * time.Second):
		t.Fatal("no checkup request")
	}
	if _, err := sb.Stop(); err != nil {
		t.Fatal(err)
	}
	select {
	case err := <-done:
		if !errors.Is(err, ErrCoreNotReady) {
			t.Fatalf("stale checkup returned %v", err)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("checkup outlived its core")
	}
}

func TestNetworkCheckupDNSObservation(t *testing.T) {
	for _, tt := range []struct {
		name, body, wantError string
		lookupErr             error
	}{
		{"failed lookups", `[]`, "dns_failed", errors.New("synthetic failure")},
		{"no observations", `[{"type":"ip","ip":"192.0.2.1"}]`, "dns_no_resolvers", nil},
		{"authority failure", `not json`, "dns_response_invalid", nil},
		{"observed despite negative answer", `[{"type":"dns","ip":"203.0.113.1","country":"US","asn":64500}]`, "", &net.DNSError{IsNotFound: true}},
	} {
		t.Run(tt.name, func(t *testing.T) {
			server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				if r.URL.Path == "/id" {
					_, _ = w.Write([]byte("session123456"))
					return
				}
				_, _ = w.Write([]byte(tt.body))
			}))
			defer server.Close()
			resp, err := (&RuntimeService{}).runNetworkCheckup(t.Context(), networkCheckupConfig{
				dnsLeakBaseURL: server.URL, dnsLeakSuffix: "test.invalid",
				dnsLookup: func(context.Context, string) error { return tt.lookupErr },
			})
			if err != nil || resp.DNSError != tt.wantError || (len(resp.Resolvers) == 1) != (tt.wantError == "") {
				t.Fatalf("DNS observation: %+v, err=%v", resp, err)
			}
		})
	}
}

func TestParseCFTrace(t *testing.T) {
	body := "fl=123f45\nh=1.1.1.1\nip=198.51.100.42\nts=1700000000\ncolo=NRT\nloc=jp\nwarp=off\nhttp=http/2\ntls=TLSv1.3\n"
	sample := parseCFTrace(body)
	if sample.IP != "198.51.100.42" || sample.Loc != "JP" || sample.Colo != "NRT" || sample.Warp != "off" || sample.HTTP != "http/2" || sample.TLS != "TLSv1.3" {
		t.Fatalf("unexpected trace parse result: %+v", sample)
	}
}

func TestParseDNSLeakResolvers(t *testing.T) {
	raw := `[
		{"ip":"1.1.1.1","country":"US","asn":"AS13335","org":"Cloudflare","type":"dns"},
		{"ip":"1.1.1.1","country":"US","asn":"AS13335","org":"Cloudflare","type":"dns"},
		{"ip":"192.168.1.1","country":"CN","org":"LAN","type":"dns"},
		{"ip":"8.8.8.8","country":"US","asn":"AS15169","org":"","type":"dns"},
		{"ip":"203.0.113.1","country":"JP","org":"Client","type":"ip"}
	]`
	got, err := parseDNSLeakResolvers([]byte(raw))
	if err != nil {
		t.Fatalf("parseDNSLeakResolvers failed: %v", err)
	}
	if len(got) != 2 || got[0].IP != "1.1.1.1" || got[0].Organization != "Cloudflare" || got[1].IP != "8.8.8.8" || got[1].Organization != "AS15169" {
		t.Fatalf("unexpected resolvers: %+v", got)
	}
}

func TestNetworkCheckupTruncatedResponse(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Length", "128")
		_, _ = w.Write([]byte("ip=203.0.113.10\n"))
	}))
	defer server.Close()
	for _, trace := range []bool{false, true} {
		got := probeCheckupTarget(t.Context(), server.Client(), checkupTargetSpec{URL: server.URL, CFTrace: trace})
		if got.State != "failed" || got.Stage != "response" || got.HTTPStatus != http.StatusOK || got.Error != "connection_closed" || got.ObservedIP != "" {
			t.Fatalf("truncated response misclassified, trace=%t: %+v", trace, got)
		}
	}
}

func TestRunNetworkCheckupStagedTargetsDNSLeakAndCoreEgress(t *testing.T) {
	traceServer := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte("ip=203.0.113.10\nloc=JP\ncolo=NRT\nwarp=off\nhttp=http/2\ntls=TLSv1.3\n"))
	}))
	defer traceServer.Close()

	okServer := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusNoContent)
	}))
	defer okServer.Close()

	blockedServer := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusForbidden)
	}))
	defer blockedServer.Close()

	failedServer := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusBadGateway)
	}))
	defer failedServer.Close()

	dnsAuthority := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch {
		case r.URL.Path == "/id":
			_, _ = w.Write([]byte("session123456"))
		case strings.HasPrefix(r.URL.Path, "/dnsleak/test/session123456"):
			_, _ = w.Write([]byte(`[{"ip":"1.1.1.1","country":"US","org":"Cloudflare","type":"dns"}]`))
		default:
			w.WriteHeader(http.StatusNotFound)
		}
	}))
	defer dnsAuthority.Close()

	// Closed loopback port to exercise connection-stage failure deterministically.
	closedLn, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	closedAddr := closedLn.Addr().String()
	_ = closedLn.Close()

	var proxyHits atomic.Int32
	proxyPort := startLocalConnectProxy(t, &proxyHits)

	coreConfig := fmt.Sprintf(`{
		"log": {"level": "error"},
		"outbounds": [
			{"type": "direct", "tag": "direct"},
			{"type": "http", "tag": "proxy-node", "server": "127.0.0.1", "server_port": %d},
			{"type": "selector", "tag": "proxy", "outbounds": ["proxy-node"], "default": "proxy-node"}
		],
		"route": {"final": "proxy"}
	}`, proxyPort)
	sb := newEmbeddedServiceFixture(t, coreConfig, NewEmbeddedCore())
	if _, err := sb.Start(); err != nil {
		t.Fatalf("start embedded core: %v", err)
	}
	t.Cleanup(func() { _, _ = sb.Shutdown() })

	var dnsLookups atomic.Int32
	rt := &RuntimeService{singbox: sb}
	cfg := networkCheckupConfig{
		traceIPv4URL:   traceServer.URL,
		dnsLeakBaseURL: dnsAuthority.URL,
		dnsLeakSuffix:  "test.invalid",
		dnsLookup: func(_ context.Context, domain string) error {
			if strings.HasSuffix(domain, ".session123456.test.invalid") {
				dnsLookups.Add(1)
			}
			return nil
		},
		targets: []checkupTargetSpec{
			{ID: "cf", Name: "Cloudflare", URL: traceServer.URL, CFTrace: true},
			{ID: "ok", Name: "OK", URL: okServer.URL},
			{ID: "blocked", Name: "Blocked", URL: blockedServer.URL},
			{ID: "failed", Name: "Failed", URL: failedServer.URL},
			{ID: "refused", Name: "Refused", URL: "https://" + closedAddr + "/"},
		},
		tlsConfig: &tls.Config{InsecureSkipVerify: true},
	}

	resp, err := rt.runNetworkCheckup(context.Background(), cfg)
	if err != nil {
		t.Fatalf("runNetworkCheckup failed: %v", err)
	}
	if !resp.CoreRunning || resp.ProbePath != "core_default" {
		t.Fatalf("expected running core_default probe path, got running=%v path=%q", resp.CoreRunning, resp.ProbePath)
	}
	if !resp.Egress.Available || resp.Egress.IPv4 != "203.0.113.10" || resp.Egress.Country != "JP" || resp.Egress.Colo != "NRT" || resp.Egress.Outbound != "proxy-node" {
		t.Fatalf("unexpected core egress: %+v", resp.Egress)
	}
	if proxyHits.Load() == 0 {
		t.Fatal("expected core checkup traffic to traverse proxy-node")
	}
	if resp.DirectEgress == nil || !resp.DirectEgress.Available || resp.DirectEgress.IPv4 != "203.0.113.10" {
		t.Fatalf("unexpected direct egress: %+v", resp.DirectEgress)
	}
	if dnsLookups.Load() != checkupDNSProbeCount {
		t.Fatalf("dns lookups = %d, want %d", dnsLookups.Load(), checkupDNSProbeCount)
	}
	if len(resp.Resolvers) != 1 || resp.Resolvers[0].IP != "1.1.1.1" || resp.Resolvers[0].Country != "US" {
		t.Fatalf("unexpected DNS leak resolvers: %+v (err=%q)", resp.Resolvers, resp.DNSError)
	}
	if len(resp.Targets) != 5 {
		t.Fatalf("targets len = %d, want 5", len(resp.Targets))
	}
	if resp.Targets[0].State != "ok" || resp.Targets[0].ObservedIP != "203.0.113.10" || resp.Targets[0].Colo != "NRT" || !strings.Contains(resp.Targets[0].Protocol, "TLSv1.3") {
		t.Fatalf("unexpected CFTrace target: %+v", resp.Targets[0])
	}
	if resp.Targets[1].State != "ok" || resp.Targets[1].Stage != "response" || resp.Targets[1].HTTPStatus != http.StatusNoContent {
		t.Fatalf("unexpected ok target: %+v", resp.Targets[1])
	}
	if resp.Targets[2].State != "blocked" || resp.Targets[2].Stage != "response" || resp.Targets[2].HTTPStatus != http.StatusForbidden {
		t.Fatalf("unexpected blocked target: %+v", resp.Targets[2])
	}
	if resp.Targets[3].State != "failed" || resp.Targets[3].Stage != "response" || resp.Targets[3].HTTPStatus != http.StatusBadGateway {
		t.Fatalf("unexpected failed target: %+v", resp.Targets[3])
	}
	if resp.Targets[4].State != "failed" || resp.Targets[4].Stage != "connection" {
		t.Fatalf("unexpected refused target: %+v", resp.Targets[4])
	}

	// Verify TLS verification failure classifies into the "tls" stage.
	strictCfg := networkCheckupConfig{
		traceIPv4URL: traceServer.URL,
		targets:      []checkupTargetSpec{{ID: "tls-err", Name: "TLS", URL: okServer.URL}},
	}
	tlsResp, err := rt.runNetworkCheckup(context.Background(), strictCfg)
	if err != nil {
		t.Fatalf("strict TLS checkup failed: %v", err)
	}
	if len(tlsResp.Targets) != 1 || tlsResp.Targets[0].State != "failed" || tlsResp.Targets[0].Stage != "tls" {
		t.Fatalf("expected tls stage failure, got %+v", tlsResp.Targets)
	}
}

func TestNetworkCheckupRuleModeSelectsProxyOverGlobalDirectFinal(t *testing.T) {
	var traceHits atomic.Int32
	traceServer := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		traceHits.Add(1)
		_, _ = w.Write([]byte("ip=203.0.113.20\nloc=US\ncolo=SJC\nwarp=off\n"))
	}))
	defer traceServer.Close()

	okServer := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusNoContent)
	}))
	defer okServer.Close()

	var proxyHits atomic.Int32
	proxyPort := startLocalConnectProxy(t, &proxyHits)

	coreConfig := fmt.Sprintf(`{
		"log": {"level": "error"},
		"outbounds": [
			{"type": "direct", "tag": "direct"},
			{"type": "http", "tag": "proxy-node", "server": "127.0.0.1", "server_port": %d},
			{"type": "selector", "tag": "proxy", "outbounds": ["proxy-node"], "default": "proxy-node"},
			{"type": "selector", "tag": %q, "outbounds": ["direct", "proxy-node"], "default": "direct"}
		],
		"route": {"final": %q}
	}`, proxyPort, SystemGlobalDirectRouteRuleName, SystemGlobalDirectRouteRuleName)

	sb := newEmbeddedServiceFixture(t, coreConfig, NewEmbeddedCore())
	db, err := store.Open(filepath.Join(sb.paths.DataDir, "checkup.db"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	if err := db.SetProxyMode("rule"); err != nil {
		t.Fatal(err)
	}
	if _, err := sb.Start(); err != nil {
		t.Fatalf("start embedded core: %v", err)
	}
	t.Cleanup(func() { _, _ = sb.Shutdown() })

	rt := &RuntimeService{singbox: sb, store: db}
	resp, err := rt.runNetworkCheckup(t.Context(), networkCheckupConfig{
		traceIPv4URL: traceServer.URL,
		targets:      []checkupTargetSpec{{ID: "ok", Name: "OK", URL: okServer.URL}},
		tlsConfig:    &tls.Config{InsecureSkipVerify: true},
	})
	if err != nil {
		t.Fatalf("runNetworkCheckup failed: %v", err)
	}
	if resp.ProxyMode != "rule" || !resp.CoreRunning || resp.ProbePath != "core_default" {
		t.Fatalf("expected rule-mode checkup to select core_default proxy, got mode=%q running=%v path=%q", resp.ProxyMode, resp.CoreRunning, resp.ProbePath)
	}
	if resp.Egress.Outbound != "proxy-node" || !resp.Egress.Available {
		t.Fatalf("expected egress via proxy-node, got %+v", resp.Egress)
	}
	if resp.DirectEgress == nil || !resp.DirectEgress.Available || resp.DirectEgress.Outbound != "direct" {
		t.Fatalf("expected direct egress comparison via core direct outbound, got %+v", resp.DirectEgress)
	}
	// Primary egress + 1 target traverse proxy-node (2 CONNECTs), while direct
	// egress hits traceServer directly (traceHits == 2, proxyHits == 2).
	if proxyHits.Load() != 2 || traceHits.Load() != 2 {
		t.Fatalf("expected 2 proxy hits (primary egress + target) and 2 trace hits (proxy + direct), got proxy=%d trace=%d", proxyHits.Load(), traceHits.Load())
	}

	v6Server := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		_, _ = w.Write([]byte("ip=2001:db8::99\nloc=JP\ncolo=NRT\nwarp=off\n"))
	}))
	defer v6Server.Close()
	respWithV6, err := rt.runNetworkCheckup(t.Context(), networkCheckupConfig{
		traceIPv4URL: traceServer.URL,
		traceIPv6URL: v6Server.URL,
		tlsConfig:    &tls.Config{InsecureSkipVerify: true},
	})
	if err != nil {
		t.Fatalf("runNetworkCheckup with IPv6 failed: %v", err)
	}
	if respWithV6.DirectEgress == nil || respWithV6.DirectEgress.IPv6 != "2001:db8::99" {
		t.Fatalf("expected direct egress IPv6 to be probed, got %+v", respWithV6.DirectEgress)
	}
}

func TestNetworkCheckupIPv6FailureDoesNotImplyIPv4Only(t *testing.T) {
	server := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/v6" {
			w.WriteHeader(http.StatusServiceUnavailable)
			return
		}
		_, _ = w.Write([]byte("ip=198.51.100.7\n"))
	}))
	defer server.Close()
	result := probeCheckupEgress(t.Context(), server.Client(), server.URL, server.URL+"/v6", "proxy")
	if !result.Available || result.IPv4 == "" || result.IPv6 != "" || result.IPv6Error != "request_failed" {
		t.Fatalf("unexpected partial egress: %+v", result)
	}
	if summarizeCheckupError(fmt.Errorf("dial: %w", syscall.Errno(10047))) != "unsupported_address_family" {
		t.Fatal("wrapped WSAEAFNOSUPPORT should not depend on the system language")
	}
	if summarizeCheckupError(errors.New("dial: address family not supported by protocol")) != "unsupported_address_family" {
		t.Fatal("missing address family diagnostic")
	}
}

func TestNetworkCheckupDirectModeAndNoProxyStayDirect(t *testing.T) {
	traceServer := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		_, _ = w.Write([]byte("ip=198.51.100.7\nloc=CN\ncolo=HKG\nwarp=off\n"))
	}))
	defer traceServer.Close()

	t.Run("direct mode ignores proxy selector", func(t *testing.T) {
		var proxyHits atomic.Int32
		proxyPort := startLocalConnectProxy(t, &proxyHits)
		coreConfig := fmt.Sprintf(`{
			"log": {"level": "error"},
			"outbounds": [
				{"type": "direct", "tag": "direct"},
				{"type": "http", "tag": "proxy-node", "server": "127.0.0.1", "server_port": %d},
				{"type": "selector", "tag": "proxy", "outbounds": ["proxy-node"], "default": "proxy-node"}
			],
			"route": {"final": "direct"}
		}`, proxyPort)
		sb := newEmbeddedServiceFixture(t, coreConfig, NewEmbeddedCore())
		db, err := store.Open(filepath.Join(sb.paths.DataDir, "direct.db"))
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { _ = db.Close() })
		if err := db.SetProxyMode("direct"); err != nil {
			t.Fatal(err)
		}
		if _, err := sb.Start(); err != nil {
			t.Fatalf("start embedded core: %v", err)
		}
		t.Cleanup(func() { _, _ = sb.Shutdown() })

		rt := &RuntimeService{singbox: sb, store: db}
		resp, err := rt.runNetworkCheckup(t.Context(), networkCheckupConfig{
			traceIPv4URL: traceServer.URL,
			tlsConfig:    &tls.Config{InsecureSkipVerify: true},
		})
		if err != nil {
			t.Fatalf("runNetworkCheckup failed: %v", err)
		}
		if resp.ProbePath != "direct" || resp.Egress.Outbound != "direct" || resp.DirectEgress != nil {
			t.Fatalf("direct mode should stay direct without direct_egress comparison: path=%q egress=%+v direct=%+v", resp.ProbePath, resp.Egress, resp.DirectEgress)
		}
		if proxyHits.Load() != 0 {
			t.Fatalf("direct mode must not dial proxy outbound, got %d hits", proxyHits.Load())
		}
	})

	for _, mode := range []string{"rule", "global"} {
		t.Run(mode+" respects explicit direct in primary group", func(t *testing.T) {
			var hits atomic.Int32
			port := startLocalConnectProxy(t, &hits)
			final := "proxy"
			if mode == "rule" {
				final = SystemGlobalDirectRouteRuleName
			}
			cfg := fmt.Sprintf(`{"outbounds":[
				{"type":"direct","tag":"direct"},
				{"type":"http","tag":"node","server":"127.0.0.1","server_port":%d},
				{"type":"selector","tag":"proxy","outbounds":["node","direct"],"default":"direct"},
				{"type":"selector","tag":"unused","outbounds":["node"]},
				{"type":"selector","tag":%q,"outbounds":["direct"]}
			],"route":{"final":%q}}`, port, SystemGlobalDirectRouteRuleName, final)
			sb := newEmbeddedServiceFixture(t, cfg, NewEmbeddedCore())
			db, err := store.Open(filepath.Join(sb.paths.DataDir, "choice.db"))
			if err != nil {
				t.Fatal(err)
			}
			t.Cleanup(func() { _ = db.Close() })
			if err := db.SetProxyMode(mode); err != nil {
				t.Fatal(err)
			}
			if _, err := sb.Start(); err != nil {
				t.Fatal(err)
			}
			t.Cleanup(func() { _, _ = sb.Shutdown() })
			rt := &RuntimeService{singbox: sb, store: db}
			resp, err := rt.runNetworkCheckup(t.Context(), networkCheckupConfig{
				traceIPv4URL: traceServer.URL,
				tlsConfig:    &tls.Config{InsecureSkipVerify: true},
			})
			if err != nil {
				t.Fatal(err)
			}
			if !resp.Egress.Available || resp.ProbePath != "direct" || resp.Egress.Outbound != "direct" || hits.Load() != 0 {
				t.Fatalf("direct selection lost: path=%s outbound=%s proxy hits=%d", resp.ProbePath, resp.Egress.Outbound, hits.Load())
			}
		})
	}

	t.Run("rule mode without proxy nodes stays direct", func(t *testing.T) {
		coreConfig := fmt.Sprintf(`{
			"log": {"level": "error"},
			"outbounds": [
				{"type": "direct", "tag": "direct"},
				{"type": "selector", "tag": "proxy", "outbounds": ["direct"], "default": "direct"},
				{"type": "selector", "tag": %q, "outbounds": ["direct"], "default": "direct"}
			],
			"route": {"final": %q}
		}`, SystemGlobalDirectRouteRuleName, SystemGlobalDirectRouteRuleName)
		sb := newEmbeddedServiceFixture(t, coreConfig, NewEmbeddedCore())
		db, err := store.Open(filepath.Join(sb.paths.DataDir, "noproxy.db"))
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { _ = db.Close() })
		if err := db.SetProxyMode("rule"); err != nil {
			t.Fatal(err)
		}
		if _, err := sb.Start(); err != nil {
			t.Fatalf("start embedded core: %v", err)
		}
		t.Cleanup(func() { _, _ = sb.Shutdown() })

		rt := &RuntimeService{singbox: sb, store: db}
		resp, err := rt.runNetworkCheckup(t.Context(), networkCheckupConfig{
			traceIPv4URL: traceServer.URL,
			tlsConfig:    &tls.Config{InsecureSkipVerify: true},
		})
		if err != nil {
			t.Fatalf("runNetworkCheckup failed: %v", err)
		}
		if resp.ProbePath != "direct" || resp.Egress.Outbound != "direct" || resp.DirectEgress != nil {
			t.Fatalf("rule mode with only direct outbounds should report direct path: path=%q egress=%+v direct=%+v", resp.ProbePath, resp.Egress, resp.DirectEgress)
		}
	})
}
