package handler

import (
	"errors"
	"net/http"

	"github.com/gin-gonic/gin"

	"github.com/ackwrap/ackrun/internal/apiresponse"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/service"
)

type ConfigHandler struct {
	svc *service.ConfigService
}

func NewConfigHandler(svc *service.ConfigService) *ConfigHandler {
	return &ConfigHandler{svc: svc}
}

func (h *ConfigHandler) GetStatus(c *gin.Context) {
	var status *model.ConfigStatusResponse
	var err error
	if c.Query("validate") == "false" {
		status, err = h.svc.GetConfigStatusMetadata()
	} else {
		status, err = h.svc.GetConfigStatus()
	}
	if err != nil {
		apiresponse.JSON(c, http.StatusInternalServerError, model.ErrorResponse{
			Error: model.APIError{Code: "CONFIG_ERROR", Message: err.Error()},
		})
		return
	}
	c.JSON(http.StatusOK, status)
}

func (h *ConfigHandler) ListFiles(c *gin.Context) {
	var items []model.ConfigFileItem
	var err error
	if c.Query("validate") == "false" {
		items, err = h.svc.ListConfigFilesMetadata()
	} else {
		items, err = h.svc.ListConfigFiles()
	}
	if err != nil {
		apiresponse.JSON(c, http.StatusInternalServerError, model.ErrorResponse{
			Error: model.APIError{Code: "CONFIG_LIST_FAILED", Message: err.Error()},
		})
		return
	}
	c.JSON(http.StatusOK, items)
}

func (h *ConfigHandler) ListBackups(c *gin.Context) {
	items, err := h.svc.ListBackups()
	if err != nil {
		apiresponse.JSON(c, http.StatusInternalServerError, model.ErrorResponse{
			Error: model.APIError{Code: "CONFIG_BACKUP_LIST_FAILED", Message: err.Error()},
		})
		return
	}
	c.JSON(http.StatusOK, items)
}

func (h *ConfigHandler) SetActive(c *gin.Context) {
	var req model.ConfigActiveRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "INVALID_REQUEST", Message: err.Error()}})
		return
	}
	status, err := h.svc.SetActiveConfig(req.FileName)
	if err != nil {
		switch {
		case errors.Is(err, service.ErrInvalidConfigFileName):
			apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "INVALID_CONFIG_FILE_NAME", Message: err.Error()}})
		case errors.Is(err, service.ErrConfigFileNotFound):
			apiresponse.JSON(c, http.StatusNotFound, model.ErrorResponse{Error: model.APIError{Code: "CONFIG_NOT_FOUND", Message: err.Error()}})
		case errors.Is(err, service.ErrConfigFileInvalid):
			apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "CONFIG_INVALID", Message: err.Error()}})
		default:
			apiresponse.JSON(c, http.StatusInternalServerError, model.ErrorResponse{Error: model.APIError{Code: "CONFIG_ACTIVATE_FAILED", Message: err.Error()}})
		}
		return
	}
	c.JSON(http.StatusOK, status)
}

func respondMissingNodes(c *gin.Context, err error) bool {
	if !errors.Is(err, service.ErrNoEnabledNodes) {
		return false
	}
	apiresponse.JSON(c, http.StatusConflict, model.ErrorResponse{
		Error: model.APIError{Code: "NO_ENABLED_NODES", Message: service.ErrNoEnabledNodes.Error()},
	})
	return true
}

func (h *ConfigHandler) GenerateDefault(c *gin.Context) {
	if err := h.svc.GenerateDefault(); err != nil {
		if respondMissingNodes(c, err) {
			return
		}
		apiresponse.JSON(c, http.StatusInternalServerError, model.ErrorResponse{
			Error: model.APIError{Code: "CONFIG_GENERATE_FAILED", Message: err.Error()},
		})
		return
	}
	apiresponse.JSON(c, http.StatusOK, model.ActionResponse{Success: true, Message: "config generated"})
}

func (h *ConfigHandler) UpdateRules(c *gin.Context) {
	resp, err := h.svc.UpdateRules()
	if err != nil {
		apiresponse.JSON(c, http.StatusInternalServerError, model.ErrorResponse{
			Error: model.APIError{Code: "RULE_UPDATE_FAILED", Message: err.Error()},
		})
		return
	}
	apiresponse.JSON(c, http.StatusOK, resp)
}

func (h *ConfigHandler) Backup(c *gin.Context) {
	resp, err := h.svc.Backup()
	if err != nil {
		apiresponse.JSON(c, http.StatusInternalServerError, model.ErrorResponse{
			Error: model.APIError{Code: "CONFIG_BACKUP_FAILED", Message: err.Error()},
		})
		return
	}
	apiresponse.JSON(c, http.StatusOK, resp)
}

func (h *ConfigHandler) Restore(c *gin.Context) {
	resp, err := h.svc.RestoreLatestBackup()
	if err != nil {
		apiresponse.JSON(c, http.StatusInternalServerError, model.ErrorResponse{
			Error: model.APIError{Code: "CONFIG_RESTORE_FAILED", Message: err.Error()},
		})
		return
	}
	apiresponse.JSON(c, http.StatusOK, resp)
}
