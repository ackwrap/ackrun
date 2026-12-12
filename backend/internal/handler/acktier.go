package handler

import (
	"errors"
	"net/http"

	"github.com/gin-gonic/gin"

	"github.com/ackwrap/ackrun/internal/acktier"
	"github.com/ackwrap/ackrun/internal/apiresponse"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/service"
)

func (h *CoreHandler) AckTierStatus(c *gin.Context) {
	c.Header("Cache-Control", "no-store")
	c.JSON(http.StatusOK, h.singbox.AckTierStatus())
}

func (h *CoreHandler) StartAckTier(c *gin.Context) {
	var cfg acktier.Config
	if err := c.ShouldBindJSON(&cfg); err != nil {
		writeAckTierError(c, http.StatusBadRequest, "INVALID_REQUEST", "The AckTier request body must be a JSON object")
		return
	}
	status, err := h.singbox.StartAckTier(c.Request.Context(), cfg)
	switch {
	case err == nil:
		c.Set(ConfigReconcileContextKey, false)
		c.JSON(http.StatusOK, status)
	case errors.Is(err, service.ErrInvalidAckTierConfig):
		writeAckTierError(c, http.StatusBadRequest, "INVALID_REQUEST", err.Error())
	case errors.Is(err, acktier.ErrP2PConflict):
		writeAckTierP2PError(c, err)
	case errors.Is(err, acktier.ErrUnsupported):
		writeAckTierError(c, http.StatusNotImplemented, "ACKTIER_UNSUPPORTED", err.Error())
	case errors.Is(err, service.ErrAckTierShuttingDown):
		writeAckTierError(c, http.StatusConflict, "ACKTIER_CORE_CONFLICT", err.Error())
	case errors.Is(err, acktier.ErrAwaitingAuthorization):
		writeAckTierError(c, http.StatusConflict, "ACKTIER_AWAITING_OWNER", err.Error())
	default:
		writeAckTierError(c, http.StatusInternalServerError, "ACKTIER_START_FAILED", err.Error())
	}
}

func (h *CoreHandler) StopAckTier(c *gin.Context) {
	if err := h.singbox.StopAckTier(); err != nil {
		writeAckTierError(c, http.StatusInternalServerError, "ACKTIER_STOP_FAILED", err.Error())
		return
	}
	c.Set(ConfigReconcileContextKey, false)
	c.JSON(http.StatusOK, h.singbox.AckTierStatus())
}

func writeAckTierError(c *gin.Context, status int, code, message string) {
	apiresponse.JSON(c, status, model.ErrorResponse{Error: model.APIError{Code: code, Message: message}})
}
