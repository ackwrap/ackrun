package handler

import (
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"

	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/service"
	"github.com/gin-gonic/gin"
)

type proxySelectorFunc func(string, string) error

func (f proxySelectorFunc) SelectProxy(group, member string) error { return f(group, member) }

func (f proxySelectorFunc) ClashReadHandler() (http.Handler, error) {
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
			h := NewClashProxyHandler(proxySelectorFunc(func(tag, member string) error {
				calls++
				if tag != group || member != "synthetic-node" {
					t.Fatalf("unexpected selection: group=%q member=%q", tag, member)
				}
				return test.err
			}))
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
	handler := NewClashProxyHandler(proxySelectorFunc(func(string, string) error {
		t.Fatal("invalid request reached selector")
		return nil
	}))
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
