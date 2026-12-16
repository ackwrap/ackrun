package service

import (
	"errors"
	"fmt"
	"io"
	"net"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"
	"weak"

	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/adapter/outbound"
	"github.com/sagernet/sing-box/experimental/cachefile"
	"github.com/sagernet/sing-box/route"
	"github.com/sagernet/sing-box/transport/clashssr/obfs"
	singservice "github.com/sagernet/sing/service"
)

func TestLivePolicyInitialObjectsCollected(t *testing.T) {
	render := func(n int) []byte { return fmt.Appendf(nil, `{"outbounds":[{"type":"direct","tag":"exit%d"}]}`, n) }
	svc := startRuleTestCore(t, string(render(0)), false)
	core := svc.embeddedRun.instance.(*embeddedLibraryInstance)
	router := weak.Make(core.Router().(*route.Router))
	manager := weak.Make(core.Outbound().(*outbound.Manager))
	for i := 1; i <= 100; i++ {
		publishTestPolicy(t, svc, render(i), nil)
	}
	values := svc.embeddedRun.logValues
	awaitPolicyEvent(t, "initial generation cleanup", func() bool {
		runtime.GC()
		values.mu.RLock()
		defer values.mu.RUnlock()
		return router.Value() == nil && manager.Value() == nil && len(values.sets) == 1
	})
	if _, ok := core.Outbound().Outbound("exit100"); !ok {
		t.Fatal("lost active policy")
	}
	runtime.KeepAlive(core)
}

func TestCoreLogValuesFollowPolicyLifetime(t *testing.T) {
	v := new(coreLogValues)
	add := func(value string) func(bool) {
		finish, err := v.add(fmt.Appendf(nil, `{"outbounds":[{"server":%q,"password":%q}]}`, value, value))
		if err != nil {
			t.Fatal(err)
		}
		return finish
	}
	add("initial.invalid")
	reject := add("rejected.invalid")
	if strings.Contains(embeddedDiagnostic("initial.invalid rejected.invalid", v), ".invalid") {
		t.Fatal("staging log leaked")
	}
	reject(false)
	drained := add("current.invalid")
	newer := add("newest.invalid")
	if strings.Contains(embeddedDiagnostic("initial.invalid current.invalid newest.invalid", v), ".invalid") {
		t.Fatal("in-flight log leaked")
	}
	newer(true)
	drained(true)
	if len(v.sets) != 1 || len(*v.active) != 1 || embeddedDiagnostic("newest.invalid", v) != "[REDACTED]" {
		t.Fatal("wrong active redaction set")
	}
}

func TestLivePolicyDNSDropsRetiredWrites(t *testing.T) {
	path := filepath.Join(t.TempDir(), "cache.db")
	config := fmt.Sprintf(`{"outbounds":[{"type":"direct","tag":"exit"}],"dns":{"disable_expire":true},"experimental":{"cache_file":{"enabled":true,"store_dns":true,"path":%q}}}`, path)
	open := func() (*SingboxService, *cachefile.CacheFile) {
		svc := startRuleTestCore(t, config, false)
		core := svc.embeddedRun.instance.(*embeddedLibraryInstance)
		return svc, singservice.FromContext[adapter.CacheFile](core.ctx).(*cachefile.CacheFile)
	}
	first, cache := open()
	old := cache.LiveDNSKey() + "hosts"
	save := func(name string) {
		if err := cache.SaveDNSCache(name, "example.invalid.", 1, []byte{1, 2}, time.Now().Add(time.Hour)); err != nil {
			t.Fatal(err)
		}
	}
	saved := func(name string) bool { _, _, ok := cache.LoadDNSCache(name, "example.invalid.", 1); return ok }
	save(old)
	if !saved(old) {
		t.Fatal("lost active cache write")
	}
	if _, err := first.Shutdown(); err != nil {
		t.Fatal(err)
	}
	_, cache = open()
	if saved(old) {
		t.Fatal("unreachable cache survived restart")
	}
	save(old)
	if saved(old) {
		t.Fatal("retired write repopulated cache")
	}
	current := cache.LiveDNSKey() + "hosts"
	save(current)
	if !saved(current) {
		t.Fatal("rejected current write")
	}
}

func TestSSRHandshakeQueueBounded(t *testing.T) {
	for _, name := range []string{"random_head", "tls1.2_ticket_auth", "tls1.2_ticket_fastauth"} {
		t.Run(name, func(t *testing.T) {
			client, peer := net.Pipe()
			defer peer.Close()
			defer client.Close()
			_ = client.SetDeadline(time.Now().Add(time.Second))
			plugin, _, err := obfs.PickObfs(name, &obfs.Base{})
			if err != nil {
				t.Fatal(err)
			}
			conn := plugin.StreamConn(client)
			if n, err := conn.Write(make([]byte, 65537)); n != 0 || !errors.Is(err, io.ErrShortBuffer) {
				t.Fatalf("oversize pre-handshake write: n=%d err=%v", n, err)
			}
		})
	}
}
