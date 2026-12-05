package handler

import (
	"net/http"

	"github.com/gin-gonic/gin"

	"github.com/ackwrap/ackrun/internal/apiresponse"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/service"
)

type InstallerHandler struct{}

func (h *InstallerHandler) GetStatus(c *gin.Context) {
	status := service.EmbeddedInstallStatus()
	status.Message = apiresponse.Message(c, status.Message)
	c.JSON(http.StatusOK, status)
}

func (h *InstallerHandler) Install(c *gin.Context) {
	apiresponse.JSON(c, http.StatusConflict, model.ErrorResponse{
		Error: model.APIError{Code: "INSTALL_FAILED", Message: "Update Ackwrap to update its embedded core"},
	})
}
