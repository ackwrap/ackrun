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

type NodeHandler struct {
	svc *service.NodeService
}

func NewNodeHandler(svc *service.NodeService) *NodeHandler {
	return &NodeHandler{svc: svc}
}

func (h *NodeHandler) List(c *gin.Context) {
	req := model.NodeListRequest{
		Keyword: c.Query("keyword"),
		Type:    c.Query("type"),
		Status:  c.Query("status"),
		Limit:   parseQueryInt(c, "limit", 50),
		Offset:  parseQueryInt(c, "offset", 0),
	}
	if subscriptionID := parseQueryInt(c, "subscription_id", 0); subscriptionID > 0 {
		req.SubscriptionID = int64(subscriptionID)
	}
	if value, ok := parseQueryBool(c, "enabled"); ok {
		req.Enabled = &value
	}
	if value, ok := parseQueryBool(c, "preferred"); ok {
		req.Preferred = &value
	}
	resp, err := h.svc.List(req)
	if err != nil {
		apiresponse.JSON(c, http.StatusInternalServerError, model.ErrorResponse{Error: model.APIError{Code: "NODE_LIST_FAILED", Message: err.Error()}})
		return
	}
	c.JSON(http.StatusOK, resp)
}

func (h *NodeHandler) Facets(c *gin.Context) {
	resp, err := h.svc.Facets()
	if err != nil {
		apiresponse.JSON(c, http.StatusInternalServerError, model.ErrorResponse{Error: model.APIError{Code: "NODE_FACETS_FAILED", Message: err.Error()}})
		return
	}
	c.JSON(http.StatusOK, resp)
}

func (h *NodeHandler) Share(c *gin.Context) {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil || id <= 0 {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "NODE_ID_INVALID", Message: "invalid node id"}})
		return
	}
	resp, err := h.svc.Share(id)
	if err != nil {
		status, code := http.StatusInternalServerError, "NODE_SHARE_FAILED"
		switch {
		case errors.Is(err, service.ErrNodeNotFound):
			status, code = http.StatusNotFound, "NODE_NOT_FOUND"
		case errors.Is(err, service.ErrNodeShareUnsupported):
			status, code = http.StatusBadRequest, "NODE_SHARE_UNSUPPORTED"
		}
		apiresponse.JSON(c, status, model.ErrorResponse{Error: model.APIError{Code: code, Message: err.Error()}})
		return
	}
	c.Header("Cache-Control", "no-store")
	c.JSON(http.StatusOK, resp)
}

func (h *NodeHandler) Import(c *gin.Context) {
	var req model.NodeImportRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "NODE_IMPORT_INVALID", Message: err.Error()}})
		return
	}
	resp, err := h.svc.Import(req)
	if err != nil {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "NODE_IMPORT_FAILED", Message: err.Error()}})
		return
	}
	c.JSON(http.StatusOK, resp)
}

func (h *NodeHandler) ImportPreview(c *gin.Context) {
	var req model.NodeImportRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "NODE_IMPORT_INVALID", Message: err.Error()}})
		return
	}
	resp, err := h.svc.ImportPreview(req)
	if err != nil {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "NODE_IMPORT_PREVIEW_FAILED", Message: err.Error()}})
		return
	}
	c.JSON(http.StatusOK, resp)
}

func (h *NodeHandler) SetEnabled(c *gin.Context) {
	h.setNodeBool(c, "enabled")
}

func (h *NodeHandler) SetPreferred(c *gin.Context) {
	h.setNodeBool(c, "preferred")
}

func (h *NodeHandler) TCPing(c *gin.Context) {
	var req model.NodeUIDsRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "NODE_INVALID", Message: err.Error()}})
		return
	}
	resp, err := h.svc.TCPing(req.UIDs)
	if err != nil {
		apiresponse.JSON(c, http.StatusInternalServerError, model.ErrorResponse{Error: model.APIError{Code: "NODE_TCPING_FAILED", Message: err.Error()}})
		return
	}
	c.JSON(http.StatusOK, resp)
}

func (h *NodeHandler) ExitIP(c *gin.Context) {
	uid := c.Param("uid")
	if uid == "" {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "NODE_UID_INVALID", Message: "node uid is required"}})
		return
	}
	response, err := h.svc.ExitIP(c.Request.Context(), uid, c.Query("geo_provider"))
	if err != nil {
		status := http.StatusBadGateway
		code := "NODE_EXIT_IP_FAILED"
		details := service.ExitIPFailureDetails(err)
		if errors.Is(err, service.ErrNodeNotFound) {
			status = http.StatusNotFound
			code = "NODE_NOT_FOUND"
		} else if errors.Is(err, service.ErrNodeExitIPInvalid) {
			status = http.StatusBadRequest
			code = "NODE_EXIT_IP_INVALID"
		} else if details != nil && (details.Reason == "timeout" || details.CoreStatus == http.StatusGatewayTimeout) {
			status = http.StatusGatewayTimeout
		}
		apiresponse.JSON(c, status, model.ErrorResponse{Error: model.APIError{Code: code, Message: err.Error(), Details: details}})
		return
	}
	c.JSON(http.StatusOK, response)
}

func (h *NodeHandler) Traceroute(c *gin.Context) {
	uid := c.Param("uid")
	if uid == "" {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "NODE_UID_INVALID", Message: "node uid is required"}})
		return
	}
	var req model.NodeTracerouteStartRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "NODE_TRACEROUTE_INVALID", Message: err.Error()}})
		return
	}
	resp, err := h.svc.StartTraceroute(uid, req.TraceID, req.GeoProvider)
	if err != nil {
		status := http.StatusInternalServerError
		code := "NODE_TRACEROUTE_FAILED"
		if errors.Is(err, service.ErrNodeNotFound) {
			status = http.StatusNotFound
			code = "NODE_NOT_FOUND"
		} else if errors.Is(err, service.ErrTracerouteInvalid) {
			status = http.StatusBadRequest
			code = "NODE_TRACEROUTE_INVALID"
		}
		apiresponse.JSON(c, status, model.ErrorResponse{Error: model.APIError{Code: code, Message: err.Error()}})
		return
	}
	c.JSON(http.StatusAccepted, resp)
}

func (h *NodeHandler) CancelTraceroute(c *gin.Context) {
	uid := c.Param("uid")
	traceID := c.Param("traceID")
	if uid == "" || traceID == "" {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "NODE_TRACEROUTE_INVALID", Message: "node uid and trace id are required"}})
		return
	}
	resp, err := h.svc.CancelTraceroute(uid, traceID)
	if err != nil {
		apiresponse.JSON(c, http.StatusNotFound, model.ErrorResponse{Error: model.APIError{Code: "NODE_TRACEROUTE_NOT_FOUND", Message: err.Error()}})
		return
	}
	apiresponse.JSON(c, http.StatusOK, resp)
}

func nodeBatchError(c *gin.Context, code string, err error) {
	status := http.StatusInternalServerError
	if errors.Is(err, service.ErrNodeSelection) {
		status, code = http.StatusBadRequest, "NODE_SELECTION_INVALID"
	}
	apiresponse.JSON(c, status, model.ErrorResponse{Error: model.APIError{Code: code, Message: err.Error()}})
}

func (h *NodeHandler) AddEmoji(c *gin.Context) {
	var req model.NodeWriteRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "NODE_INVALID", Message: err.Error()}})
		return
	}
	resp, err := h.svc.AddEmoji(req)
	if err != nil {
		nodeBatchError(c, "NODE_EMOJI_FAILED", err)
		return
	}
	c.JSON(http.StatusOK, resp)
}

func (h *NodeHandler) InferFlag(c *gin.Context) {
	var req model.NodeFlagRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "NODE_FLAG_INVALID", Message: err.Error()}})
		return
	}
	c.JSON(http.StatusOK, h.svc.InferFlag(req))
}

func (h *NodeHandler) InferFlags(c *gin.Context) {
	var req model.NodeFlagBatchRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "NODE_FLAG_INVALID", Message: err.Error()}})
		return
	}
	c.JSON(http.StatusOK, h.svc.InferFlags(req))
}

func (h *NodeHandler) BatchRename(c *gin.Context) {
	var req model.NodeBatchRenameRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "NODE_INVALID", Message: err.Error()}})
		return
	}
	resp, err := h.svc.BatchRename(req)
	if err != nil {
		nodeBatchError(c, "NODE_RENAME_FAILED", err)
		return
	}
	c.JSON(http.StatusOK, resp)
}

func (h *NodeHandler) BatchDelete(c *gin.Context) {
	var req model.NodeWriteRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "NODE_INVALID", Message: err.Error()}})
		return
	}
	resp, err := h.svc.BatchDelete(req)
	if err != nil {
		nodeBatchError(c, "NODE_DELETE_FAILED", err)
		return
	}
	c.JSON(http.StatusOK, resp)
}

func (h *NodeHandler) setNodeBool(c *gin.Context, field string) {
	uid := c.Param("uid")
	if uid == "" {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "NODE_UID_INVALID", Message: "node uid is required"}})
		return
	}
	var req model.NodeToggleRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "NODE_INVALID", Message: err.Error()}})
		return
	}
	var resp *model.ActionResponse
	var err error
	if field == "enabled" {
		resp, err = h.svc.SetEnabled(uid, req.ID, req.Value)
	} else {
		resp, err = h.svc.SetPreferred(uid, req.ID, req.Value)
	}
	if err != nil {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "NODE_UPDATE_FAILED", Message: err.Error()}})
		return
	}
	apiresponse.JSON(c, http.StatusOK, resp)
}

func parseQueryInt(c *gin.Context, key string, fallback int) int {
	value, err := strconv.Atoi(c.Query(key))
	if err != nil {
		return fallback
	}
	return value
}

func parseQueryBool(c *gin.Context, key string) (bool, bool) {
	value := c.Query(key)
	if value == "" {
		return false, false
	}
	parsed, err := strconv.ParseBool(value)
	if err != nil {
		return false, false
	}
	return parsed, true
}
