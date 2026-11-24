package handler

import (
	"net/http"

	"github.com/gin-gonic/gin"

	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/service"
)

type InstallerHandler struct{}

func (h *InstallerHandler) GetStatus(c *gin.Context) {
	c.JSON(http.StatusOK, service.EmbeddedInstallStatus())
}

func (h *InstallerHandler) Install(c *gin.Context) {
	c.JSON(http.StatusConflict, model.ErrorResponse{
		Error: model.APIError{Code: "INSTALL_FAILED", Message: "内嵌核心无法独立安装或更新，请更新 Ackwrap"},
	})
}
