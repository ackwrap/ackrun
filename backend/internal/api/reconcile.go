package api

import (
	"net/http"
	"strings"

	"github.com/gin-gonic/gin"

	"github.com/ackwrap/ackrun/internal/handler"
	"github.com/ackwrap/ackrun/internal/service"
)

func configMutationMiddleware(reconciler *service.ConfigReconcileService) gin.HandlerFunc {
	if reconciler == nil {
		return configMutationMiddlewareWithTrigger(nil)
	}
	return configMutationMiddlewareWithTrigger(reconciler.Trigger)
}

func configMutationMiddlewareWithTrigger(trigger func(string)) gin.HandlerFunc {
	return func(c *gin.Context) {
		c.Next()
		if trigger == nil || c.Writer.Status() >= http.StatusBadRequest {
			return
		}
		if decision, decided := c.Get(handler.ConfigReconcileContextKey); decided {
			required, valid := decision.(bool)
			if !valid || !required {
				return
			}
		} else if !shouldReconcileRequest(c.Request.Method, c.Request.URL.Path) {
			return
		}
		trigger(c.Request.Method + " " + c.Request.URL.Path)
	}
}

func shouldReconcileRequest(method, path string) bool {
	if method == http.MethodGet || strings.HasPrefix(path, "/api/v1/config/") || strings.HasPrefix(path, "/api/v1/core/") || strings.HasPrefix(path, "/api/v1/runtime/") {
		return false
	}
	if path == "/api/v1/rules" || strings.HasPrefix(path, "/api/v1/rules/") {
		return !strings.HasSuffix(path, "/sync")
	}
	if path == "/api/v1/collections" || strings.HasPrefix(path, "/api/v1/collections/") {
		return !strings.HasSuffix(path, "/test")
	}
	// These transactions publish their own settings. In particular, changing
	// the guard alone must never accept outstanding database edits.
	switch path {
	case "/api/v1/settings/general", "/api/v1/settings/mixed-inbound", "/api/v1/settings/experimental":
		return false
	}
	if path == "/api/v1/nodes/flag" || path == "/api/v1/nodes/flags" || path == "/api/v1/nodes/import/preview" {
		return false
	}
	if path == "/api/v1/settings/update" || strings.Contains(path, "/tcping") || strings.Contains(path, "/exit-ip") || strings.Contains(path, "/traceroute") || strings.Contains(path, "/sync") {
		return false
	}
	if strings.HasPrefix(path, "/api/v1/settings/geoip-providers") || strings.HasPrefix(path, "/api/v1/settings/connectivity-targets") {
		return false
	}
	if strings.HasPrefix(path, "/api/v1/settings/node-filters") {
		return false
	}
	if path == "/api/v1/settings/core-restart" || path == "/api/v1/settings/language" {
		return false
	}
	if path == "/api/v1/settings/inbound-mode" || path == "/api/v1/settings/proxy-mode" {
		return false
	}
	if strings.HasPrefix(path, "/api/v1/subscriptions") {
		return method == http.MethodDelete
	}
	configPrefixes := []string{
		"/api/v1/settings/",
		"/api/v1/nodes/",
		"/api/v1/dns/",
		"/api/v1/node-groups",
		"/api/v1/advanced/node-exposures",
	}
	for _, prefix := range configPrefixes {
		if strings.HasPrefix(path, prefix) {
			return true
		}
	}
	return false
}
