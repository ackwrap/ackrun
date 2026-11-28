package handler

import (
	"errors"
	"net/http"
	"strconv"
	"strings"

	"github.com/gin-gonic/gin"

	"github.com/ackwrap/ackrun/internal/apiresponse"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/service"
)

const (
	maxSSHCredentialRequestBody = 512 << 10
	maxSSHHostRequestBody       = 64 << 10
	maxSSHHostImportRequestBody = 2 << 20
)

type SSHHostHandler struct {
	service *service.SSHHostService
}

func NewSSHHostHandler(service *service.SSHHostService) *SSHHostHandler {
	return &SSHHostHandler{service: service}
}

func (h *SSHHostHandler) ListHosts(c *gin.Context) {
	c.Header("Cache-Control", "no-store")
	items, err := h.service.ListHosts()
	if err != nil {
		writeSSHError(c, err)
		return
	}
	c.JSON(http.StatusOK, items)
}

func (h *SSHHostHandler) GetHost(c *gin.Context) {
	c.Header("Cache-Control", "no-store")
	id, ok := parseSSHID(c)
	if !ok {
		return
	}
	item, err := h.service.GetHost(id)
	if err != nil {
		writeSSHError(c, err)
		return
	}
	c.JSON(http.StatusOK, item)
}

func (h *SSHHostHandler) CreateHost(c *gin.Context) {
	c.Header("Cache-Control", "no-store")
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, maxSSHHostRequestBody)
	var request model.SSHHostRequest
	if err := c.ShouldBindJSON(&request); err != nil {
		writeSSHInvalidRequest(c, err)
		return
	}
	item, err := h.service.CreateHost(request)
	if err != nil {
		writeSSHError(c, err)
		return
	}
	c.JSON(http.StatusOK, item)
}

func (h *SSHHostHandler) UpdateHost(c *gin.Context) {
	c.Header("Cache-Control", "no-store")
	id, ok := parseSSHID(c)
	if !ok {
		return
	}
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, maxSSHHostRequestBody)
	var request model.SSHHostRequest
	if err := c.ShouldBindJSON(&request); err != nil {
		writeSSHInvalidRequest(c, err)
		return
	}
	item, err := h.service.UpdateHost(id, request)
	if err != nil {
		writeSSHError(c, err)
		return
	}
	c.JSON(http.StatusOK, item)
}

func (h *SSHHostHandler) DeleteHost(c *gin.Context) {
	id, ok := parseSSHID(c)
	if !ok {
		return
	}
	if err := h.service.DeleteHost(id); err != nil {
		writeSSHError(c, err)
		return
	}
	apiresponse.JSON(c, http.StatusOK, model.ActionResponse{Success: true, Message: "SSH host deleted"})
}

func (h *SSHHostHandler) ShareHost(c *gin.Context) {
	id, ok := parseSSHID(c)
	if !ok {
		return
	}
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, maxSSHHostRequestBody)
	var request model.SSHHostShareRequest
	if err := c.ShouldBindJSON(&request); err != nil {
		writeSSHInvalidRequest(c, err)
		return
	}
	result, err := h.service.ShareHost(id, request.Password)
	if err != nil {
		writeSSHError(c, err)
		return
	}
	c.Header("Cache-Control", "no-store")
	c.JSON(http.StatusOK, result)
}

func (h *SSHHostHandler) ShareHosts(c *gin.Context) {
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, maxSSHHostRequestBody)
	var request model.SSHHostsShareRequest
	if err := c.ShouldBindJSON(&request); err != nil {
		writeSSHInvalidRequest(c, err)
		return
	}
	result, err := h.service.ShareHosts(request.HostIDs, request.Password)
	if err != nil {
		writeSSHError(c, err)
		return
	}
	c.Header("Cache-Control", "no-store")
	c.JSON(http.StatusOK, result)
}

func (h *SSHHostHandler) ImportHost(c *gin.Context) {
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, maxSSHHostImportRequestBody)
	var request model.SSHHostImportRequest
	if err := c.ShouldBindJSON(&request); err != nil {
		writeSSHInvalidRequest(c, err)
		return
	}
	result, err := h.service.ImportHost(request)
	if err != nil {
		writeSSHError(c, err)
		return
	}
	c.Header("Cache-Control", "no-store")
	c.JSON(http.StatusOK, result)
}

func (h *SSHHostHandler) TestHost(c *gin.Context) {
	id, ok := parseSSHID(c)
	if !ok {
		return
	}
	result, err := h.service.TestHost(c.Request.Context(), id)
	if err != nil {
		writeSSHError(c, err)
		return
	}
	c.JSON(http.StatusOK, result)
}

func (h *SSHHostHandler) CreateSession(c *gin.Context) {
	id, ok := parseSSHID(c)
	if !ok {
		return
	}
	var request model.SSHSessionCreateRequest
	if err := c.ShouldBindJSON(&request); err != nil {
		writeSSHInvalidRequest(c, err)
		return
	}
	result, err := h.service.CreateSession(c.Request.Context(), id, request)
	if err != nil {
		writeSSHError(c, err)
		return
	}
	c.JSON(http.StatusOK, result)
}

func (h *SSHHostHandler) DeleteSession(c *gin.Context) {
	sessionID := c.Param("sessionID")
	if sessionID == "" {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "SSH_SESSION_INVALID", Message: "Invalid SSH session ID"}})
		return
	}
	if err := h.service.CloseSession(sessionID); err != nil {
		writeSSHError(c, err)
		return
	}
	apiresponse.JSON(c, http.StatusOK, model.ActionResponse{Success: true, Message: "SSH session closed"})
}

func (h *SSHHostHandler) GetHostKey(c *gin.Context) {
	id, ok := parseSSHID(c)
	if !ok {
		return
	}
	item, err := h.service.GetHostKey(id)
	if err != nil {
		writeSSHError(c, err)
		return
	}
	if item == nil {
		apiresponse.JSON(c, http.StatusNotFound, model.ErrorResponse{Error: model.APIError{Code: "SSH_HOST_KEY_NOT_TRUSTED", Message: "The SSH host key is not trusted yet"}})
		return
	}
	c.JSON(http.StatusOK, item)
}

func (h *SSHHostHandler) TrustHostKey(c *gin.Context) {
	h.updateHostKey(c, false)
}

func (h *SSHHostHandler) RotateHostKey(c *gin.Context) {
	h.updateHostKey(c, true)
}

func (h *SSHHostHandler) updateHostKey(c *gin.Context, rotate bool) {
	id, ok := parseSSHID(c)
	if !ok {
		return
	}
	var request model.SSHHostKeyTrustRequest
	if err := c.ShouldBindJSON(&request); err != nil {
		writeSSHInvalidRequest(c, err)
		return
	}
	item, err := h.service.TrustHostKey(id, request, rotate)
	if err != nil {
		writeSSHError(c, err)
		return
	}
	c.JSON(http.StatusOK, item)
}

func (h *SSHHostHandler) DeleteHostKey(c *gin.Context) {
	id, ok := parseSSHID(c)
	if !ok {
		return
	}
	if err := h.service.DeleteHostKey(id); err != nil {
		writeSSHError(c, err)
		return
	}
	apiresponse.JSON(c, http.StatusOK, model.ActionResponse{Success: true, Message: "SSH host key trust deleted"})
}

func (h *SSHHostHandler) ListCredentials(c *gin.Context) {
	items, err := h.service.ListCredentials()
	if err != nil {
		writeSSHError(c, err)
		return
	}
	c.JSON(http.StatusOK, items)
}

func (h *SSHHostHandler) RevealCredentialPassword(c *gin.Context) {
	site := c.GetHeader("Sec-Fetch-Site")
	secure := c.Request.TLS != nil || strings.EqualFold(c.GetHeader("X-Forwarded-Proto"), "https")
	if (site != "" && site != "same-origin") || !sameOriginAllowed(c.Request, secure) {
		apiresponse.JSON(c, http.StatusForbidden, model.ErrorResponse{Error: model.APIError{
			Code:    "SSH_CREDENTIAL_REVEAL_FORBIDDEN",
			Message: "Viewing saved SSH passwords requires a same-origin request",
		}})
		return
	}
	id, ok := parseSSHID(c)
	if !ok {
		return
	}
	password, err := h.service.RevealCredentialPassword(id)
	if err != nil {
		writeSSHError(c, err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"password": password})
}

func (h *SSHHostHandler) CreateCredential(c *gin.Context) {
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, maxSSHCredentialRequestBody)
	var request model.SSHCredentialRequest
	if err := c.ShouldBindJSON(&request); err != nil {
		writeSSHInvalidRequest(c, err)
		return
	}
	item, err := h.service.CreateCredential(request)
	if err != nil {
		writeSSHError(c, err)
		return
	}
	c.JSON(http.StatusOK, item)
}

func (h *SSHHostHandler) UpdateCredential(c *gin.Context) {
	id, ok := parseSSHID(c)
	if !ok {
		return
	}
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, maxSSHCredentialRequestBody)
	var request model.SSHCredentialRequest
	if err := c.ShouldBindJSON(&request); err != nil {
		writeSSHInvalidRequest(c, err)
		return
	}
	item, err := h.service.UpdateCredential(id, request)
	if err != nil {
		writeSSHError(c, err)
		return
	}
	c.JSON(http.StatusOK, item)
}

func (h *SSHHostHandler) DeleteCredential(c *gin.Context) {
	id, ok := parseSSHID(c)
	if !ok {
		return
	}
	if err := h.service.DeleteCredential(id); err != nil {
		writeSSHError(c, err)
		return
	}
	apiresponse.JSON(c, http.StatusOK, model.ActionResponse{Success: true, Message: "SSH credential deleted"})
}

func parseSSHID(c *gin.Context) (int64, bool) {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil || id <= 0 {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "INVALID_ID", Message: "Invalid SSH resource ID"}})
		return 0, false
	}
	return id, true
}

func writeSSHInvalidRequest(c *gin.Context, err error) {
	var maxBytesError *http.MaxBytesError
	if errors.As(err, &maxBytesError) {
		apiresponse.JSON(c, http.StatusRequestEntityTooLarge, model.ErrorResponse{Error: model.APIError{Code: "SSH_REQUEST_TOO_LARGE", Message: "The SSH request is too large"}})
		return
	}
	apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "INVALID_REQUEST", Message: err.Error()}})
}

func writeSSHError(c *gin.Context, err error) {
	status := http.StatusInternalServerError
	apiError := model.APIError{Code: "SSH_INTERNAL_ERROR", Message: "The SSH operation failed"}
	var serviceError *service.SSHServiceError
	if !errors.As(err, &serviceError) {
		apiresponse.JSON(c, status, model.ErrorResponse{Error: apiError})
		return
	}
	apiError.Code, apiError.Message, apiError.Details = serviceError.Code, serviceError.Message, serviceError.Details
	switch serviceError.Code {
	case "SSH_HOST_NOT_FOUND", "SSH_CREDENTIAL_NOT_FOUND", "SSH_NODE_EXPOSURE_NOT_FOUND", "SSH_SFTP_NOT_FOUND":
		status = http.StatusNotFound
	case "SSH_SESSION_NOT_FOUND":
		status = http.StatusNotFound
	case "SSH_HOST_KEY_UNKNOWN", "SSH_HOST_KEY_CHANGED", "SSH_HOST_KEY_CHALLENGE_INVALID",
		"SSH_HOST_KEY_ALREADY_TRUSTED", "SSH_HOST_KEY_NOT_TRUSTED", "SSH_RESOURCE_IN_USE", "SSH_NAME_CONFLICT",
		"SSH_SFTP_EXISTS", "SSH_SFTP_CONFLICT", "SSH_SINGBOX_CONFIG_CONFLICT", "SSH_SINGBOX_NOT_INSTALLED",
		"SSH_MCP_FILE_EXISTS":
		status = http.StatusConflict
	case "SSH_SFTP_TEXT_TOO_LARGE":
		status = http.StatusRequestEntityTooLarge
	case "SSH_SHARE_TOO_LARGE":
		status = http.StatusRequestEntityTooLarge
	case "SSH_SFTP_BINARY", "SSH_MCP_CHECKSUM_MISMATCH":
		status = http.StatusUnprocessableEntity
	case "SSH_CONNECT_TIMEOUT":
		status = http.StatusGatewayTimeout
	case "SSH_MONITOR_TIMEOUT":
		status = http.StatusGatewayTimeout
	case "SSH_SESSION_LIMIT", "SSH_MONITOR_BUSY", "SSH_SINGBOX_DEPLOY_BUSY":
		status = http.StatusTooManyRequests
	case "SSH_MCP_BUSY":
		status = http.StatusTooManyRequests
	case "SSH_MCP_UPLOAD_INVALID":
		status = http.StatusUnauthorized
	case "SSH_MCP_UPLOAD_EXPIRED":
		status = http.StatusGone
	case "SSH_MCP_DISABLED", "SSH_MCP_LOCAL_DISABLED":
		status = http.StatusForbidden
	case "SSH_SFTP_PERMISSION_DENIED":
		status = http.StatusForbidden
	case "SSH_HOST_DISABLED", "SSH_NODE_EXPOSURE_DISABLED", "SSH_NODE_EXPOSURE_UNAVAILABLE",
		"SSH_CORE_NOT_RUNNING", "SSH_PROXY_CONNECT_FAILED", "SSH_PROXY_AUTH_FAILED",
		"SSH_CONNECT_FAILED", "SSH_CONNECT_CANCELLED", "SSH_AUTH_FAILED", "SSH_HANDSHAKE_FAILED",
		"SSH_SESSION_OPEN_FAILED", "SSH_SESSION_OPEN_TIMEOUT", "SSH_SFTP_UNAVAILABLE",
		"SSH_SFTP_UNSUPPORTED", "SSH_SFTP_FAILED", "SSH_MONITOR_UNAVAILABLE", "SSH_MONITOR_UNSUPPORTED",
		"SSH_SINGBOX_PREFLIGHT_FAILED", "SSH_SINGBOX_INSTALL_FAILED", "SSH_SINGBOX_DEPLOY_FAILED",
		"SSH_MCP_SFTP_FAILED", "SSH_MCP_SFTP_UNSUPPORTED", "SSH_MCP_SOURCE_FAILED", "SSH_MCP_TRANSFER_FAILED":
		status = http.StatusBadGateway
	case "SSH_HOST_INVALID", "SSH_CREDENTIAL_INVALID", "SSH_REFERENCE_INVALID", "SSH_SFTP_INVALID_PATH",
		"SSH_SHARE_INVALID", "SSH_SHARE_PASSWORD_INVALID", "SSH_SHARE_DECRYPT_FAILED",
		"SSH_SINGBOX_ROOT_REQUIRED", "SSH_SINGBOX_CONFIG_INVALID", "SSH_MCP_INVALID", "SSH_MCP_TRANSFER_INCOMPLETE":
		status = http.StatusBadRequest
	case "SSH_SINGBOX_INSTALL_TIMEOUT", "SSH_SINGBOX_DEPLOY_TIMEOUT", "SSH_MCP_CANCELLED":
		status = http.StatusGatewayTimeout
	}
	apiresponse.JSON(c, status, model.ErrorResponse{Error: apiError})
}
