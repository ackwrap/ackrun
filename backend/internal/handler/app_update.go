package handler

import (
	"errors"
	"net/http"

	"github.com/gin-gonic/gin"

	"github.com/ackwrap/ackrun/internal/apiresponse"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/service"
)

type AppUpdateHandler struct {
	service *service.AppUpdateService
}

func NewAppUpdateHandler(updateService *service.AppUpdateService) *AppUpdateHandler {
	return &AppUpdateHandler{service: updateService}
}

func (handler *AppUpdateHandler) Check(c *gin.Context) {
	status, err := handler.service.Check(c.Request.Context())
	if err != nil {
		apiresponse.JSON(c, http.StatusBadGateway, model.ErrorResponse{Error: model.APIError{Code: "APP_UPDATE_CHECK_FAILED", Message: err.Error()}})
		return
	}
	status.Message = apiresponse.Message(c, status.Message)
	c.JSON(http.StatusOK, status)
}

func (handler *AppUpdateHandler) Status(c *gin.Context) {
	status := handler.service.InstallStatus()
	status.Message = apiresponse.Message(c, status.Message)
	c.JSON(http.StatusOK, status)
}

func (handler *AppUpdateHandler) Install(c *gin.Context) {
	// Older panels sent an empty POST. New panels pin the version displayed
	// in the confirmation dialog, never a URL or a checksum.
	var request struct {
		ExpectedVersion string `json:"expected_version"`
	}
	if c.Request.ContentLength != 0 && c.ShouldBindJSON(&request) != nil {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "APP_UPDATE_INVALID", Message: "Invalid update request"}})
		return
	}
	response, err := handler.service.InstallVersion(c.Request.Context(), request.ExpectedVersion)
	if err != nil {
		status := http.StatusInternalServerError
		code := "APP_UPDATE_INSTALL_FAILED"
		switch {
		case errors.Is(err, service.ErrAppUpdateVersionChanged):
			status = http.StatusConflict
			code = "APP_UPDATE_VERSION_CHANGED"
		case errors.Is(err, service.ErrAppUpdateInProgress):
			status = http.StatusConflict
			code = "APP_UPDATE_IN_PROGRESS"
		case errors.Is(err, service.ErrAppUpdateUnavailable):
			status = http.StatusConflict
			code = "APP_UPDATE_UNAVAILABLE"
		case errors.Is(err, service.ErrAppUpdateUnsupported):
			status = http.StatusBadRequest
			code = "APP_UPDATE_UNSUPPORTED"
		}
		apiresponse.JSON(c, status, model.ErrorResponse{Error: model.APIError{Code: code, Message: err.Error()}})
		return
	}
	response.Message = apiresponse.Message(c, response.Message)
	c.JSON(http.StatusAccepted, response)
}
