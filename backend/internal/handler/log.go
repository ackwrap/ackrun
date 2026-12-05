package handler

import (
	"net/http"
	"strconv"

	"github.com/gin-gonic/gin"

	"github.com/ackwrap/ackrun/internal/apiresponse"
	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/service"
)

type LogHandler struct {
	coreLogs *service.CoreLogService
}

func NewLogHandler(coreLogs *service.CoreLogService) *LogHandler {
	return &LogHandler{coreLogs: coreLogs}
}

func (h *LogHandler) ListCore(c *gin.Context) {
	limit, _ := strconv.Atoi(c.DefaultQuery("limit", "500"))
	c.JSON(http.StatusOK, h.coreLogs.List(limit))
}

func (h *LogHandler) ClearCore(c *gin.Context) {
	h.coreLogs.Clear()
	apiresponse.JSON(c, http.StatusOK, model.ActionResponse{Success: true, Message: "core logs cleared"})
}

func (h *LogHandler) ListTool(c *gin.Context) {
	limit, _ := strconv.Atoi(c.DefaultQuery("limit", "500"))
	c.JSON(http.StatusOK, logging.ListToolLogs(limit))
}

func (h *LogHandler) ClearTool(c *gin.Context) {
	logging.ClearToolLogs()
	apiresponse.JSON(c, http.StatusOK, model.ActionResponse{Success: true, Message: "tool logs cleared"})
}
