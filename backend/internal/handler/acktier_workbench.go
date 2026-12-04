package handler

import (
	"errors"
	"net/http"
	"strconv"
	"strings"

	"github.com/ackwrap/acktier/pkg/client"
	"github.com/gin-gonic/gin"

	"github.com/ackwrap/ackrun/internal/acktier"
	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/service"
)

func (h *CoreHandler) AckTierOverview(c *gin.Context) {
	c.JSON(http.StatusOK, h.singbox.AckTierOverview())
}

func (h *CoreHandler) AckTierPreferences(c *gin.Context) {
	preferences, err := h.singbox.AckTierPreferences()
	if err != nil {
		writeAckTierError(c, http.StatusInternalServerError, "ACKTIER_CONFIG_FAILED", "Could not read AckTier preferences")
		return
	}
	c.JSON(http.StatusOK, preferences)
}

func (h *CoreHandler) SaveAckTierPreferences(c *gin.Context) {
	c.Set(ConfigReconcileContextKey, false)
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, 8192)
	var request struct {
		ServerURL string  `json:"server_url"`
		Hostname  string  `json:"hostname"`
		UDPListen *string `json:"udp_listen"`
	}
	if err := c.ShouldBindJSON(&request); err != nil {
		writeAckTierError(c, http.StatusBadRequest, "INVALID_REQUEST", "Invalid AckTier preferences")
		return
	}
	preferences := acktier.Preferences{ServerURL: request.ServerURL, Hostname: request.Hostname}
	if request.UDPListen != nil {
		preferences.UDPListen = *request.UDPListen
	}
	if err := preferences.Validate(); err != nil {
		writeAckTierError(c, http.StatusBadRequest, "INVALID_REQUEST", err.Error())
		return
	}
	saved, err := h.singbox.SaveAckTierPreferences(preferences, request.UDPListen != nil)
	if err != nil {
		writeAckTierError(c, http.StatusInternalServerError, "ACKTIER_CONFIG_FAILED", "Could not save AckTier preferences")
		return
	}
	c.JSON(http.StatusOK, saved)
}

func (h *CoreHandler) SaveAckTierTransportListeners(c *gin.Context) {
	c.Set(ConfigReconcileContextKey, false)
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, 4096)
	var request struct {
		UDP    *string `json:"udp" binding:"required"`
		HY2    *string `json:"hy2" binding:"required"`
		AnyTLS *string `json:"anytls" binding:"required"`
		TCP    *string `json:"tcp" binding:"required"`
	}
	if err := c.ShouldBindJSON(&request); err != nil {
		writeAckTierError(c, http.StatusBadRequest, "INVALID_REQUEST", "All AckTier transport listener settings are required")
		return
	}
	listeners := client.TransportListeners{
		UDP: strings.TrimSpace(*request.UDP), HY2: strings.TrimSpace(*request.HY2),
		AnyTLS: strings.TrimSpace(*request.AnyTLS), TCP: strings.TrimSpace(*request.TCP),
	}
	if err := listeners.Validate(); err != nil {
		writeAckTierError(c, http.StatusBadRequest, "INVALID_REQUEST", err.Error())
		return
	}
	if err := h.singbox.SaveAckTierTransportListeners(listeners); err != nil {
		logging.Error("core.acktier", "Could not save AckTier transport listeners")
		writeAckTierError(c, http.StatusInternalServerError, "ACKTIER_CONFIG_FAILED", "Could not save AckTier transport listeners")
		return
	}
	c.JSON(http.StatusOK, gin.H{"ok": true})
}

func (h *CoreHandler) DeleteAckTierEnrollment(c *gin.Context) {
	c.Set(ConfigReconcileContextKey, false)
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, 1024)
	var request struct {
		Confirm bool `json:"confirm"`
	}
	if err := c.ShouldBindJSON(&request); err != nil || !request.Confirm {
		writeAckTierError(c, http.StatusBadRequest, "INVALID_REQUEST", "Deleting local AckTier enrollment requires confirmation")
		return
	}
	switch err := h.singbox.DeleteAckTierEnrollment(); {
	case err == nil:
		c.JSON(http.StatusOK, gin.H{"ok": true})
	case errors.Is(err, acktier.ErrUnsupported):
		writeAckTierError(c, http.StatusNotImplemented, "ACKTIER_UNSUPPORTED", err.Error())
	case errors.Is(err, service.ErrAckTierShuttingDown):
		writeAckTierError(c, http.StatusConflict, "ACKTIER_CORE_CONFLICT", err.Error())
	default:
		logging.Error("core.acktier", "Could not finish deleting local AckTier enrollment")
		writeAckTierError(c, http.StatusInternalServerError, "ACKTIER_ENROLLMENT_DELETE_FAILED", "Could not finish deleting local AckTier enrollment")
	}
}

func (h *CoreHandler) AckTierPing(c *gin.Context) {
	c.Set(ConfigReconcileContextKey, false)
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, 2048)
	var request struct {
		Target string `json:"target"`
	}
	if err := c.ShouldBindJSON(&request); err != nil {
		writeAckTierError(c, http.StatusBadRequest, "INVALID_REQUEST", "Invalid AckTier ping target")
		return
	}
	target := strings.TrimSpace(request.Target)
	if target == "" || len(target) > 253 {
		writeAckTierError(c, http.StatusBadRequest, "INVALID_REQUEST", "Invalid AckTier ping target")
		return
	}
	result, err := h.singbox.AckTierPing(c.Request.Context(), target)
	writeAckTierDiagnostic(c, result, err)
}

func (h *CoreHandler) AckTierNetCheck(c *gin.Context) {
	c.Set(ConfigReconcileContextKey, false)
	result, err := h.singbox.AckTierNetCheck(c.Request.Context())
	writeAckTierDiagnostic(c, result, err)
}

func (h *CoreHandler) AckTierLookupDNS(c *gin.Context) {
	name := strings.TrimSpace(c.Query("name"))
	if name == "" || len(name) > 253 {
		writeAckTierError(c, http.StatusBadRequest, "INVALID_REQUEST", "Invalid AckTier DNS name")
		return
	}
	result, err := h.singbox.AckTierLookupDNS(name)
	writeAckTierDiagnostic(c, result, err)
}

func (h *CoreHandler) AckTierRefreshNetwork(c *gin.Context) {
	c.Set(ConfigReconcileContextKey, false)
	writeAckTierDiagnostic(c, gin.H{"ok": true}, h.singbox.AckTierRefreshNetwork())
}

func (h *CoreHandler) AckTierLogs(c *gin.Context) {
	limit, err := strconv.Atoi(c.DefaultQuery("limit", "140"))
	if err != nil || limit < 1 || limit > 500 {
		writeAckTierError(c, http.StatusBadRequest, "INVALID_REQUEST", "AckTier log limit must be between 1 and 500")
		return
	}
	c.JSON(http.StatusOK, gin.H{"logs": h.singbox.AckTierLogs(limit)})
}

func writeAckTierDiagnostic(c *gin.Context, value any, err error) {
	switch {
	case err == nil:
		c.JSON(http.StatusOK, value)
	case errors.Is(err, acktier.ErrNotAuthorized):
		writeAckTierError(c, http.StatusConflict, "ACKTIER_NOT_AUTHORIZED", err.Error())
	case errors.Is(err, acktier.ErrUnsupported):
		writeAckTierError(c, http.StatusNotImplemented, "ACKTIER_UNSUPPORTED", err.Error())
	default:
		writeAckTierError(c, http.StatusBadGateway, "ACKTIER_DIAGNOSTIC_FAILED", err.Error())
	}
}
