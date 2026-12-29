package service

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"sync/atomic"
	"testing"
	"time"

	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/common/urltest"
	"github.com/sagernet/sing-box/option"
	"github.com/sagernet/sing-box/route"
	singservice "github.com/sagernet/sing/service"
)

func awaitPolicyEvent(t *testing.T, event string, ready func() bool) {
	t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	for !ready() {
		if time.Now().After(deadline) {
			t.Fatalf("timeout waiting for %s", event)
		}
		time.Sleep(5 * time.Millisecond)
	}
}

// Hold the old data plane across both a rejected and an accepted publication.
// Only the accepted swap may stop the old job and allow a new one to start.
func TestLivePolicyBackgroundProbes(t *testing.T) {
	var old, candidate, current atomic.Int32
	var canceled atomic.Bool
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/old":
			old.Add(1)
			select {
			case <-r.Context().Done():
				canceled.Store(true)
			case <-time.After(8 * time.Second):
			}
		case "/rejected":
			candidate.Add(1)
		case "/current":
			current.Add(1)
		}
	}))
	t.Cleanup(server.Close)
	config := func(name string) []byte {
		return fmt.Appendf(nil, `{"log":{"disabled":true},"outbounds":[
        {"type":"direct","tag":"exit"},
        {"type":"urltest","tag":"auto","outbounds":["exit"],"url":%q,"interval":"100ms","idle_timeout":"5s"}
        ],"route":{"final":"exit"}}`, server.URL+"/"+name)
	}
	svc := startRuleTestCore(t, string(config("old")), false)
	core := svc.embeddedRun.instance.(*embeddedLibraryInstance)
	manager, release, _ := core.PinProbeOutbounds()
	defer release()
	previous, _ := manager.Outbound("auto")
	history := singservice.PtrFromContext[urltest.HistoryStorage](core.ctx)
	awaitPolicyEvent(t, "old probe", func() bool { return old.Load() > 0 })
	rejected := errors.New("reject publication")
	err := core.replacePolicy(config("rejected"), func() error {
		time.Sleep(150 * time.Millisecond)
		return rejected
	}, nil, nil)
	if !errors.Is(err, rejected) || candidate.Load() != 0 || canceled.Load() {
		t.Fatalf("premature probe or retirement: %v requests=%d canceled=%v", err, candidate.Load(), canceled.Load())
	}
	publishTestPolicy(t, svc, config("current"), nil)
	awaitPolicyEvent(t, "old probe cancellation and active history", func() bool {
		return canceled.Load() && current.Load() > 0 && history.LoadURLTestHistory("exit") != nil
	})
	if _, err := previous.(adapter.URLTestGroup).URLTest(t.Context()); !errors.Is(err, context.Canceled) {
		t.Fatalf("retired probe: %v", err)
	}
	previous.(interface{ DeleteURLTestHistory(string) }).DeleteURLTestHistory("exit")
	previous.(adapter.InterfaceUpdateListener).InterfaceUpdated(t.Context())
	if history.LoadURLTestHistory("exit") == nil {
		t.Fatal("late dial error erased active history")
	}
	// The first history write can precede clearing the in-flight flag.
	awaitPolicyEvent(t, "active interface probe", func() bool {
		if current.Load() >= 2 {
			return true
		}
		core.Network().ResetNetwork(t.Context())
		return false
	})
	if old.Load() != 1 || candidate.Load() != 0 {
		t.Fatal("retired or rejected probe ran")
	}
}

func TestLivePolicyLocalRuleSetWatcher(t *testing.T) {
	path := filepath.Join(t.TempDir(), "local.json")
	write := func(domain string) {
		t.Helper()
		data := fmt.Appendf(nil, `{"version":3,"rules":[{"domain":[%q]}]}`, domain)
		if err := os.WriteFile(path, data, 0600); err != nil {
			t.Fatal(err)
		}
	}
	config := func(tag string) []byte {
		return fmt.Appendf(nil, `{"log":{"disabled":true},"outbounds":[{"type":"direct","tag":"exit"}],
			"route":{"final":"exit","rules":[{"rule_set":%q,"action":"reject"}],
			"rule_set":[{"tag":%q,"type":"local","format":"source","path":%q}]}}`, tag, tag, path)
	}
	write("initial.invalid")
	svc := startRuleTestCore(t, string(config("old")), false)
	core := svc.embeddedRun.instance.(*embeddedLibraryInstance)
	old, ok := core.Router().RuleSet("old")
	if !ok {
		t.Fatal("missing initial local rule set")
	}
	write("previous.invalid")
	waitRuleSetMatch(t, old, "previous.invalid")

	// Keep the old data plane alive while only the current policy watches the file.
	_, release, _ := core.PinProbeOutbounds()
	defer release()
	if err := core.replacePolicy(config("current"), func() error { return nil }, nil, nil); err != nil {
		t.Fatal(err)
	}
	current, ok := core.Router().RuleSet("current")
	if !ok {
		t.Fatal("missing current local rule set")
	}
	write("current.invalid")
	waitRuleSetMatch(t, current, "current.invalid")
	if !old.Match(&adapter.InboundContext{Domain: "previous.invalid"}) || old.Match(&adapter.InboundContext{Domain: "current.invalid"}) {
		t.Fatal("retired policy did not retain its last local rules")
	}
}

func TestLivePolicyBackgroundRuleSets(t *testing.T) {
	var old, candidate, current atomic.Int32
	var canceled atomic.Bool
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/old":
			if old.Add(1) > 1 {
				select {
				case <-r.Context().Done():
					canceled.Store(true)
				case <-time.After(8 * time.Second):
				}
				return
			}
		case "/rejected":
			candidate.Add(1)
		case "/current":
			current.Add(1)
		}
		fmt.Fprintf(w, `{"version":3,"rules":[{"domain":["%s.invalid"]}]}`, r.URL.Path[1:])
	}))
	t.Cleanup(server.Close)
	path := filepath.Join(t.TempDir(), "rules.db")
	config := func(name string) []byte {
		return fmt.Appendf(nil, `{"log":{"disabled":true},"experimental":{"cache_file":{"enabled":true,"path":%q}},
        "outbounds":[{"type":"direct","tag":"exit"}],"route":{"final":"exit",
        "rules":[{"rule_set":"fixture","action":"reject"}],
        "rule_set":[{"tag":"fixture","type":"remote","format":"source","update_interval":"100ms","url":%q}]}}`,
			path, server.URL+"/"+name)
	}
	svc := startRuleTestCore(t, string(config("old")), false)
	core := svc.embeddedRun.instance.(*embeddedLibraryInstance)
	_, release, _ := core.PinProbeOutbounds()
	defer release()
	cache := singservice.FromContext[adapter.CacheFile](core.ctx)
	cached := func(name string) bool {
		entry := cache.LoadRuleSet("fixture")
		return entry != nil && bytes.Contains(entry.Content, []byte(name+".invalid"))
	}
	awaitPolicyEvent(t, "old periodic download", func() bool { return old.Load() >= 2 })
	rejected := errors.New("persist failed")
	err := core.replacePolicy(config("rejected"), func() error {
		time.Sleep(200 * time.Millisecond)
		if !cached("old") {
			t.Error("staging changed shared rule cache")
		}
		return rejected
	}, nil, nil)
	if !errors.Is(err, rejected) || !cached("old") || candidate.Load() != 1 || canceled.Load() {
		t.Fatalf("rejected policy changed cache or background jobs: %v fetches=%d canceled=%v", err, candidate.Load(), canceled.Load())
	}
	if err = core.replacePolicy(config("current"), func() error { return nil }, nil, nil); err != nil {
		t.Fatal(err)
	}
	awaitPolicyEvent(t, "old updater cancellation and current refresh", func() bool {
		return canceled.Load() && current.Load() >= 2 && cached("current")
	})
	if old.Load() != 2 || candidate.Load() != 1 {
		t.Fatal("stale updater still fetching")
	}
}

func TestLivePolicyPermanentHTTPPool(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Connection-ID", r.RemoteAddr)
		w.WriteHeader(http.StatusNoContent)
	}))
	t.Cleanup(server.Close)
	svc := startRuleTestCore(t, `{"log":{"disabled":true},"outbounds":[
    {"type":"selector","tag":"group","outbounds":["a","b"]},
    {"type":"direct","tag":"a"},{"type":"direct","tag":"b"}],"route":{"final":"group"}}`, false)
	core := svc.embeddedRun.instance.(*embeddedLibraryInstance)
	transport := singservice.FromContext[adapter.HTTPClientManager](core.ctx).DefaultTransport()
	defer transport.CloseIdleConnections()
	request := func() string {
		req, err := http.NewRequestWithContext(t.Context(), http.MethodGet, server.URL, nil)
		if err != nil {
			t.Fatal(err)
		}
		resp, err := transport.RoundTrip(req)
		if err != nil {
			t.Fatal(err)
		}
		resp.Body.Close()
		return resp.Header.Get("Connection-ID")
	}
	before := request()
	if err := svc.SelectProxy("group", "a"); err != nil || before == "" || request() != before {
		t.Fatalf("no-op selection lost pooled connection: %v", err)
	}
	if err := svc.SelectProxy("group", "b"); err != nil || request() == before {
		t.Fatalf("changed selection kept stale connection: %v", err)
	}
}

type policyReferenceClient struct {
	adapter.HTTPClientManager
	tag string
}

func (c policyReferenceClient) References() ([]string, []string) { return []string{c.tag}, nil }

type policyIdleTarget struct {
	adapter.Outbound
	keep atomic.Bool
}

func (o *policyIdleTarget) SetKeepIdleConnections(keep bool) { o.keep.Store(keep) }
func (o *policyIdleTarget) CloseIdleConnections()            {}

type policyReferenceOutbounds struct {
	adapter.OutboundManager
	targets []adapter.Outbound
}

func (o policyReferenceOutbounds) Outbounds() []adapter.Outbound { return o.targets }

func TestLivePolicyPermanentHTTPReferences(t *testing.T) {
	svc := startRuleTestCore(t, `{"log":{"disabled":true},"outbounds":[
    {"type":"direct","tag":"default"},{"type":"direct","tag":"root-only"},
    {"type":"direct","tag":"policy-only"},{"type":"direct","tag":"unused"}]}`, false)
	core := svc.embeddedRun.instance.(*embeddedLibraryInstance)
	ctx := singservice.ExtendContext(core.ctx)
	logger := core.LogFactory().Logger()
	manager := policyReferenceOutbounds{OutboundManager: core.Outbound()}
	for _, tag := range []string{"root-only", "policy-only", "unused"} {
		out, _ := core.Outbound().Outbound(tag)
		manager.targets = append(manager.targets, &policyIdleTarget{Outbound: out})
	}
	singservice.MustRegister[adapter.OutboundManager](ctx, manager)
	singservice.MustRegister[adapter.HTTPClientManager](ctx, policyReferenceClient{tag: "policy-only"})
	current := route.NewReferenceManager(ctx, logger, option.Options{})
	monitor := route.NewReferenceManager(core.ctx, logger, option.Options{})
	monitor.PermanentClients = policyReferenceClient{tag: "root-only"}
	monitor.CurrentPolicy = func() (*route.ReferenceManager, func()) { return current, func() {} }
	scope := adapter.NewScope(ctx, logger)
	defer scope.Close()
	if err := monitor.Start(adapter.StartStateStarted, scope); err != nil {
		t.Fatal(err)
	}
	for _, out := range manager.targets {
		if out.(*policyIdleTarget).keep.Load() != (out.Tag() != "unused") {
			t.Fatalf("wrong keep-alive policy for %s", out.Tag())
		}
	}
}

func TestLivePolicyConcurrentNetworkReset(t *testing.T) {
	var latest atomic.Int32
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/8" {
			latest.Add(1)
		}
		w.WriteHeader(http.StatusNoContent)
	}))
	t.Cleanup(server.Close)
	config := func(i int) []byte {
		return fmt.Appendf(nil, `{"log":{"disabled":true},"outbounds":[
        {"type":"direct","tag":"exit"},{"type":"urltest","tag":"auto","outbounds":["exit"],"url":%q}]}`,
			fmt.Sprintf("%s/%d", server.URL, i))
	}
	svc := startRuleTestCore(t, string(config(0)), false)
	core := svc.embeddedRun.instance.(*embeddedLibraryInstance)
	for i := 1; i <= 8; i++ {
		done := make(chan struct{})
		err := core.replacePolicy(config(i), func() error {
			go func() {
				defer close(done)
				for range 8 {
					core.Network().ResetNetwork(t.Context())
				}
			}()
			return nil
		}, nil, nil)
		if err != nil {
			t.Fatal(err)
		}
		<-done
	}
	awaitPolicyEvent(t, "latest generation after network changes", func() bool {
		if latest.Load() > 0 {
			return true
		}
		core.Network().ResetNetwork(t.Context())
		return false
	})
}
