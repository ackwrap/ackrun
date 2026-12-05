package handler

import (
	"errors"
	"net/http"
	"strconv"

	"github.com/ackwrap/ackrun/internal/apiresponse"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/service"
	"github.com/gin-gonic/gin"
)

// ProxyCollectionHandler 代理集合处理器
type ProxyCollectionHandler struct {
	service *service.ProxyCollectionService
}

// NewProxyCollectionHandler 创建代理集合处理器
func NewProxyCollectionHandler(service *service.ProxyCollectionService) *ProxyCollectionHandler {
	return &ProxyCollectionHandler{service: service}
}

// Create 创建代理集合
func (h *ProxyCollectionHandler) Create(c *gin.Context) {
	var req model.ProxyCollectionRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "INVALID_REQUEST", Message: err.Error()}})
		return
	}

	result, err := h.service.Create(req)
	if err != nil {
		writeProxyCollectionMutationError(c, "CREATE_FAILED", err)
		return
	}

	c.JSON(http.StatusOK, result)
}

// Get 获取代理集合
func (h *ProxyCollectionHandler) Get(c *gin.Context) {
	id, err := strconv.Atoi(c.Param("id"))
	if err != nil {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "INVALID_ID", Message: "Invalid collection ID"}})
		return
	}

	result, err := h.service.Get(id)
	if err != nil {
		apiresponse.JSON(c, http.StatusNotFound, model.ErrorResponse{Error: model.APIError{Code: "NOT_FOUND", Message: "Collection not found"}})
		return
	}

	c.JSON(http.StatusOK, result)
}

// List 列出所有代理集合
func (h *ProxyCollectionHandler) List(c *gin.Context) {
	result, err := h.service.List()
	if err != nil {
		apiresponse.JSON(c, http.StatusInternalServerError, model.ErrorResponse{Error: model.APIError{Code: "LIST_FAILED", Message: err.Error()}})
		return
	}

	c.JSON(http.StatusOK, result)
}

func (h *ProxyCollectionHandler) Reorder(c *gin.Context) {
	var ids []int
	if err := c.ShouldBindJSON(&ids); err != nil {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "INVALID_REQUEST", Message: err.Error()}})
		return
	}
	if err := h.service.Reorder(ids); err != nil {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "COLLECTIONS_REORDER_FAILED", Message: err.Error()}})
		return
	}
	apiresponse.JSON(c, http.StatusOK, model.ActionResponse{Success: true, Message: "Proxy collections reordered"})
}

// Update 更新代理集合
func (h *ProxyCollectionHandler) Update(c *gin.Context) {
	id, err := strconv.Atoi(c.Param("id"))
	if err != nil {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "INVALID_ID", Message: "Invalid collection ID"}})
		return
	}

	var req model.ProxyCollectionRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "INVALID_REQUEST", Message: err.Error()}})
		return
	}

	if err := h.service.Update(id, req); err != nil {
		writeProxyCollectionMutationError(c, "UPDATE_FAILED", err)
		return
	}

	apiresponse.JSON(c, http.StatusOK, model.ActionResponse{Success: true, Message: "Proxy collection updated"})
}

func writeProxyCollectionMutationError(c *gin.Context, fallbackCode string, err error) {
	status, code := http.StatusInternalServerError, fallbackCode
	switch {
	case errors.Is(err, service.ErrSystemProxyCollectionProtected):
		status, code = http.StatusForbidden, "SYSTEM_COLLECTION_PROTECTED"
	case errors.Is(err, service.ErrProxyCollectionNotFound):
		status, code = http.StatusNotFound, "PROXY_COLLECTION_NOT_FOUND"
	case errors.Is(err, service.ErrProxyCollectionRuleNotFound):
		status, code = http.StatusNotFound, "ROUTE_RULE_NOT_FOUND"
	case errors.Is(err, service.ErrProxyCollectionRuleBindingConflict):
		status, code = http.StatusConflict, "ROUTE_RULE_BINDING_CONFLICT"
	case errors.Is(err, service.ErrProxyCollectionRuleBindingInvalid):
		status, code = http.StatusBadRequest, "INVALID_ROUTE_RULE_BINDING"
	}
	apiresponse.JSON(c, status, model.ErrorResponse{Error: model.APIError{Code: code, Message: err.Error()}})
}

// Delete 删除代理集合
func (h *ProxyCollectionHandler) Delete(c *gin.Context) {
	id, err := strconv.Atoi(c.Param("id"))
	if err != nil {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "INVALID_ID", Message: "Invalid collection ID"}})
		return
	}

	if err := h.service.Delete(id); err != nil {
		writeProxyCollectionMutationError(c, "DELETE_FAILED", err)
		return
	}

	apiresponse.JSON(c, http.StatusOK, model.ActionResponse{Success: true, Message: "Proxy collection deleted"})
}

// ToggleEnabled 切换启用状态
func (h *ProxyCollectionHandler) ToggleEnabled(c *gin.Context) {
	id, err := strconv.Atoi(c.Param("id"))
	if err != nil {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "INVALID_ID", Message: "Invalid collection ID"}})
		return
	}

	if err := h.service.ToggleEnabled(id); err != nil {
		writeProxyCollectionMutationError(c, "TOGGLE_FAILED", err)
		return
	}

	apiresponse.JSON(c, http.StatusOK, model.ActionResponse{Success: true, Message: "Status updated"})
}

func (h *ProxyCollectionHandler) Test(c *gin.Context) {
	id, err := strconv.Atoi(c.Param("id"))
	if err != nil || id <= 0 {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "INVALID_ID", Message: "Invalid collection ID"}})
		return
	}
	result, err := h.service.Test(id)
	if err != nil {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "COLLECTION_TEST_FAILED", Message: err.Error()}})
		return
	}
	c.JSON(http.StatusOK, result)
}
