package handler

import (
	"context"
	"net"
	"net/http"
	"strings"
	"time"

	"github.com/gin-gonic/gin"
	"github.com/modelcontextprotocol/go-sdk/mcp"

	"github.com/ackwrap/ackrun/internal/mcpserver"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/service"
)

type MCPHandler struct {
	service   *service.MCPService
	transport http.Handler
	requests  chan struct{}
}

func NewMCPHandler(settings *service.MCPService, api http.Handler, apiToken string) *MCPHandler {
	servers := mcpserver.NewAckrunServerSet(api, apiToken)
	transport := mcp.NewStreamableHTTPHandler(func(r *http.Request) *mcp.Server { return servers.ForRequest(r) }, &mcp.StreamableHTTPOptions{Stateless: true, JSONResponse: true})
	return &MCPHandler{service: settings, transport: transport, requests: make(chan struct{}, 16)}
}

func (h *MCPHandler) GetSettings(c *gin.Context) {
	c.Header("Cache-Control", "no-store")
	settings, err := h.service.Settings()
	if err != nil {
		writeMCPError(c, http.StatusInternalServerError, "MCP_SETTINGS_FAILED", "Reading MCP configuration failed")
		return
	}
	c.JSON(http.StatusOK, settings)
}

func (h *MCPHandler) UpdateSettings(c *gin.Context) {
	c.Header("Cache-Control", "no-store")
	if !mcpOriginAllowed(c.Request) {
		writeMCPError(c, http.StatusForbidden, "MCP_ORIGIN_DENIED", "Unable to modify MCP configuration across stations")
		return
	}
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, 4096)
	var request model.MCPSettingsRequest
	if err := c.ShouldBindJSON(&request); err != nil {
		writeMCPError(c, http.StatusBadRequest, "MCP_INVALID", "MCP Configuration Format Invalid")
		return
	}
	settings, err := h.service.UpdateSettings(request)
	if err != nil {
		writeMCPError(c, http.StatusBadRequest, "MCP_SETTINGS_FAILED", err.Error())
		return
	}
	c.JSON(http.StatusOK, settings)
}

func (h *MCPHandler) ServeHTTP(c *gin.Context) {
	c.Header("Cache-Control", "no-store")
	c.Header("X-Content-Type-Options", "nosniff")
	peer, _, err := net.SplitHostPort(c.Request.RemoteAddr)
	if err != nil || !mcpLANAddress(peer) || !mcpHostAllowed(c.Request.Host) || !mcpOriginAllowed(c.Request) {
		writeMCPError(c, http.StatusForbidden, "MCP_LAN_ONLY", "MCP allows access only via this machine or LAN IP")
		return
	}
	for _, header := range []string{"Forwarded", "X-Forwarded-For", "X-Real-IP"} {
		if len(c.Request.Header.Values(header)) != 0 {
			writeMCPError(c, http.StatusForbidden, "MCP_PROXY_DENIED", "Please connect directly to MCP address from LAN")
			return
		}
	}
	if c.Request.URL.RawQuery != "" {
		writeMCPError(c, http.StatusBadRequest, "MCP_INVALID", "MCP address does not accept query parameters, Token please use Authorization Request Header")
		return
	}
	var token string
	authorization := strings.Fields(c.GetHeader("Authorization"))
	if len(c.Request.Header.Values("Authorization")) == 1 && len(authorization) == 2 && strings.EqualFold(authorization[0], "Bearer") {
		token = authorization[1]
	}
	enabled, authenticated, policy, err := h.service.AuthenticateSession(token)
	if err != nil {
		writeMCPError(c, http.StatusServiceUnavailable, "MCP_UNAVAILABLE", "MCP configuration not available for the time being")
		return
	}
	if !enabled {
		writeMCPError(c, http.StatusForbidden, "MCP_DISABLED", "Ackrun MCP is not yet enabled")
		return
	}
	if !authenticated {
		c.Header("WWW-Authenticate", `Bearer realm="ackrun-mcp"`)
		writeMCPError(c, http.StatusUnauthorized, "MCP_UNAUTHORIZED", "Need effective MCP Token")
		return
	}
	select {
	case h.requests <- struct{}{}:
		defer func() { <-h.requests }()
	default:
		writeMCPError(c, http.StatusTooManyRequests, "MCP_BUSY", "MCP Completing Request has reached the limit, please try again later")
		return
	}
	ctx, cancel := context.WithTimeout(c.Request.Context(), 3*time.Minute)
	defer cancel()
	ctx = mcpserver.WithRequestBaseURL(ctx, requestBaseURL(c))
	ctx = mcpserver.WithRequestPolicy(ctx, policy)
	c.Request = c.Request.WithContext(ctx)
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, 2<<20)
	h.transport.ServeHTTP(c.Writer, c.Request)
}
