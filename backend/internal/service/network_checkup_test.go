package service

import (
	"context"
	"crypto/tls"
	"errors"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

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

	coreConfig := `{
		"log": {"level": "error"},
		"outbounds": [
			{"type": "direct", "tag": "direct-node"},
			{"type": "selector", "tag": "proxy", "outbounds": ["direct-node"], "default": "direct-node"}
		],
		"route": {"final": "proxy"}
	}`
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
	if !resp.Egress.Available || resp.Egress.IPv4 != "203.0.113.10" || resp.Egress.Country != "JP" || resp.Egress.Colo != "NRT" || resp.Egress.Outbound != "direct-node" {
		t.Fatalf("unexpected core egress: %+v", resp.Egress)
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
