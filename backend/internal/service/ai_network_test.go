//go:build with_ai

package service

import (
	"bytes"
	"context"
	"crypto/x509"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/ackwrap/ackrun/internal/ai/gateway"
	"github.com/ackwrap/ackrun/internal/model"
)

type countAIDirect struct{ hits atomic.Int32 }

func (c *countAIDirect) RoundTrip(req *http.Request) (*http.Response, error) {
	c.hits.Add(1)
	if req.Body != nil {
		req.Body.Close()
	}
	return nil, errors.New("fixture forbids direct access")
}

func aiFixturePort(t *testing.T) int {
	t.Helper()
	l, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer l.Close()
	return l.Addr().(*net.TCPAddr).Port
}

// Only the test TLS listener can ever be dialed. The CONNECT target is not
// resolved and the fixture cannot forward to an external address.
func aiFixtureProxy(t *testing.T, target net.Addr, hits *atomic.Int32) int {
	t.Helper()
	if !target.(*net.TCPAddr).IP.IsLoopback() {
		t.Fatal("fixture listener must be local")
	}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != "CONNECT" || (r.Host != "fixture.invalid:443" && r.Host != "1.1.1.1:443") {
			http.Error(w, "test target only", 403)
			return
		}
		up, err := net.DialTimeout("tcp", target.String(), time.Second)
		if err != nil {
			http.Error(w, "test server unavailable", 502)
			return
		}
		defer up.Close()
		c, b, err := w.(http.Hijacker).Hijack()
		if err != nil {
			return
		}
		defer c.Close()
		hits.Add(1)
		_, _ = b.WriteString("HTTP/1.1 200 Connection Established\r\n\r\n")
		if b.Flush() != nil {
			return
		}
		go func() { _, _ = io.Copy(up, b); _ = up.Close() }()
		_, _ = io.Copy(c, up)
	}))
	t.Cleanup(srv.Close)
	return srv.Listener.Addr().(*net.TCPAddr).Port
}

func TestAINetworkRuntimeSwitch(t *testing.T) {
	a, db := newWorkbenchFixture(t)
	var first, second atomic.Int32
	pause := make(chan struct{})
	started := make(chan struct{}, 1)
	srv := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Proxy-Authorization") != "" {
			t.Error("proxy authorization reached provider")
		}
		switch r.URL.Path {
		case "/v1/models":
			fmt.Fprint(w, `{"data":[{"id":"one"}]}`)
		case "/v1/chat/completions":
			fmt.Fprint(w, `{"choices":[{"message":{"role":"assistant","content":"ok"}}]}`)
		case "/stream":
			fmt.Fprint(w, "first")
			w.(http.Flusher).Flush()
			started <- struct{}{}
			select {
			case <-pause:
			case <-r.Context().Done():
				return
			case <-time.After(10 * time.Second):
				return
			}
			fmt.Fprint(w, "second")
		default:
			http.NotFound(w, r)
		}
	}))
	t.Cleanup(srv.Close)
	one := aiFixtureProxy(t, srv.Listener.Addr(), &first)
	two := aiFixtureProxy(t, srv.Listener.Addr(), &second)
	sub, err := db.CreateSubscription(&model.SubscriptionRequest{Name: "Fixture", URL: "https://fixture.invalid/sub"})
	if err != nil {
		t.Fatal(err)
	}
	if err := db.ReplaceSubscriptionNodes(sub.ID, []model.ParsedNode{
		{UID: "one", Name: "First", Type: "http", Server: "127.0.0.1", ServerPort: one, Raw: "hidden-raw"},
		{UID: "two", Name: "Second", Type: "http", Server: "127.0.0.1", ServerPort: two},
	}); err != nil {
		t.Fatal(err)
	}
	mixedPort := aiFixturePort(t)
	conf := fmt.Sprintf(`{
		"log":{"level":"error"},
		"experimental":{"clash_api":{}},
		"inbounds":[{"type":"mixed","tag":"mixed-in","listen":"127.0.0.1","listen_port":%d,"users":[{"username":"sample","password":"secret-fixture"}]}],
		"outbounds":[{"type":"direct","tag":"direct"},
			{"type":"http","tag":"First-one","server":"127.0.0.1","server_port":%d},
			{"type":"http","tag":"Second-two","server":"127.0.0.1","server_port":%d},
			{"type":"selector","tag":"proxy","outbounds":["First-one","Second-two"]},
			{"type":"selector","tag":"local","outbounds":["direct"]}],
		"route":{"final":"proxy","rules":[{"domain":"local-fixture.invalid","action":"route","outbound":"direct","override_address":"127.0.0.1","override_port":%d}]}
	}`, mixedPort, one, two, srv.Listener.Addr().(*net.TCPAddr).Port)
	run, err := newEmbeddedRun(NewEmbeddedCore(), []byte(conf), nil)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = run.close() })
	if err := run.instance.Start(); err != nil {
		t.Fatal(err)
	}
	core := &SingboxService{embeddedRun: run, coreStartedAt: time.Now()}
	forbidden := &countAIDirect{}
	a.ConfigureNetwork(core, forbidden)
	a.network.direct.TLSClientConfig = srv.Client().Transport.(*http.Transport).TLSClientConfig.Clone()
	a.network.direct.TLSClientConfig.ServerName = srv.Certificate().DNSNames[0]

	provider := model.AIProvider{ID: "first", Name: "first", Enabled: true, BaseURL: "https://fixture.invalid/v1", Protocol: "openai", Models: []string{"one"}}
	if code := a.Edit(model.AIEdit{Action: "provider", Provider: provider, APIKey: "synthetic"}); code != "" {
		t.Fatal(code)
	}
	edit := func(id string, exit model.AIExit, want string) {
		t.Helper()
		if code := a.Edit(model.AIEdit{Action: "network_exit", ID: id, NetworkExit: exit}); code != want {
			t.Fatalf("mode=%s code=%s want=%s", exit.Mode, code, want)
		}
	}
	mixed := model.AIExit{Mode: "mixed"}
	node := model.AIExit{Mode: "node", NodeUID: "two", Name: "untrusted"}
	if err := db.SetInboundMode("tun"); err != nil {
		t.Fatal(err)
	}
	edit("", mixed, "AI_MIXED_REQUIRED")
	edit("", model.AIExit{Mode: "group", Group: "local"}, "AI_EXIT_UNAVAILABLE")
	edit("", model.AIExit{Mode: "node", NodeUID: "missing"}, "AI_EXIT_UNAVAILABLE")
	edit("", node, "")
	if got := a.Status().Workspace.Settings.NetworkExit.Name; got != "Second" {
		t.Fatal("wrong resolved name")
	}
	if err := db.SetInboundMode("tun_mixed"); err != nil {
		t.Fatal(err)
	}
	opts, code := a.Preview(model.AIEdit{Action: "network_options"})
	raw, _ := json.Marshal(opts)
	if code != "" || opts["mixed"] != true || !bytes.Contains(raw, []byte("Second")) || bytes.Contains(raw, []byte("127.0.0.1")) || bytes.Contains(raw, []byte("secret-fixture")) || bytes.Contains(raw, []byte("hidden-raw")) {
		t.Fatal("unsafe or incomplete options")
	}
	edit("", mixed, "")
	status, code := a.Start(model.AIStart{Source: "first", Model: "one", Port: aiFixturePort(t)})
	if code != "" {
		t.Fatal(code)
	}
	t.Cleanup(a.Stop)
	if result, code := a.TestProvider(t.Context(), "first"); code != "" || !result.OK || result.ModelCount != 1 || first.Load() != 1 {
		t.Fatal("model lookup via Mixed", code, first.Load())
	} else if trace := result.Network; trace == nil || trace.Mode != "mixed" || trace.Actual != "node" || trace.Node != "First" || trace.ActualGroup != "proxy" || trace.ConnectMS == nil {
		t.Fatalf("mixed route not observed: %+v", trace)
	}

	client := http.Client{Transport: a.network.provider("first"), Timeout: 10 * time.Second}
	directTrace := &model.AINetworkTrace{}
	directReq, _ := http.NewRequestWithContext(gateway.WithNetworkTrace(t.Context(), directTrace), "GET", "https://local-fixture.invalid/v1/models", nil)
	directRes, err := client.Do(directReq)
	if err != nil {
		t.Fatal("Mixed fixture direct route", err)
	}
	directRes.Body.Close()
	if directTrace.Mode != "mixed" || directTrace.Actual != "direct" || directTrace.Node != "" || first.Load() != 1 || forbidden.hits.Load() != 0 {
		t.Fatal("Mixed direct route must not be reported as a proxy", directTrace)
	}
	stream, err := client.Get("https://fixture.invalid/stream")
	if err != nil {
		t.Fatal("could not open fixture stream")
	}
	defer stream.Body.Close()
	<-started
	edit("first", node, "")
	req := httptest.NewRequest("POST", "/v1/chat/completions", strings.NewReader(`{"model":"one","messages":[{"role":"user","content":"test"}]}`))
	req.Header.Set("Authorization", "Bearer "+status.AccessKey)
	rw := httptest.NewRecorder()
	a.active.ServeHTTP(rw, req)
	close(pause)
	data, err := io.ReadAll(stream.Body)
	if err != nil || string(data) != "firstsecond" || rw.Code != 200 || second.Load() != 1 || first.Load() != 2 {
		t.Fatal("stream or provider switch", rw.Code, first.Load(), second.Load())
	}
	stream.Body.Close()
	history, code := a.History(1)
	if code != "" || len(history.Recent) == 0 || history.Recent[0].Network == nil || history.Recent[0].Network.Node != "Second" || history.Recent[0].Network.Mode != "node" {
		t.Fatal("selected node missing from history")
	}
	if result, code := a.TestProvider(t.Context(), "first"); code != "" || !result.OK || second.Load() != 1 || result.Network == nil || !result.Network.Reused {
		t.Fatal("provider test did not reuse selected node", code, result.Code, second.Load())
	}
	if err := db.SetNodeEnabled("two", false); err != nil {
		t.Fatal(err)
	}
	if _, code := a.Models(t.Context()); code != "AI_EXIT_UNAVAILABLE" {
		t.Fatal("disabled node fallback", code)
	}
	edit("first", model.AIExit{Mode: "inherit"}, "")
	if err := db.SetInboundMode("tun"); err != nil {
		t.Fatal(err)
	}
	if _, code := a.Models(t.Context()); code != "AI_EXIT_UNAVAILABLE" {
		t.Fatal("disabled Mixed fallback", code)
	}
	edit("", model.AIExit{Mode: "group", Group: "proxy"}, "")
	if _, code := a.Models(t.Context()); code != "" || first.Load() != 3 {
		t.Fatal("group selection", code)
	}
	// Replace the running instance and leave the old listener alive so a
	// stale port or connection would send traffic to the wrong fixture.
	if err := db.SetNodeEnabled("two", true); err != nil {
		t.Fatal(err)
	}
	if err := db.SetInboundMode("mixed"); err != nil {
		t.Fatal(err)
	}
	edit("", mixed, "")
	fresh := strings.Replace(conf, fmt.Sprintf("\"listen_port\":%d", mixedPort), fmt.Sprintf("\"listen_port\":%d", aiFixturePort(t)), 1)
	fresh = strings.Replace(fresh, "secret-fixture", "rotated-fixture", 1)
	fresh = strings.Replace(fresh, `"final":"proxy"`, `"final":"Second-two"`, 1)
	replacement, err := newEmbeddedRun(NewEmbeddedCore(), []byte(fresh), nil)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = replacement.close() })
	if err := replacement.instance.Start(); err != nil {
		t.Fatal(err)
	}
	core.mu.Lock()
	core.embeddedRun = replacement
	core.mu.Unlock()
	if _, code := a.Models(t.Context()); code != "" || second.Load() != 2 || first.Load() != 3 {
		t.Fatal("stale Mixed connection after restart", code)
	}
	core.mu.Lock()
	core.stopping = true
	core.mu.Unlock()
	if _, code := a.Models(t.Context()); code != "AI_EXIT_UNAVAILABLE" || forbidden.hits.Load() != 0 {
		t.Fatal("silent fallback", code)
	}
	edit("", mixed, "AI_MIXED_REQUIRED")
	edit("", model.AIExit{Mode: "direct"}, "")
	if _, code := a.Models(t.Context()); code != "AI_MODELS_FAILED" || forbidden.hits.Load() != 1 {
		t.Fatal("explicit direct", code)
	}
}

func TestAINetworkLocalAndUnavailable(t *testing.T) {
	a, db := newWorkbenchFixture(t)
	forbidden := &countAIDirect{}
	a.ConfigureNetwork(nil, forbidden)
	if err := db.SaveAISettings(model.AISettings{RetentionDays: 30, NetworkExit: model.AIExit{Mode: "mixed"}}); err != nil {
		t.Fatal(err)
	}
	_ = a.Status()
	client := http.Client{Transport: a.network.provider("first")}
	for _, addr := range []string{"http://127.0.0.1/v1", "http://localhost/v1", "http://[::1]/v1"} {
		if _, err := client.Get(addr); err == nil || errors.Is(err, gateway.ErrExitUnavailable) {
			t.Fatal("loopback not local")
		}
	}
	if _, err := client.Get("https://fixture.invalid/v1"); !errors.Is(err, gateway.ErrExitUnavailable) || forbidden.hits.Load() != 3 {
		t.Fatal("missing core fallback")
	}
	if code := a.Edit(model.AIEdit{Action: "network_exit", NetworkExit: model.AIExit{Mode: "mixed"}}); code != "AI_MIXED_REQUIRED" {
		t.Fatal(code)
	}
	if code := a.Edit(model.AIEdit{Action: "network_exit", ID: "first", NetworkExit: model.AIExit{Mode: "node", NodeUID: "test"}}); code != "AI_EXIT_LOCAL" {
		t.Fatal("accepted a node for a loopback provider")
	}
	if _, code := a.ProbeNetwork(t.Context(), "first"); code != "AI_EXIT_LOCAL" || forbidden.hits.Load() != 3 {
		t.Fatal("loopback provider must not trigger a public probe")
	}
	if result, code := a.ProbeNetwork(t.Context(), ""); code != "" || result["code"] != "AI_EXIT_UNAVAILABLE" || forbidden.hits.Load() != 3 {
		t.Fatal("failed exit probe fell back")
	}
	if code := a.Edit(model.AIEdit{Action: "network_exit", ID: "first", NetworkExit: model.AIExit{Mode: "direct"}}); code != "" {
		t.Fatal(code)
	}
	var reopened AIGateway
	reopened.Configure(db, a.paths)
	defer reopened.Close()
	view := reopened.Status()
	if view.Workspace.Settings.NetworkExit.Mode != "mixed" || view.Workspace.Providers[0].NetworkExit.Mode != "direct" {
		t.Fatal("lost local policy")
	}
	file, code := a.Backup(model.AIBackupRequest{Action: "export"})
	if code != "" || bytes.Contains(file.Archive, []byte("network_exit")) {
		t.Fatal("local policy in backup")
	}
}

func TestAINetworkNoMixedConcurrent(t *testing.T) {
	// The only inbound is the test TLS server. No virtual interface, routes
	// or DNS changes are needed to exercise a TUN-only configuration.
	a, db := newWorkbenchFixture(t)
	srv := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		if req.URL.Path == "/cdn-cgi/trace" {
			if req.Header.Get("Authorization") != "" {
				t.Error("probe leaked provider credentials")
			}
			fmt.Fprintln(w, "ip=192.0.2.12")
			return
		}
		fmt.Fprint(w, `{"data":[{"id":"one"}]}`)
	}))
	defer srv.Close()
	var hits, other atomic.Int32
	port := aiFixtureProxy(t, srv.Listener.Addr(), &hits)
	port2 := aiFixtureProxy(t, srv.Listener.Addr(), &other)
	sub, err := db.CreateSubscription(&model.SubscriptionRequest{Name: "test", URL: "https://fixture.invalid/sub"})
	if err != nil {
		t.Fatal(err)
	}
	if err := db.ReplaceSubscriptionNodes(sub.ID, []model.ParsedNode{
		{UID: "one", Name: "First", Type: "http", Server: "127.0.0.1", ServerPort: port},
		{UID: "two", Name: "Second", Type: "http", Server: "127.0.0.1", ServerPort: port2},
	}); err != nil {
		t.Fatal(err)
	}
	if err := db.SetInboundMode("tun"); err != nil {
		t.Fatal(err)
	}
	conf := fmt.Sprintf(`{"log":{"level":"error"},"outbounds":[
		{"type":"http","tag":"First-one","server":"127.0.0.1","server_port":%d},
		{"type":"http","tag":"Second-two","server":"127.0.0.1","server_port":%d},
		{"type":"selector","tag":"proxy","outbounds":["First-one","Second-two"]}]}`, port, port2)
	run, err := newEmbeddedRun(NewEmbeddedCore(), []byte(conf), nil)
	if err != nil {
		t.Fatal(err)
	}
	defer run.close()
	if err := run.instance.Start(); err != nil {
		t.Fatal(err)
	}
	core := &SingboxService{embeddedRun: run, coreStartedAt: time.Now()}
	forbidden := &countAIDirect{}
	a.ConfigureNetwork(core, forbidden)
	defer a.Stop()
	a.network.direct.TLSClientConfig = srv.Client().Transport.(*http.Transport).TLSClientConfig.Clone()
	a.network.direct.TLSClientConfig.ServerName = srv.Certificate().DNSNames[0]
	p := model.AIProvider{ID: "first", Name: "first", Enabled: true, BaseURL: "https://fixture.invalid/v1", Protocol: "openai", Models: []string{"one"}}
	if code := a.Edit(model.AIEdit{Action: "provider", Provider: p, APIKey: "synthetic"}); code != "" {
		t.Fatal(code)
	}
	if code := a.Edit(model.AIEdit{Action: "network_exit", NetworkExit: model.AIExit{Mode: "node", NodeUID: "one"}}); code != "" {
		t.Fatal(code)
	}
	if result, code := a.ProbeNetwork(t.Context(), "first"); code != "" || result["ip"] != "192.0.2.12" || hits.Load() != 1 {
		t.Fatal("global node probe did not use the selected node", code)
	}

	core.lifecycleMu.Lock()
	ctx, cancel := context.WithTimeout(t.Context(), 15*time.Millisecond)
	defer cancel()
	client := http.Client{Transport: a.network.provider("first")}
	req, _ := http.NewRequestWithContext(ctx, "GET", "https://fixture.invalid/v1/models", nil)
	_, err = client.Do(req)
	if !errors.Is(err, context.DeadlineExceeded) {
		core.lifecycleMu.Unlock()
		t.Fatal("cancellation while waiting for lifecycle lock", err)
	}
	started := make(chan struct{}, 10)
	var wg sync.WaitGroup
	for i := 0; i < 10; i++ {
		wg.Go(func() {
			started <- struct{}{}
			result, code := a.TestProvider(t.Context(), "first")
			if code != "" || !result.OK || result.Network == nil || result.Network.Node != "First" {
				t.Errorf("concurrent provider request: %s %s", code, result.Code)
			}
		})
	}
	for i := 0; i < 10; i++ {
		<-started
	}
	time.Sleep(20 * time.Millisecond)
	core.lifecycleMu.Unlock()
	wg.Wait()
	if forbidden.hits.Load() != 0 || other.Load() != 0 {
		t.Fatal("wrong egress under contention")
	}
	if code := a.Edit(model.AIEdit{Action: "network_exit", NetworkExit: model.AIExit{Mode: "group", Group: "proxy"}}); code != "" {
		t.Fatal(code)
	}
	assertGroup := func(want string) {
		t.Helper()
		result, code := a.TestProvider(t.Context(), "first")
		if code != "" || !result.OK || result.Network == nil || result.Network.ActualGroup != "proxy" || result.Network.Node != want {
			t.Fatal("wrong group member", code, result.Code)
		}
	}
	assertGroup("First")
	if err := core.SelectProxy("proxy", "Second-two"); err != nil {
		t.Fatal(err)
	}
	assertGroup("Second")
	if other.Load() != 1 {
		t.Fatal("stale pooled connection after group change")
	}
	if err := core.SelectProxy("proxy", "First-one"); err != nil {
		t.Fatal(err)
	}
	assertGroup("First")
	// Replace the outbound under an unchanged tag, leaving the original
	// proxy alive. A stale connection would still succeed on the old port.
	previous := hits.Load()
	next := strings.Replace(conf, fmt.Sprintf(`"server_port":%d`, port), fmt.Sprintf(`"server_port":%d`, port2), 1)
	if err := run.instance.(*embeddedLibraryInstance).replacePolicy([]byte(next), func() error { return nil }, nil, nil); err != nil {
		t.Fatal("live replacement", err)
	}
	core.mu.Lock()
	run.config = []byte(next)
	core.mu.Unlock()
	assertGroup("First")
	if other.Load() != 2 || hits.Load() != previous {
		t.Fatal("kept stale connection across in-place reload")
	}
	if forbidden.hits.Load() != 0 {
		t.Fatal("unexpected direct fallback")
	}
}

func TestAINetworkInterruptedDirectory(t *testing.T) {
	a, db := newWorkbenchFixture(t)
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		w.Header().Set("Content-Length", "200")
		fmt.Fprint(w, `{"data":[`)
	}))
	defer srv.Close()
	p := model.AIProvider{ID: "first", Name: "first", Enabled: true, BaseURL: srv.URL + "/v1", Protocol: "openai", Models: []string{"one"},
		NetworkExit: model.AIExit{Mode: "node", NodeUID: "obsolete"}}
	if err := db.SaveAIProvider(p, nil, nil); err != nil {
		t.Fatal(err)
	}
	if got := a.Status().Workspace.Providers[0].NetworkExit.Mode; got != "" {
		t.Fatal("stale loopback override", got)
	}
	result, code := a.TestProvider(t.Context(), "first")
	if code != "" || result.Code != "AI_NETWORK_CLOSED" || result.Network == nil || result.Network.Error != result.Code || result.Network.Actual != "local" {
		t.Fatal("lost mid-body failure", code, result.Code, result.Network)
	}
	p.BaseURL = "https://fixture.invalid/v1"
	if code := a.Edit(model.AIEdit{Action: "provider", Provider: p, APIKey: "synthetic"}); code != "" {
		t.Fatal(code)
	}
	if got := a.Status().Workspace.Providers[0].NetworkExit.Mode; got != "" {
		t.Fatal("loopback override resurrected", got)
	}
}

func TestAINetworkFailureCategories(t *testing.T) {
	for _, item := range []struct {
		err  error
		code string
	}{
		{gateway.ErrExitUnavailable, "AI_EXIT_UNAVAILABLE"},
		{context.Canceled, "AI_NETWORK_CANCELLED"},
		{context.DeadlineExceeded, "AI_NETWORK_TIMEOUT"},
		{&net.DNSError{Err: "fixture", Name: "private.invalid"}, "AI_NETWORK_DNS"},
		{x509.HostnameError{Certificate: &x509.Certificate{}, Host: "private.invalid"}, "AI_NETWORK_CERTIFICATE"},
		{errors.New("tls: handshake failure"), "AI_NETWORK_TLS"},
		{errors.New("connection refused"), "AI_NETWORK_CONNECT"},
		{io.ErrUnexpectedEOF, "AI_NETWORK_CLOSED"},
		{errors.New("connection reset by peer"), "AI_NETWORK_CLOSED"},
	} {
		if got := aiNetworkCode(item.err); got != item.code {
			t.Errorf("got %s, want %s", got, item.code)
		}
	}
}

func TestAutomaticModelSyncIsAdditive(t *testing.T) {
	a, db := newWorkbenchFixture(t)
	response := `{"data":[{"id":"custom"},{"id":"new-a"},{"id":"new-a"},{"id":"new-b"}]}`
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/v1/models" {
			t.Errorf("unexpected path %q", r.URL.Path)
		}
		fmt.Fprint(w, response)
	}))
	defer srv.Close()
	p := model.AIProvider{ID: "first", Name: "first", Enabled: true, Protocol: "openai", BaseURL: srv.URL + "/v1", Models: []string{"custom"}, ModelCatalog: []model.AIModelSpec{{ID: "custom", Alias: "keep-me"}}}
	if err := db.SaveAIProvider(p, nil, nil); err != nil {
		t.Fatal(err)
	}
	for i := range 2 {
		got, code := a.TestProvider(t.Context(), "first", true)
		if code != "" || !got.OK || len(got.Models) != 3 || got.Models[0] != "custom" || got.Added != 2-i*2 {
			t.Fatal(code, got)
		}
	}
	response = `{"data":[]}`
	if got, code := a.TestProvider(t.Context(), "first", true); code != "" || got.Added != 0 {
		t.Fatal(code, got)
	}
	response = "invalid"
	if got, code := a.TestProvider(t.Context(), "first", true); code != "" || got.OK {
		t.Fatal(code, got)
	}
	got := a.Status().Workspace.Providers[0]
	if len(got.Models) != 3 || len(got.ModelCatalog) != 1 || got.ModelCatalog[0].Alias != "keep-me" {
		t.Fatal(got.Models)
	}
}

func TestProbeDraftProviderReturnsModelsWithoutPersisting(t *testing.T) {
	a, _ := newWorkbenchFixture(t)
	beforeProviders := len(a.Status().Workspace.Providers)
	var seenAuth string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/v1/models" {
			t.Errorf("unexpected path %q", r.URL.Path)
		}
		seenAuth = r.Header.Get("Authorization")
		fmt.Fprint(w, `{"data":[{"id":"gpt-5"},{"id":"gpt-5-mini"}]}`)
	}))
	defer srv.Close()

	res, code := a.ProbeDraftProvider(t.Context(), model.AIProviderTestRequest{
		Protocol: "openai",
		BaseURL:  srv.URL + "/v1",
		APIKey:   "sk-draft-test-token",
	})
	if code != "" || !res.OK || res.ModelCount != 2 || len(res.Models) != 2 || res.Models[0] != "gpt-5" {
		t.Fatalf("expected draft probe to return models, got code=%q res=%+v", code, res)
	}
	if seenAuth != "Bearer sk-draft-test-token" {
		t.Fatalf("expected bearer header, got %q", seenAuth)
	}
	if len(a.Status().Workspace.Providers) != beforeProviders {
		t.Fatalf("draft probe must not persist providers, before=%d after=%d", beforeProviders, len(a.Status().Workspace.Providers))
	}
	if _, badCode := a.ProbeDraftProvider(t.Context(), model.AIProviderTestRequest{
		Protocol: "invalid",
		BaseURL:  srv.URL + "/v1",
		APIKey:   "sk-draft-test-token",
	}); badCode != "AI_INVALID" {
		t.Fatalf("expected AI_INVALID for invalid protocol, got %q", badCode)
	}
}
