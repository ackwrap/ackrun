package handler

import (
	"context"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"strings"
	"sync"

	"github.com/gin-gonic/gin"
	"github.com/modelcontextprotocol/go-sdk/mcp"

	"github.com/ackwrap/ackrun/internal/apiresponse"
	"github.com/ackwrap/ackrun/internal/mcpserver"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/service"
)

const sshMCPMaxRequests = 32

type SSHMCPHandler struct {
	service   *service.SSHMCPService
	hosts     *service.SSHHostService
	transport http.Handler
	requests  chan struct{}
}

func NewSSHMCPHandler(settings *service.SSHMCPService, hosts *service.SSHHostService) *SSHMCPHandler {
	shared := sshMCPTransport(hosts, settings, false)
	transport := shared
	if service.SSHMCPDesktopUploadSupported {
		desktop := sshMCPTransport(hosts, settings, true)
		transport = http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if sshMCPDirectLoopback(r) {
				desktop.ServeHTTP(w, r)
				return
			}
			shared.ServeHTTP(w, r)
		})
	}
	return &SSHMCPHandler{service: settings, hosts: hosts, transport: transport, requests: make(chan struct{}, sshMCPMaxRequests)}
}

func sshMCPTransport(hosts *service.SSHHostService, settings *service.SSHMCPService, desktop bool) http.Handler {
	server := sync.OnceValue(func() *mcp.Server { return mcpserver.NewSSHServer(hosts, settings, desktop) })
	return mcp.NewStreamableHTTPHandler(func(*http.Request) *mcp.Server { return server() }, &mcp.StreamableHTTPOptions{Stateless: true, JSONResponse: true})
}

func sshMCPDirectLoopback(request *http.Request) bool {
	peer, _, err := net.SplitHostPort(request.RemoteAddr)
	if err != nil || !mcpLoopbackIP(peer) {
		return false
	}
	host := mcpAuthorityHost(request.Host)
	return strings.EqualFold(host, "localhost") || mcpLoopbackIP(strings.Trim(host, "[]"))
}

func mcpLoopbackIP(host string) bool {
	address, err := netip.ParseAddr(host)
	return err == nil && address.Unmap().IsLoopback()
}

func (h *SSHMCPHandler) GetSettings(c *gin.Context) {
	c.Header("Cache-Control", "no-store")
	settings, err := h.service.Settings()
	if err != nil {
		writeMCPError(c, http.StatusInternalServerError, "SSH_MCP_SETTINGS_FAILED", "Reading MCP configuration failed")
		return
	}
	c.JSON(http.StatusOK, settings)
}

func (h *SSHMCPHandler) UpdateSettings(c *gin.Context) {
	c.Header("Cache-Control", "no-store")
	if !mcpOriginAllowed(c.Request) {
		writeMCPError(c, http.StatusForbidden, "SSH_MCP_ORIGIN_DENIED", "Unable to modify MCP configuration across stations")
		return
	}
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, 4096)
	var request model.SSHMCPSettingsRequest
	if err := c.ShouldBindJSON(&request); err != nil {
		writeMCPError(c, http.StatusBadRequest, "SSH_MCP_INVALID", "MCP Configuration Format Invalid")
		return
	}
	settings, err := h.service.UpdateSettings(request)
	if err != nil {
		writeMCPError(c, http.StatusBadRequest, "SSH_MCP_SETTINGS_FAILED", err.Error())
		return
	}
	c.JSON(http.StatusOK, settings)
}

func (h *SSHMCPHandler) ServeHTTP(c *gin.Context) {
	h.withAuthorizedRequest(c, func() {
		scheme := "http"
		if c.Request.TLS != nil {
			scheme = "https"
		}
		ctx := mcpserver.WithRequestBaseURL(c.Request.Context(), scheme+"://"+c.Request.Host)
		c.Request = c.Request.WithContext(ctx)
		c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, 2<<20)
		h.transport.ServeHTTP(c.Writer, c.Request)
	})
}

func (h *SSHMCPHandler) withAuthorizedRequest(c *gin.Context, run func()) {
	if !allowSSHMCPRequest(c) {
		return
	}
	token := sshMCPBearer(c)
	enabled, authenticated, err := h.service.Authenticate(token)
	if err != nil {
		writeMCPError(c, http.StatusServiceUnavailable, "SSH_MCP_UNAVAILABLE", "MCP configuration not available for the time being")
		return
	}
	if !enabled {
		writeMCPError(c, http.StatusForbidden, "SSH_MCP_DISABLED", "SSH MCP not enabled")
		return
	}
	if !authenticated {
		c.Header("WWW-Authenticate", `Bearer realm="ackwrap-ssh-mcp"`)
		writeMCPError(c, http.StatusUnauthorized, "SSH_MCP_UNAUTHORIZED", "Need effective MCP Token")
		return
	}
	h.withRequestSlot(c, run)
}

func allowSSHMCPRequest(c *gin.Context) bool {
	c.Header("Cache-Control", "no-store")
	c.Header("X-Content-Type-Options", "nosniff")
	peer, _, err := net.SplitHostPort(c.Request.RemoteAddr)
	if err != nil || !mcpLANAddress(peer) || !mcpHostAllowed(c.Request.Host) || !mcpOriginAllowed(c.Request) {
		writeMCPError(c, http.StatusForbidden, "SSH_MCP_LAN_ONLY", "MCP allows access only via this machine or LAN IP")
		return false
	}
	for _, header := range []string{"Forwarded", "X-Forwarded-For", "X-Real-IP"} {
		if len(c.Request.Header.Values(header)) != 0 {
			writeMCPError(c, http.StatusForbidden, "SSH_MCP_PROXY_DENIED", "Please connect directly to MCP address from LAN")
			return false
		}
	}
	if c.Request.URL.RawQuery != "" {
		writeMCPError(c, http.StatusBadRequest, "SSH_MCP_INVALID", "MCP address does not accept query parameters, Token please use Authorization Request Header")
		return false
	}
	return true
}

func sshMCPBearer(c *gin.Context) string {
	authorization := strings.Fields(c.GetHeader("Authorization"))
	if len(c.Request.Header.Values("Authorization")) == 1 && len(authorization) == 2 && strings.EqualFold(authorization[0], "Bearer") {
		return authorization[1]
	}
	return ""
}

func (h *SSHMCPHandler) withRequestSlot(c *gin.Context, run func()) {
	select {
	case h.requests <- struct{}{}:
		defer func() { <-h.requests }()
	default:
		writeMCPError(c, http.StatusTooManyRequests, "SSH_MCP_BUSY", "MCP Completing Request has reached the limit, please try again later")
		return
	}
	ctx, cancel := context.WithTimeout(c.Request.Context(), service.SSHMCPTransferTimeout)
	defer cancel()
	c.Request = c.Request.WithContext(ctx)
	run()
}

func mcpLANAddress(host string) bool {
	address, err := netip.ParseAddr(host)
	if err != nil {
		return false
	}
	address = address.Unmap()
	return address.IsLoopback() || address.IsPrivate() || address.IsLinkLocalUnicast()
}

func mcpHostAllowed(authority string) bool {
	host := mcpAuthorityHost(authority)
	return strings.EqualFold(host, "localhost") || mcpLANAddress(strings.Trim(host, "[]"))
}

func mcpAuthorityHost(authority string) string {
	host := authority
	if value, _, err := net.SplitHostPort(authority); err == nil {
		host = value
	}
	return host
}

func mcpOriginAllowed(request *http.Request) bool {
	return sameOriginAllowed(request, request.TLS != nil)
}

func sameOriginAllowed(request *http.Request, secure bool) bool {
	origins := request.Header.Values("Origin")
	if len(origins) == 0 {
		return true
	}
	if len(origins) != 1 {
		return false
	}
	origin, err := url.Parse(origins[0])
	scheme := "http"
	if secure {
		scheme = "https"
	}
	return err == nil && origin.Scheme == scheme && strings.EqualFold(origin.Host, request.Host) && origin.User == nil && origin.Path == "" && origin.RawQuery == "" && origin.Fragment == ""
}

func writeMCPError(c *gin.Context, status int, code, message string) {
	apiresponse.AbortJSON(c, status, model.ErrorResponse{Error: model.APIError{Code: code, Message: message}})
}
