package handler

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"
	"time"

	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/service"
	"github.com/gin-gonic/gin"
)

type clashRuntimeStub struct {
	selectProxy func(string, string) error
	probeProxy  func(context.Context, string, string, time.Duration) (int, error)
	probeGroup  func(context.Context, string, string, time.Duration) (map[string]int, error)
}

func (f clashRuntimeStub) SelectProxy(group, member string) error {
	if f.selectProxy == nil {
		return nil
	}
	return f.selectProxy(group, member)
}

func (f clashRuntimeStub) ProbeProxyDelay(ctx context.Context, tag, testURL string, timeout time.Duration) (int, error) {
	if f.probeProxy == nil {
		return 0, nil
	}
	return f.probeProxy(ctx, tag, testURL, timeout)
}

func (f clashRuntimeStub) ProbeGroupDelay(ctx context.Context, groupTag, testURL string, timeout time.Duration) (map[string]int, error) {
	if f.probeGroup == nil {
		return nil, nil
	}
	return f.probeGroup(ctx, groupTag, testURL, timeout)
}

func (f clashRuntimeStub) ClashReadHandler() (http.Handler, error) {
	return nil, service.ErrCoreNotReady
}

func TestClashProxySelection(t *testing.T) {
	gin.SetMode(gin.TestMode)
	for _, test := range []struct {
		name   string
		err    error
		status int
		body   string
	}{
		{name: "loaded", status: http.StatusNoContent},
		{name: "not a selector", err: service.ErrCoreOutboundNotSelector, status: http.StatusBadRequest, body: "Must be a Selector"},
		{name: "unknown group", err: service.ErrCoreOutboundNotFound, status: http.StatusNotFound, body: "Resource not found"},
		{name: "unknown member", err: service.ErrCoreSelectorMember, status: http.StatusBadRequest, body: "Selector update error: not found"},
		{name: "core stopped", err: service.ErrCoreNotReady, status: http.StatusBadGateway, body: "CLASH_PROXY_ERROR"},
	} {
		t.Run(test.name, func(t *testing.T) {
			const group = "香港 / Proxy?#%"
			calls := 0
			h := NewClashProxyHandler(clashRuntimeStub{selectProxy: func(tag, member string) error {
				calls++
				if tag != group || member != "synthetic-node" {
					t.Fatalf("unexpected selection: group=%q member=%q", tag, member)
				}
				return test.err
			}})
			router := gin.New()
			router.PUT("/api/v1/clash/proxies/*name", h.SelectProxy)
			response := httptest.NewRecorder()
			request := httptest.NewRequest(http.MethodPut, "/api/v1/clash/proxies/"+url.PathEscape(group), strings.NewReader(`{"name":"synthetic-node"}`))
			request.Header.Set("Content-Type", "application/json")
			request.Header.Set("Authorization", "Bearer synthetic-manager-token")
			router.ServeHTTP(response, request)
			if calls != 1 || response.Code != test.status {
				t.Fatalf("calls = %d, status = %d, want %d", calls, response.Code, test.status)
			}
			if !strings.Contains(response.Body.String(), test.body) {
				t.Fatalf("selection response does not contain %q: %s", test.body, response.Body)
			}
			logs := logging.ListToolLogs(1)
			if len(logs) != 1 || logs[0].Tag != "core.proxy_selection" {
				t.Fatal("missing selection result log")
			}
			if strings.Contains(logs[0].Message, "synthetic-manager-token") {
				t.Fatal("selection log exposed credentials")
			}
		})
	}
}

func TestClashProxySelectionRejectsInvalidRequest(t *testing.T) {
	router := gin.New()
	handler := NewClashProxyHandler(clashRuntimeStub{selectProxy: func(string, string) error {
		t.Fatal("invalid request reached selector")
		return nil
	}})
	router.PUT("/api/v1/clash/proxies/*name", handler.SelectProxy)
	for _, test := range []struct {
		path   string
		body   string
		status int
	}{
		{"/invalid/path", `{"name":"node"}`, http.StatusNotFound},
		{"/group", `{"name":1}`, http.StatusBadRequest},
	} {
		response := httptest.NewRecorder()
		router.ServeHTTP(response, httptest.NewRequest(http.MethodPut, "/api/v1/clash/proxies"+test.path, strings.NewReader(test.body)))
		if response.Code != test.status {
			t.Fatalf("%s: status = %d, want %d", test.path, response.Code, test.status)
		}
	}
}

func TestClashProxyAndGroupDelay(t *testing.T) {
	gin.SetMode(gin.TestMode)
	const specialName = "香港 / Node?#%"

	t.Run("proxy delay success uses default probe url and escaped name", func(t *testing.T) {
		h := NewClashProxyHandler(clashRuntimeStub{
			probeProxy: func(_ context.Context, tag, testURL string, timeout time.Duration) (int, error) {
				if tag != specialName {
					t.Fatalf("tag = %q, want %q", tag, specialName)
				}
				if testURL != "https://example.test/204" {
					t.Fatalf("testURL = %q", testURL)
				}
				if timeout != 2500*time.Millisecond {
					t.Fatalf("timeout = %v", timeout)
				}
				return 123, nil
			},
		})
		h.SetDefaultProbeURL(func() string { return "https://example.test/204" })
		router := gin.New()
		router.GET("/api/v1/clash/proxies/*name", h.ProxySubroute)

		res := httptest.NewRecorder()
		req := httptest.NewRequest(http.MethodGet, "/api/v1/clash/proxies/"+url.PathEscape(specialName)+"/delay?timeout=2500", nil)
		router.ServeHTTP(res, req)
		if res.Code != http.StatusOK {
			t.Fatalf("status = %d, body = %s", res.Code, res.Body.String())
		}
		var payload map[string]int
		if err := json.Unmarshal(res.Body.Bytes(), &payload); err != nil || payload["delay"] != 123 {
			t.Fatalf("unexpected payload: %s (%v)", res.Body.String(), err)
		}
	})

	t.Run("group delay success", func(t *testing.T) {
		h := NewClashProxyHandler(clashRuntimeStub{
			probeGroup: func(_ context.Context, groupTag, testURL string, timeout time.Duration) (map[string]int, error) {
				if groupTag != specialName || timeout != 6*time.Second || testURL != "https://custom.test/204" {
					t.Fatalf("unexpected args: group=%q url=%q timeout=%v", groupTag, testURL, timeout)
				}
				return map[string]int{"node-1": 88, "node-2": 320}, nil
			},
		})
		router := gin.New()
		router.GET("/api/v1/clash/group/*name", h.GroupSubroute)

		res := httptest.NewRecorder()
		req := httptest.NewRequest(http.MethodGet, "/api/v1/clash/group/"+url.PathEscape(specialName)+"/delay?url=https://custom.test/204", nil)
		router.ServeHTTP(res, req)
		if res.Code != http.StatusOK {
			t.Fatalf("status = %d, body = %s", res.Code, res.Body.String())
		}
		var payload map[string]int
		if err := json.Unmarshal(res.Body.Bytes(), &payload); err != nil || payload["node-1"] != 88 || payload["node-2"] != 320 {
			t.Fatalf("unexpected payload: %s (%v)", res.Body.String(), err)
		}
	})

	t.Run("delay error mappings and validation", func(t *testing.T) {
		for _, tc := range []struct {
			name   string
			path   string
			err    error
			status int
		}{
			{name: "not found", path: "/proxies/missing/delay", err: service.ErrCoreOutboundNotFound, status: http.StatusNotFound},
			{name: "not group", path: "/group/leaf/delay", err: service.ErrCoreOutboundNotGroup, status: http.StatusNotFound},
			{name: "core stopped", path: "/proxies/node/delay", err: service.ErrCoreNotReady, status: http.StatusBadGateway},
			{name: "timeout", path: "/proxies/node/delay", err: context.DeadlineExceeded, status: http.StatusGatewayTimeout},
			{name: "bad subroute", path: "/proxies/node/other", status: http.StatusNotFound},
			{name: "dot segment", path: "/proxies/../delay", status: http.StatusBadRequest},
			{name: "bad timeout", path: "/proxies/node/delay?timeout=99999", status: http.StatusBadRequest},
		} {
			t.Run(tc.name, func(t *testing.T) {
				h := NewClashProxyHandler(clashRuntimeStub{
					probeProxy: func(context.Context, string, string, time.Duration) (int, error) { return 0, tc.err },
					probeGroup: func(context.Context, string, string, time.Duration) (map[string]int, error) { return nil, tc.err },
				})
				router := gin.New()
				router.GET("/api/v1/clash/proxies/*name", h.ProxySubroute)
				router.GET("/api/v1/clash/group/*name", h.GroupSubroute)

				res := httptest.NewRecorder()
				req := httptest.NewRequest(http.MethodGet, "/api/v1/clash"+tc.path, nil)
				req.Header.Set("Authorization", "Bearer synthetic-manager-token")
				router.ServeHTTP(res, req)
				if res.Code != tc.status {
					t.Fatalf("%s: status = %d, want %d (body=%s)", tc.name, res.Code, tc.status, res.Body.String())
				}
			})
		}
	})
}
