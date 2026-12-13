package handler

import (
	"errors"
	"net/http"
	"strconv"

	"github.com/gin-gonic/gin"

	"github.com/ackwrap/ackrun/internal/apiresponse"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/service"
)

type RuntimeHandler struct {
	svc *service.RuntimeService
}

func NewRuntimeHandler(svc *service.RuntimeService) *RuntimeHandler {
	return &RuntimeHandler{svc: svc}
}

func (h *RuntimeHandler) GetStatus(c *gin.Context) {
	resp, err := h.svc.GetStatus()
	if err != nil {
		apiresponse.JSON(c, http.StatusInternalServerError, model.ErrorResponse{
			Error: model.APIError{Code: "RUNTIME_ERROR", Message: err.Error()},
		})
		return
	}
	c.JSON(http.StatusOK, resp)
}

func (h *RuntimeHandler) GetSummary(c *gin.Context) {
	resp, err := h.svc.GetSummary()
	if err != nil {
		apiresponse.JSON(c, http.StatusInternalServerError, model.ErrorResponse{
			Error: model.APIError{Code: "SUMMARY_ERROR", Message: "Could not load the traffic and subscription overview"},
		})
		return
	}
	c.JSON(http.StatusOK, resp)
}

func (h *RuntimeHandler) GetNetworkStatus(c *gin.Context) {
	status := h.svc.NetworkStatus()
	status.TUN.Message = apiresponse.Message(c, status.TUN.Message)
	status.DNSMasq.Message = apiresponse.Message(c, status.DNSMasq.Message)
	if status.SystemDNS != nil {
		status.SystemDNS.Message = apiresponse.Message(c, status.SystemDNS.Message)
	}
	c.JSON(http.StatusOK, status)
}

func (h *RuntimeHandler) NetworkCheckup(c *gin.Context) {
	resp, err := h.svc.NetworkCheckup(c.Request.Context())
	if err != nil {
		if errors.Is(err, service.ErrCoreNotReady) {
			apiresponse.JSON(c, http.StatusConflict, model.ErrorResponse{
				Error: model.APIError{Code: "CORE_NOT_READY", Message: "Core unavailable or changed during network checkup"},
			})
			return
		}
		apiresponse.JSON(c, http.StatusInternalServerError, model.ErrorResponse{
			Error: model.APIError{Code: "NETWORK_CHECKUP_ERROR", Message: "Network checkup failed"},
		})
		return
	}
	c.JSON(http.StatusOK, resp)
}

func (h *RuntimeHandler) GetTrafficInsights(c *gin.Context) {
	limit, _ := strconv.Atoi(c.Query("limit"))
	resp := h.svc.GetTrafficInsights(model.TrafficInsightsQuery{
		Dimension: c.Query("dimension"),
		Direction: c.Query("direction"),
		Search:    c.Query("search"),
		Limit:     limit,
	})
	c.JSON(http.StatusOK, resp)
}

func (h *RuntimeHandler) ResetTrafficInsights(c *gin.Context) {
	if !h.svc.ResetTrafficInsights() {
		apiresponse.JSON(c, http.StatusConflict, model.ErrorResponse{
			Error: model.APIError{Code: "CORE_NOT_READY", Message: "Traffic insights are not available"},
		})
		return
	}
	c.JSON(http.StatusOK, model.ActionResponse{Success: true, Message: "traffic insights cleared"})
}
