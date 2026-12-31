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

type SettingsHandler struct {
	svc       *service.SettingsService
	reconcile *service.ConfigReconcileService
}

func (h *SettingsHandler) SetConfigReconciler(r *service.ConfigReconcileService) {
	h.reconcile = r
	if r != nil {
		r.SetModeSettings(h.svc)
	}
}

func NewSettingsHandler(svc *service.SettingsService) *SettingsHandler {
	return &SettingsHandler{svc: svc}
}

func (h *SettingsHandler) GetUpdateSettings(c *gin.Context) {
	resp, err := h.svc.GetUpdateSettings()
	if err != nil {
		apiresponse.JSON(c, http.StatusInternalServerError, model.ErrorResponse{
			Error: model.APIError{Code: "SETTINGS_ERROR", Message: err.Error()},
		})
		return
	}
	c.JSON(http.StatusOK, resp)
}

func (h *SettingsHandler) SetUpdateSettings(c *gin.Context) {
	var req model.UpdateSettings
	if err := c.ShouldBindJSON(&req); err != nil {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{
			Error: model.APIError{Code: "SETTINGS_INVALID", Message: err.Error()},
		})
		return
	}

	if err := h.svc.SetUpdateSettings(&req); err != nil {
		apiresponse.JSON(c, http.StatusInternalServerError, model.ErrorResponse{
			Error: model.APIError{Code: "SETTINGS_SAVE_FAILED", Message: err.Error()},
		})
		return
	}

	apiresponse.JSON(c, http.StatusOK, model.ActionResponse{Success: true, Message: "settings updated"})
}

func (h *SettingsHandler) GetTrafficBypassSettings(c *gin.Context) {
	settings, err := h.svc.GetTrafficBypassSettings()
	if err != nil {
		apiresponse.JSON(c, http.StatusInternalServerError, model.ErrorResponse{Error: model.APIError{Code: "TRAFFIC_BYPASS_SETTINGS_FAILED", Message: err.Error()}})
		return
	}
	c.JSON(http.StatusOK, settings)
}

func (h *SettingsHandler) SetTrafficBypassSettings(c *gin.Context) {
	var settings model.TrafficBypassSettings
	if err := c.ShouldBindJSON(&settings); err != nil {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "TRAFFIC_BYPASS_SETTINGS_INVALID", Message: err.Error()}})
		return
	}
	if err := h.svc.SetTrafficBypassSettings(&settings); err != nil {
		status := http.StatusInternalServerError
		code := "TRAFFIC_BYPASS_SETTINGS_SAVE_FAILED"
		if protectionConflict(c, err) {
			return
		}
		if errors.Is(err, service.ErrTrafficBypassSettingsInvalid) {
			status = http.StatusBadRequest
			code = "TRAFFIC_BYPASS_SETTINGS_INVALID"
		}
		apiresponse.JSON(c, status, model.ErrorResponse{Error: model.APIError{Code: code, Message: err.Error()}})
		return
	}
	apiresponse.JSON(c, http.StatusOK, model.ActionResponse{Success: true, Message: "traffic bypass settings updated"})
}

func (h *SettingsHandler) GetLogSettings(c *gin.Context) {
	resp, err := h.svc.GetLogSettings()
	if err != nil {
		apiresponse.JSON(c, http.StatusInternalServerError, model.ErrorResponse{
			Error: model.APIError{Code: "SETTINGS_ERROR", Message: err.Error()},
		})
		return
	}
	c.JSON(http.StatusOK, resp)
}

func (h *SettingsHandler) SetLogSettings(c *gin.Context) {
	var req model.LogSettings
	if err := c.ShouldBindJSON(&req); err != nil {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{
			Error: model.APIError{Code: "SETTINGS_INVALID", Message: err.Error()},
		})
		return
	}

	if err := h.svc.SetLogSettings(&req); err != nil {
		apiresponse.JSON(c, http.StatusInternalServerError, model.ErrorResponse{
			Error: model.APIError{Code: "SETTINGS_SAVE_FAILED", Message: err.Error()},
		})
		return
	}

	apiresponse.JSON(c, http.StatusOK, model.ActionResponse{Success: true, Message: "log settings updated"})
}

func (h *SettingsHandler) GetConnectivitySettings(c *gin.Context) {
	resp, err := h.svc.GetConnectivitySettings()
	if err != nil {
		apiresponse.JSON(c, http.StatusInternalServerError, model.ErrorResponse{
			Error: model.APIError{Code: "SETTINGS_ERROR", Message: err.Error()},
		})
		return
	}
	c.JSON(http.StatusOK, resp)
}

func (h *SettingsHandler) SetConnectivitySettings(c *gin.Context) {
	var req model.ConnectivitySettings
	if err := c.ShouldBindJSON(&req); err != nil {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{
			Error: model.APIError{Code: "SETTINGS_INVALID", Message: err.Error()},
		})
		return
	}
	if err := h.svc.SetConnectivitySettings(&req); err != nil {
		status := http.StatusInternalServerError
		code := "SETTINGS_SAVE_FAILED"
		if errors.Is(err, service.ErrConnectivitySettingsInvalid) {
			status = http.StatusBadRequest
			code = "SETTINGS_INVALID"
		}
		apiresponse.JSON(c, status, model.ErrorResponse{Error: model.APIError{Code: code, Message: err.Error()}})
		return
	}
	apiresponse.JSON(c, http.StatusOK, model.ActionResponse{Success: true, Message: "connectivity settings updated"})
}

func (h *SettingsHandler) GetNTPSettings(c *gin.Context) {
	resp, err := h.svc.GetNTPSettings()
	if err != nil {
		apiresponse.JSON(c, http.StatusInternalServerError, model.ErrorResponse{
			Error: model.APIError{Code: "SETTINGS_ERROR", Message: err.Error()},
		})
		return
	}
	c.JSON(http.StatusOK, resp)
}

func (h *SettingsHandler) SetNTPSettings(c *gin.Context) {
	var req model.NTPSettings
	if err := c.ShouldBindJSON(&req); err != nil {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{
			Error: model.APIError{Code: "SETTINGS_INVALID", Message: err.Error()},
		})
		return
	}

	if err := h.svc.SetNTPSettings(&req); err != nil {
		apiresponse.JSON(c, http.StatusInternalServerError, model.ErrorResponse{
			Error: model.APIError{Code: "SETTINGS_SAVE_FAILED", Message: err.Error()},
		})
		return
	}

	apiresponse.JSON(c, http.StatusOK, model.ActionResponse{Success: true, Message: "ntp settings updated"})
}

func (h *SettingsHandler) GetGeneralSettings(c *gin.Context) {
	resp, err := h.svc.GetGeneralSettings()
	if err != nil {
		apiresponse.JSON(c, http.StatusInternalServerError, model.ErrorResponse{
			Error: model.APIError{Code: "SETTINGS_ERROR", Message: err.Error()},
		})
		return
	}
	c.JSON(http.StatusOK, resp)
}

func protectionConflict(c *gin.Context, err error) bool {
	if !errors.Is(err, service.ErrDeviceProtectionConfirmation) {
		return false
	}
	apiresponse.JSON(c, http.StatusConflict, model.ErrorResponse{Error: model.APIError{Code: "DEVICE_PROTECTION_CONFIRMATION_REQUIRED", Message: err.Error()}})
	return true
}

func (h *SettingsHandler) SetGeneralSettings(c *gin.Context) {
	var req struct {
		model.GeneralSettingsRequest
		ConfirmDeviceProtection bool `json:"confirm_device_protection"`
	}
	if err := c.ShouldBindJSON(&req); err != nil {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{
			Error: model.APIError{Code: "SETTINGS_INVALID", Message: err.Error()},
		})
		return
	}
	geoChanged, err := h.svc.UpdateGeneralSettings(&req.GeneralSettingsRequest, req.ConfirmDeviceProtection)
	if err != nil {
		if protectionConflict(c, err) {
			return
		}
		if errors.Is(err, service.ErrGeoSourceSettingsInvalid) {
			apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{
				Error: model.APIError{Code: "SETTINGS_INVALID", Message: err.Error()},
			})
			return
		}
		apiresponse.JSON(c, http.StatusInternalServerError, model.ErrorResponse{
			Error: model.APIError{Code: "SETTINGS_SAVE_FAILED", Message: err.Error()},
		})
		return
	}
	// Only a Geo source update needs a new runtime publication here.
	// Never drain pending edits on a protection or auto-start toggle.
	if geoChanged {
		c.Set(ConfigReconcileContextKey, true)
	}
	apiresponse.JSON(c, http.StatusOK, model.ActionResponse{Success: true, Message: "general settings updated"})
}

func (h *SettingsHandler) GetMixedInboundSettings(c *gin.Context) {
	resp, err := h.svc.GetMixedInboundSettings()
	if err != nil {
		apiresponse.JSON(c, http.StatusInternalServerError, model.ErrorResponse{
			Error: model.APIError{Code: "SETTINGS_ERROR", Message: err.Error()},
		})
		return
	}
	c.JSON(http.StatusOK, resp)
}

func (h *SettingsHandler) SetMixedInboundSettings(c *gin.Context) {
	var req model.MixedInboundSettings
	if err := c.ShouldBindJSON(&req); err != nil {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{
			Error: model.APIError{Code: "SETTINGS_INVALID", Message: err.Error()},
		})
		return
	}
	if err := h.svc.SetMixedInboundSettings(&req); err != nil {
		status := http.StatusInternalServerError
		code := "SETTINGS_SAVE_FAILED"
		if errors.Is(err, service.ErrMixedInboundSettingsInvalid) {
			status = http.StatusBadRequest
			code = "SETTINGS_INVALID"
		}
		apiresponse.JSON(c, status, model.ErrorResponse{Error: model.APIError{Code: code, Message: err.Error()}})
		return
	}
	apiresponse.JSON(c, http.StatusOK, model.ActionResponse{Success: true, Message: "mixed inbound settings updated"})
}

func (h *SettingsHandler) GetDNSSettings(c *gin.Context) {
	resp, err := h.svc.GetDNSSettings()
	if err != nil {
		apiresponse.JSON(c, http.StatusInternalServerError, model.ErrorResponse{
			Error: model.APIError{Code: "SETTINGS_ERROR", Message: err.Error()},
		})
		return
	}
	c.JSON(http.StatusOK, resp)
}

func (h *SettingsHandler) SetDNSSettings(c *gin.Context) {
	var req model.DNSSettings
	if err := c.ShouldBindJSON(&req); err != nil {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{
			Error: model.APIError{Code: "SETTINGS_INVALID", Message: err.Error()},
		})
		return
	}

	if err := h.svc.SetDNSSettings(&req); err != nil {
		apiresponse.JSON(c, http.StatusInternalServerError, model.ErrorResponse{
			Error: model.APIError{Code: "SETTINGS_SAVE_FAILED", Message: err.Error()},
		})
		return
	}

	apiresponse.JSON(c, http.StatusOK, model.ActionResponse{Success: true, Message: "dns settings updated"})
}

func (h *SettingsHandler) GetInboundMode(c *gin.Context) {
	mode := h.svc.GetInboundMode()
	c.JSON(http.StatusOK, gin.H{"mode": mode})
}

func (h *SettingsHandler) SetInboundMode(c *gin.Context) {
	var req struct {
		Mode string `json:"mode" binding:"required,oneof=tun mixed tun_mixed"`
	}
	if err := c.ShouldBindJSON(&req); err != nil {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{
			Error: model.APIError{Code: "INVALID_MODE", Message: "mode must be one of: tun, mixed, tun_mixed"},
		})
		return
	}

	if err := h.svc.SetInboundMode(req.Mode); err != nil {
		status := http.StatusInternalServerError
		code := "SETTINGS_SAVE_FAILED"
		if errors.Is(err, service.ErrModeChangeWhileRunning) {
			status = http.StatusConflict
			code = "MODE_CHANGE_NOT_ALLOWED"
		}
		apiresponse.JSON(c, status, model.ErrorResponse{
			Error: model.APIError{Code: code, Message: err.Error()},
		})
		return
	}

	apiresponse.JSON(c, http.StatusOK, model.ActionResponse{Success: true, Message: "inbound mode updated"})
}

func (h *SettingsHandler) GetProxyMode(c *gin.Context) {
	c.JSON(http.StatusOK, gin.H{"mode": h.svc.GetProxyMode()})
}

func (h *SettingsHandler) SetProxyMode(c *gin.Context) {
	var req struct {
		Mode string `json:"mode" binding:"required,oneof=rule global direct"`
	}
	if err := c.ShouldBindJSON(&req); err != nil {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{
			Error: model.APIError{Code: "INVALID_MODE", Message: "mode must be one of: rule, global, direct"},
		})
		return
	}
	setMode := h.svc.SetProxyMode
	if h.reconcile != nil {
		setMode = h.reconcile.SetProxyMode
	}
	if err := setMode(req.Mode); err != nil {
		if errors.Is(err, service.ErrConfigConfirmation) {
			apiresponse.JSON(c, http.StatusConflict, model.ErrorResponse{Error: model.APIError{Code: "DEVICE_MODE_CONFIRMATION_REQUIRED", Message: err.Error()}})
			return
		}
		status := http.StatusInternalServerError
		code := "SETTINGS_SAVE_FAILED"
		if errors.Is(err, service.ErrModeChangeWhileRunning) {
			status = http.StatusConflict
			code = "MODE_CHANGE_NOT_ALLOWED"
		}
		apiresponse.JSON(c, status, model.ErrorResponse{
			Error: model.APIError{Code: code, Message: err.Error()},
		})
		return
	}
	apiresponse.JSON(c, http.StatusOK, model.ActionResponse{Success: true, Message: "proxy mode updated"})
}

func (h *SettingsHandler) GetExperimentalSettings(c *gin.Context) {
	resp, err := h.svc.GetExperimentalSettings()
	if err != nil {
		apiresponse.JSON(c, http.StatusInternalServerError, model.ErrorResponse{
			Error: model.APIError{Code: "SETTINGS_ERROR", Message: err.Error()},
		})
		return
	}
	// Older panels require these two fields to open the cache settings.
	// The embedded API stays enabled. The legacy port is not a listener.
	c.JSON(http.StatusOK, struct {
		*model.ExperimentalSettings
		ClashAPIEnabled bool   `json:"clash_api_enabled"`
		ClashAPIPort    string `json:"clash_api_port"`
	}{resp, true, "9090"})
}

func (h *SettingsHandler) SetExperimentalSettings(c *gin.Context) {
	var req model.ExperimentalSettings
	if err := c.ShouldBindJSON(&req); err != nil {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{
			Error: model.APIError{Code: "SETTINGS_INVALID", Message: err.Error()},
		})
		return
	}

	if err := h.svc.SetExperimentalSettings(&req); err != nil {
		apiresponse.JSON(c, http.StatusInternalServerError, model.ErrorResponse{
			Error: model.APIError{Code: "SETTINGS_SAVE_FAILED", Message: err.Error()},
		})
		return
	}

	apiresponse.JSON(c, http.StatusOK, model.ActionResponse{Success: true, Message: "experimental settings updated"})
}

func (h *SettingsHandler) ListNodeFilters(c *gin.Context) {
	items, err := h.svc.ListNodeFilters()
	if err != nil {
		apiresponse.JSON(c, http.StatusInternalServerError, model.ErrorResponse{Error: model.APIError{Code: "NODE_FILTER_LIST_FAILED", Message: err.Error()}})
		return
	}
	c.JSON(http.StatusOK, items)
}

func (h *SettingsHandler) CreateNodeFilter(c *gin.Context) {
	var req model.NodeFilterRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "NODE_FILTER_INVALID", Message: err.Error()}})
		return
	}
	item, err := h.svc.CreateNodeFilter(&req)
	if err != nil {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "NODE_FILTER_CREATE_FAILED", Message: err.Error()}})
		return
	}
	c.JSON(http.StatusOK, item)
}

func (h *SettingsHandler) UpdateNodeFilter(c *gin.Context) {
	id, ok := parseFilterID(c)
	if !ok {
		return
	}
	var req model.NodeFilterRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "NODE_FILTER_INVALID", Message: err.Error()}})
		return
	}
	item, err := h.svc.UpdateNodeFilter(id, &req)
	if err != nil {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "NODE_FILTER_UPDATE_FAILED", Message: err.Error()}})
		return
	}
	c.JSON(http.StatusOK, item)
}

func (h *SettingsHandler) DeleteNodeFilter(c *gin.Context) {
	id, ok := parseFilterID(c)
	if !ok {
		return
	}
	resp, err := h.svc.DeleteNodeFilter(id)
	if err != nil {
		apiresponse.JSON(c, http.StatusInternalServerError, model.ErrorResponse{Error: model.APIError{Code: "NODE_FILTER_DELETE_FAILED", Message: err.Error()}})
		return
	}
	apiresponse.JSON(c, http.StatusOK, resp)
}

func parseFilterID(c *gin.Context) (int64, bool) {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil || id <= 0 {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "ID_INVALID", Message: "invalid id"}})
		return 0, false
	}
	return id, true
}
