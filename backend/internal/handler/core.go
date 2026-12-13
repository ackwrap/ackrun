package handler

import (
	"net"
	"net/http"

	"github.com/gin-gonic/gin"

	"github.com/ackwrap/ackrun/internal/apiresponse"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/service"
)

type CoreHandler struct {
	singbox *service.SingboxService
}

func NewCoreHandler(s *service.SingboxService) *CoreHandler {
	return &CoreHandler{singbox: s}
}

func (h *CoreHandler) Start(c *gin.Context) {
	resp, err := h.singbox.Start()
	if err != nil {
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
	resp, err := h.singbox.Restart()
	if err != nil {
		apiresponse.JSON(c, http.StatusInternalServerError, model.ErrorResponse{
			Error: model.APIError{Code: "CORE_RESTART_FAILED", Message: err.Error()},
		})
		return
	}
	apiresponse.JSON(c, http.StatusOK, resp)
}

func (h *CoreHandler) ReloadConfig(c *gin.Context) {
	resp, err := h.singbox.ReloadConfig()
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
