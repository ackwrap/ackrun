package handler

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"net/url"
	"strings"
	"time"

	"github.com/ackwrap/ackrun/internal/apiresponse"
	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/service"
	"github.com/gin-gonic/gin"
)

type ClashProxyHandler struct {
	core clashRuntime
}

type clashRuntime interface {
	SelectProxy(group, member string) error
	ClashReadHandler() (http.Handler, error)
}

func NewClashProxyHandler(core clashRuntime) *ClashProxyHandler {
	return &ClashProxyHandler{core: core}
}

func (h *ClashProxyHandler) SelectProxy(c *gin.Context) {
	// Use the original encoded path so a slash inside a group name is not
	// confused with a separator. The Clash route matches a single segment.
	escapedName := strings.TrimPrefix(c.Request.URL.EscapedPath(), "/api/v1/clash/proxies/")
	escapedName = strings.TrimSuffix(escapedName, "/")
	if escapedName == "" || strings.Contains(escapedName, "/") {
		c.JSON(http.StatusNotFound, gin.H{"message": "Resource not found"})
		return
	}
	group, err := url.PathUnescape(escapedName)
	if err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"message": "Invalid proxy name"})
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
