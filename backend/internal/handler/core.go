package handler

import (
	"errors"
	"net"
	"net/http"

	"github.com/gin-gonic/gin"

	"github.com/ackwrap/ackrun/internal/apiresponse"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/service"
)

type CoreHandler struct {
	singbox    *service.SingboxService
	reconciler *service.ConfigReconcileService
}

func NewCoreHandler(s *service.SingboxService) *CoreHandler {
	return &CoreHandler{singbox: s}
}

func (h *CoreHandler) Start(c *gin.Context) {
	var resp *model.ActionResponse
	var err error
	if h.reconciler != nil {
		resp, err = h.reconciler.Start(h.singbox)
	} else {
		resp, err = h.singbox.Start()
	}
	if err != nil {
		if errors.Is(err, service.ErrConfigConfirmation) || errors.Is(err, service.ErrStaleConfirmation) {
			apiresponse.JSON(c, http.StatusConflict, model.ErrorResponse{Error: model.APIError{Code: "CONFIG_CONFIRMATION_REQUIRED", Message: err.Error()}})
			return
		}
		if respondMissingNodes(c, err) {
			return
		}
		apiresponse.JSON(c, http.StatusInternalServerError, model.ErrorResponse{
			Error: model.APIError{Code: "CORE_START_FAILED", Message: err.Error()},
		})
		return
	}
	apiresponse.JSON(c, http.StatusOK, resp)
}

func (h *CoreHandler) Stop(c *gin.Context) {
	resp, err := h.singbox.Stop()
	if err != nil {
		apiresponse.JSON(c, http.StatusInternalServerError, model.ErrorResponse{
			Error: model.APIError{Code: "CORE_STOP_FAILED", Message: err.Error()},
		})
		return
	}
	apiresponse.JSON(c, http.StatusOK, resp)
}

func (h *CoreHandler) Restart(c *gin.Context) {
	var resp *model.ActionResponse
	var err error
	if h.reconciler != nil {
		resp, err = h.reconciler.Restart(h.singbox)
	} else {
		resp, err = h.singbox.Restart()
	}
	if errors.Is(err, service.ErrStaleConfirmation) || errors.Is(err, service.ErrConfigConfirmation) {
		apiresponse.JSON(c, http.StatusConflict, model.ErrorResponse{Error: model.APIError{Code: "CONFIG_REVIEW_CHANGED", Message: "Configuration changed, review again"}})
		return
	}
	if err != nil {
		apiresponse.JSON(c, http.StatusInternalServerError, model.ErrorResponse{
			Error: model.APIError{Code: "CORE_RESTART_FAILED", Message: err.Error()},
		})
		return
	}
	apiresponse.JSON(c, http.StatusOK, resp)
}

func (h *CoreHandler) ReloadConfig(c *gin.Context) {
	var resp *model.ActionResponse
	var err error
	if h.reconciler != nil {
		resp, err = h.reconciler.ReloadSelected()
	} else {
		resp, err = h.singbox.ReloadConfig()
	}
	if errors.Is(err, service.ErrConfigConfirmation) {
		apiresponse.JSON(c, http.StatusConflict, model.ErrorResponse{Error: model.APIError{Code: "CONFIG_CONFIRMATION_REQUIRED", Message: err.Error()}})
		return
	}
	if err != nil {
		apiresponse.JSON(c, http.StatusInternalServerError, model.ErrorResponse{
			Error: model.APIError{Code: "CORE_RELOAD_CONFIG_FAILED", Message: err.Error()},
		})
		return
	}
	apiresponse.JSON(c, http.StatusOK, resp)
}

func (h *CoreHandler) GetLocalTrafficProtection(c *gin.Context) {
	c.JSON(http.StatusOK, h.singbox.LocalTrafficProtection())
}

func (h *CoreHandler) SetLocalTrafficProtection(c *gin.Context) {
	host, _, err := net.SplitHostPort(c.Request.RemoteAddr)
	if err != nil || !net.ParseIP(host).IsLoopback() {
		apiresponse.JSON(c, http.StatusForbidden, model.ErrorResponse{
			Error: model.APIError{Code: "LOCAL_TRAFFIC_PROTECTION_LOCAL_ONLY", Message: "Change local traffic protection using the local management address"},
		})
		return
	}
	var request struct {
		Enabled *bool `json:"enabled"`
	}
	if err := c.ShouldBindJSON(&request); err != nil || request.Enabled == nil {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{
			Error: model.APIError{Code: "INVALID_LOCAL_TRAFFIC_PROTECTION", Message: "Specify whether local traffic protection is enabled"},
		})
		return
	}
	status, err := h.singbox.SetLocalTrafficProtection(*request.Enabled)
	if err != nil {
		apiresponse.JSON(c, http.StatusConflict, model.ErrorResponse{
			Error: model.APIError{Code: "LOCAL_TRAFFIC_PROTECTION_FAILED", Message: err.Error()},
		})
		return
	}
	c.JSON(http.StatusOK, status)
}

func (h *CoreHandler) SetConfigReconciler(svc *service.ConfigReconcileService) { h.reconciler = svc }

func (h *CoreHandler) reconciliationAvailable(c *gin.Context) bool {
	if h.reconciler != nil {
		return true
	}
	apiresponse.JSON(c, http.StatusServiceUnavailable, model.ErrorResponse{Error: model.APIError{Code: "CONFIG_RECONCILE_UNAVAILABLE", Message: "Configuration reconciliation is unavailable"}})
	return false
}

func (h *CoreHandler) ConfigReconcile(c *gin.Context) {
	if !h.reconciliationAvailable(c) {
		return
	}
	apiresponse.JSON(c, http.StatusOK, h.reconciler.State())
}

func (h *CoreHandler) ResolveConfig(c *gin.Context) {
	if !h.reconciliationAvailable(c) {
		return
	}
	var req struct {
		Revision string `json:"revision"`
	}
	if err := c.ShouldBindJSON(&req); err != nil {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "CONFIG_INVALID", Message: "Invalid confirmation request"}})
		return
	}
	state, err := h.reconciler.Resolve(req.Revision)
	if errors.Is(err, service.ErrStaleConfirmation) || (req.Revision != "" && errors.Is(err, service.ErrConfigConfirmation)) {
		apiresponse.JSON(c, http.StatusConflict, model.ErrorResponse{Error: model.APIError{Code: "CONFIG_REVIEW_CHANGED", Message: "Configuration changed, review again"}})
		return
	}
	if err != nil && state.ProxyMode != "" {
		apiresponse.JSON(c, http.StatusConflict, model.ErrorResponse{Error: model.APIError{Code: "MODE_CHANGE_NOT_ALLOWED", Message: err.Error()}})
		return
	}
	apiresponse.JSON(c, http.StatusOK, state)
}
