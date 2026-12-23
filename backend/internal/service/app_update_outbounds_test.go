package service

import (
	"context"
	"errors"
	"fmt"
	"net"
	"net/http"
	"net/http/httptest"
	"sync/atomic"
	"testing"

	"github.com/ackwrap/ackrun/internal/model"
	"github.com/sagernet/sing-box/adapter"
	C "github.com/sagernet/sing-box/constant"
	M "github.com/sagernet/sing/common/metadata"
)

type updateTestManager struct {
	adapter.OutboundManager
	proxy, direct *updateTestLeaf
}

func (m *updateTestManager) Default() adapter.Outbound { return m.proxy }
func (m *updateTestManager) Outbound(tag string) (adapter.Outbound, bool) {
	return m.direct, tag == "direct"
}

type updateTestLeaf struct {
	adapter.Outbound
	kind string
	dial func(context.Context, string) (net.Conn, error)
}

func (l *updateTestLeaf) Tag() string  { return l.kind }
func (l *updateTestLeaf) Type() string { return l.kind }
func (l *updateTestLeaf) DialContext(ctx context.Context, _ string, dst M.Socksaddr) (net.Conn, error) {
	return l.dial(ctx, dst.String())
}

func TestAppUpdateCoreRoutes(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Host != "release.test" {
			t.Errorf("unexpected host %s", r.Host)
		}
		fmt.Fprint(w, `{"tag_name":"v1.6.4"}`)
	}))
	defer server.Close()
	db := openTestStore(t)
	var pins, proxy, direct atomic.Int32
	var fail atomic.Bool
	connect := func(ctx context.Context, addr string) (net.Conn, error) {
		if addr != "release.test:80" || pins.Load() < 1 {
			t.Errorf("expected pinned domain dial, got %s", addr)
		}
		return (&net.Dialer{}).DialContext(ctx, "tcp", server.Listener.Addr().String())
	}
	manager := &updateTestManager{
		proxy: &updateTestLeaf{kind: "socks", dial: func(ctx context.Context, addr string) (net.Conn, error) {
			proxy.Add(1)
			if fail.Load() {
				return nil, net.ErrClosed
			}
			return connect(ctx, addr)
		}},
		direct: &updateTestLeaf{kind: C.TypeDirect, dial: func(ctx context.Context, addr string) (net.Conn, error) {
			direct.Add(1)
			return connect(ctx, addr)
		}},
	}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	core := &appUpdateCoreStub{outbounds: &updateOutbounds{ctx: ctx, pin: func() (adapter.OutboundManager, func()) {
		pins.Add(1)
		return manager, func() { pins.Add(-1) }
	}}}
	svc := NewAppUpdateService(db, nil, core, nil)
	svc.releaseAPIURL = "http://release.test/latest"
	for _, tc := range []struct {
		mode          string
		fail          bool
		proxy, direct int32
	}{
		{"rule", false, 1, 0},
		{"global", true, 1, 1},
		{"direct", false, 0, 1},
	} {
		if err := db.SetProxyMode(tc.mode); err != nil {
			t.Fatal(err)
		}
		fail.Store(tc.fail)
		proxy.Store(0)
		direct.Store(0)
		if _, _, err := svc.check(context.Background()); err != nil {
			t.Fatal(err)
		}
		if proxy.Load() != tc.proxy || direct.Load() != tc.direct || pins.Load() != 0 {
			t.Fatalf("%s proxy=%d direct=%d pins=%d", tc.mode, proxy.Load(), direct.Load(), pins.Load())
		}
	}
	if err := db.SetProxyMode("rule"); err != nil {
		t.Fatal(err)
	}
	const url = "https://github.com/ackwrap/ackrun/releases/download/v1.6.4/package"
	downloads := func(acceleration string) []updateRequestAttempt {
		t.Helper()
		attempts, err := buildAppUpdateDownloadAttempts(&model.UpdateSettingsResponse{Acceleration: acceleration}, url)
		if err != nil {
			t.Fatal(err)
		}
		routed, err := svc.routeUpdateRequests(attempts, url)
		if err != nil {
			t.Fatal(err)
		}
		return routed
	}
	plain := downloads("")
	if len(plain) != 2 || plain[0].name != "official_core_proxy" || plain[1].name != "official_core_direct" {
		t.Fatalf("unexpected plain routes %+v", plain)
	}
	mirrors := downloads("ghfast")
	last := mirrors[len(mirrors)-1]
	if mirrors[0].name != "core_direct_ghfast" || last.url != url || last.name != "official_core_proxy" {
		t.Fatalf("unexpected mirror routes %+v", mirrors)
	}
	for _, a := range mirrors[:len(mirrors)-1] {
		if a.url == url {
			t.Fatal("accelerated download fell back to host direct")
		}
	}
	cancel()
	_, err := last.client.Transport.(*http.Transport).DialContext(context.Background(), "tcp", "release.test:80")
	if !errors.Is(err, ErrCoreNotReady) || pins.Load() != 0 {
		t.Fatalf("stale core dial: %v, pins=%d", err, pins.Load())
	}
	core.outbounds = nil
	if host := downloads(""); len(host) != 1 || host[0].name != "direct" {
		t.Fatalf("unexpected stopped core routes %+v", host)
	}
}
