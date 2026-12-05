package handler

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"

	"github.com/ackwrap/ackrun/internal/apiresponse"
	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/service"
	"github.com/gin-gonic/gin"
)

const (
	defaultProxyDelayTimeout = 5 * time.Second
	defaultGroupDelayTimeout = 6 * time.Second
	maxDelayProbeTimeout     = 30 * time.Second
)

type ClashProxyHandler struct {
	core            clashRuntime
	defaultProbeURL func() string
}

type clashRuntime interface {
	SelectProxy(group, member string) error
	ProbeProxyDelay(ctx context.Context, tag, testURL string, timeout time.Duration) (int, error)
	ProbeGroupDelay(ctx context.Context, groupTag, testURL string, timeout time.Duration) (map[string]int, error)
	ClashReadHandler() (http.Handler, error)
}

func NewClashProxyHandler(core clashRuntime) *ClashProxyHandler {
	return &ClashProxyHandler{core: core}
}

func (h *ClashProxyHandler) SetDefaultProbeURL(fn func() string) {
	h.defaultProbeURL = fn
}

func parseClashSingleSegment(escapedPath, prefix string) (string, int) {
	escapedName := strings.TrimPrefix(escapedPath, prefix)
	escapedName = strings.TrimSuffix(escapedName, "/")
	if escapedName == "" || strings.Contains(escapedName, "/") {
		return "", http.StatusNotFound
	}
	name, err := url.PathUnescape(escapedName)
	if err != nil || name == "" || name == "." || name == ".." {
		return "", http.StatusBadRequest
	}
	return name, 0
}

func parseClashDelaySubroute(escapedPath, prefix string) (string, int) {
	if !strings.HasPrefix(escapedPath, prefix) || !strings.HasSuffix(escapedPath, "/delay") {
		return "", http.StatusNotFound
	}
	escapedName := strings.TrimSuffix(strings.TrimPrefix(escapedPath, prefix), "/delay")
	if escapedName == "" || strings.Contains(escapedName, "/") {
		return "", http.StatusNotFound
	}
	name, err := url.PathUnescape(escapedName)
	if err != nil || name == "" || name == "." || name == ".." {
		return "", http.StatusBadRequest
	}
	return name, 0
}

func parseClashDelayQuery(c *gin.Context, fallbackTimeout time.Duration, defaultURLFn func() string) (string, time.Duration, bool) {
	testURL := strings.TrimSpace(c.Query("url"))
	if testURL == "" && defaultURLFn != nil {
		testURL = strings.TrimSpace(defaultURLFn())
	}
	timeout := fallbackTimeout
	if raw := strings.TrimSpace(c.Query("timeout")); raw != "" {
		ms, err := strconv.Atoi(raw)
		if err != nil || ms <= 0 || time.Duration(ms)*time.Millisecond > maxDelayProbeTimeout {
			c.JSON(http.StatusBadRequest, gin.H{"message": "Invalid timeout"})
			return "", 0, false
		}
		timeout = time.Duration(ms) * time.Millisecond
	}
	return testURL, timeout, true
}

func (h *ClashProxyHandler) respondDelayError(c *gin.Context, tag string, err error) {
	logging.Error(tag, "Core delay probe failed: %s", err)
	switch {
	case errors.Is(err, service.ErrCoreOutboundNotFound), errors.Is(err, service.ErrCoreOutboundNotGroup):
		c.JSON(http.StatusNotFound, gin.H{"message": "Resource not found"})
	case errors.Is(err, service.ErrCoreNotReady):
		apiresponse.JSON(c, http.StatusBadGateway, model.ErrorResponse{
			Error: model.APIError{Code: "CLASH_PROXY_ERROR", Message: err.Error()},
		})
	default:
		c.JSON(http.StatusGatewayTimeout, gin.H{"message": err.Error()})
	}
}

func (h *ClashProxyHandler) ProxySubroute(c *gin.Context) {
	name, errStatus := parseClashDelaySubroute(c.Request.URL.EscapedPath(), "/api/v1/clash/proxies/")
	if errStatus != 0 {
		msg := "Resource not found"
		if errStatus == http.StatusBadRequest {
			msg = "Invalid proxy name"
		}
		c.JSON(errStatus, gin.H{"message": msg})
		return
	}
	testURL, timeout, ok := parseClashDelayQuery(c, defaultProxyDelayTimeout, h.defaultProbeURL)
	if !ok {
		return
	}
	delay, err := h.core.ProbeProxyDelay(c.Request.Context(), name, testURL, timeout)
	if err != nil {
		h.respondDelayError(c, "core.proxy_delay", err)
		return
	}
	logging.Info("core.proxy_delay", "Core proxy delay probe succeeded")
	c.JSON(http.StatusOK, gin.H{"delay": delay})
}

func (h *ClashProxyHandler) GroupSubroute(c *gin.Context) {
	groupName, errStatus := parseClashDelaySubroute(c.Request.URL.EscapedPath(), "/api/v1/clash/group/")
	if errStatus != 0 {
		msg := "Resource not found"
		if errStatus == http.StatusBadRequest {
			msg = "Invalid group name"
		}
		c.JSON(errStatus, gin.H{"message": msg})
		return
	}
	testURL, timeout, ok := parseClashDelayQuery(c, defaultGroupDelayTimeout, h.defaultProbeURL)
	if !ok {
		return
	}
	delays, err := h.core.ProbeGroupDelay(c.Request.Context(), groupName, testURL, timeout)
	if err != nil {
		h.respondDelayError(c, "core.group_delay", err)
		return
	}
	logging.Info("core.group_delay", "Core policy group delay probe completed: reachable=%d", len(delays))
	c.JSON(http.StatusOK, delays)
}

func (h *ClashProxyHandler) SelectProxy(c *gin.Context) {
	// Use the original encoded path so a slash inside a group name is not
	// confused with a separator. The Clash route matches a single segment.
	group, errStatus := parseClashSingleSegment(c.Request.URL.EscapedPath(), "/api/v1/clash/proxies/")
	if errStatus != 0 {
		msg := "Resource not found"
		if errStatus == http.StatusBadRequest {
			msg = "Invalid proxy name"
		}
		c.JSON(errStatus, gin.H{"message": msg})
		return
	}
	var req struct {
		Name string `json:"name"`
	}
	if err := json.NewDecoder(http.MaxBytesReader(c.Writer, c.Request.Body, 1<<20)).Decode(&req); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"message": "Body invalid"})
		return
	}
	if err := h.core.SelectProxy(group, req.Name); err != nil {
		logging.Error("core.proxy_selection", "Policy group switch failed: %s", err)
		switch {
		case errors.Is(err, service.ErrCoreOutboundNotFound):
			c.JSON(http.StatusNotFound, gin.H{"message": "Resource not found"})
		case errors.Is(err, service.ErrCoreOutboundNotSelector), errors.Is(err, service.ErrCoreSelectorMember):
			c.JSON(http.StatusBadRequest, gin.H{"message": err.Error()})
		default:
			apiresponse.JSON(c, http.StatusBadGateway, model.ErrorResponse{
				Error: model.APIError{Code: "CLASH_PROXY_ERROR", Message: err.Error()},
			})
		}
		return
	}
	logging.Info("core.proxy_selection", "Core Policy Group Node Switched")
	c.Status(http.StatusNoContent)
}

// Read dispatches the authenticated Ackwrap request to the embedded read
// routes. The separate Clash listener never participates in this request.
func (h *ClashProxyHandler) Read(c *gin.Context) {
	read, err := h.core.ClashReadHandler()
	if err != nil {
		logging.Error("core.clash_read", "%v", err)
		apiresponse.JSON(c, http.StatusBadGateway, model.ErrorResponse{
			Error: model.APIError{Code: "CLASH_PROXY_ERROR", Message: err.Error()},
		})
		return
	}
	request := c.Request
	if !strings.EqualFold(request.Header.Get("Upgrade"), "websocket") {
		// Keep the former HTTP timeout for the streaming GET /traffic as
		// well as the finite snapshots, without buffering either response.
		ctx, cancel := context.WithTimeout(request.Context(), 30*time.Second)
		defer cancel()
		request = request.WithContext(ctx)
		deadline, _ := ctx.Deadline()
		controller := http.NewResponseController(c.Writer)
		if controller.SetWriteDeadline(deadline) == nil {
			defer controller.SetWriteDeadline(time.Time{})
		}
	}
	http.StripPrefix("/api/v1/clash", read).ServeHTTP(c.Writer, request)
}
