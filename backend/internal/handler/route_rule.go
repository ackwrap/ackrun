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

type RouteRuleHandler struct {
	svc *service.RouteRuleService
}

// ConfigReconcileContextKey carries a handler decision for config reconciliation.
const ConfigReconcileContextKey = "ackwrap.config_reconcile"

const maxRouteRuleImportRequestBody = model.MaxRouteRuleShareCodeSize + 4096

func NewRouteRuleHandler(svc *service.RouteRuleService) *RouteRuleHandler {
	return &RouteRuleHandler{svc: svc}
}

func (h *RouteRuleHandler) DeviceAddresses(c *gin.Context) {
	var req struct {
		Sources []string `json:"sources" binding:"required,min=1,max=128"`
	}
	c.Header("Cache-Control", "no-store")
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, 16<<10)
	if err := c.ShouldBindJSON(&req); err != nil {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "INVALID_DEVICE_SOURCES", Message: "Enter a device IPv4 or MAC address"}})
		return
	}
	result, err := h.svc.DeviceAddresses(c.Request.Context(), req.Sources)
	if err != nil {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "DEVICE_ADDRESSES_UNAVAILABLE", Message: err.Error()}})
		return
	}
	c.JSON(http.StatusOK, result)
}

func (h *RouteRuleHandler) List(c *gin.Context) {
	items, err := h.svc.List()
	if err != nil {
		apiresponse.JSON(c, http.StatusInternalServerError, model.ErrorResponse{Error: model.APIError{Code: "ROUTE_RULE_LIST_FAILED", Message: err.Error()}})
		return
	}
	c.JSON(http.StatusOK, items)
}

func (h *RouteRuleHandler) Strategies(c *gin.Context) {
	items, err := h.svc.Strategies()
	if err != nil {
		apiresponse.JSON(c, http.StatusInternalServerError, model.ErrorResponse{Error: model.APIError{Code: "ROUTE_STRATEGY_LIST_FAILED", Message: err.Error()}})
		return
	}
	c.JSON(http.StatusOK, items)
}

func (h *RouteRuleHandler) Share(c *gin.Context) {
	resp, err := h.svc.Share()
	if err != nil {
		apiresponse.JSON(c, http.StatusInternalServerError, model.ErrorResponse{Error: model.APIError{Code: "ROUTE_RULE_SHARE_FAILED", Message: err.Error()}})
		return
	}
	c.Header("Cache-Control", "no-store")
	c.JSON(http.StatusOK, resp)
}

func (h *RouteRuleHandler) Import(c *gin.Context) {
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, maxRouteRuleImportRequestBody)
	var req model.RouteRuleImportRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		var maxBytesError *http.MaxBytesError
		if errors.As(err, &maxBytesError) {
			apiresponse.JSON(c, http.StatusRequestEntityTooLarge, model.ErrorResponse{Error: model.APIError{Code: "ROUTE_RULE_IMPORT_TOO_LARGE", Message: "The rule sharing request is too large"}})
			return
		}
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "ROUTE_RULE_IMPORT_INVALID", Message: err.Error()}})
		return
	}
	resp, err := h.svc.ImportShare(&req)
	if err != nil {
		writeRouteRuleMutationError(c, http.StatusBadRequest, "ROUTE_RULE_IMPORT_FAILED", err)
		return
	}
	c.JSON(http.StatusOK, resp)
}

func (h *RouteRuleHandler) Create(c *gin.Context) {
	var req model.RouteRuleRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "ROUTE_RULE_INVALID", Message: err.Error()}})
		return
	}
	item, err := h.svc.Create(&req)
	if err != nil {
		writeRouteRuleMutationError(c, http.StatusBadRequest, "ROUTE_RULE_CREATE_FAILED", err)
		return
	}
	c.JSON(http.StatusOK, item)
}

func (h *RouteRuleHandler) Update(c *gin.Context) {
	id, ok := parseRouteRuleID(c)
	if !ok {
		return
	}
	var req model.RouteRuleRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "ROUTE_RULE_INVALID", Message: err.Error()}})
		return
	}
	item, err := h.svc.Update(id, &req)
	if err != nil {
		writeRouteRuleMutationError(c, http.StatusBadRequest, "ROUTE_RULE_UPDATE_FAILED", err)
		return
	}
	c.JSON(http.StatusOK, item)
}

func (h *RouteRuleHandler) Delete(c *gin.Context) {
	id, ok := parseRouteRuleID(c)
	if !ok {
		return
	}
	resp, err := h.svc.Delete(id)
	if err != nil {
		writeRouteRuleMutationError(c, http.StatusInternalServerError, "ROUTE_RULE_DELETE_FAILED", err)
		return
	}
	apiresponse.JSON(c, http.StatusOK, resp)
}

func writeRouteRuleMutationError(c *gin.Context, fallbackStatus int, fallbackCode string, err error) {
	status, code := fallbackStatus, fallbackCode
	switch {
	case errors.Is(err, service.ErrSystemRouteRuleProtected):
		status, code = http.StatusForbidden, "SYSTEM_RULE_PROTECTED"
	case errors.Is(err, service.ErrRouteRuleNotFound):
		status, code = http.StatusNotFound, "ROUTE_RULE_NOT_FOUND"
	case errors.Is(err, service.ErrRouteRuleNameConflict):
		status, code = http.StatusConflict, "ROUTE_RULE_NAME_CONFLICT"
	}
	apiresponse.JSON(c, status, model.ErrorResponse{Error: model.APIError{Code: code, Message: err.Error()}})
}

func (h *RouteRuleHandler) Reorder(c *gin.Context) {
	var req model.RouteRuleReorderRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "ROUTE_RULE_INVALID", Message: err.Error()}})
		return
	}
	resp, err := h.svc.Reorder(&req)
	if err != nil {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "ROUTE_RULE_REORDER_FAILED", Message: err.Error()}})
		return
	}
	apiresponse.JSON(c, http.StatusOK, resp)
}

func (h *RouteRuleHandler) Preview(c *gin.Context) {
	resp, err := h.svc.PreviewWithBaseURL(requestBaseURL(c))
	if err != nil {
		apiresponse.JSON(c, http.StatusInternalServerError, model.ErrorResponse{Error: model.APIError{Code: "ROUTE_RULE_PREVIEW_FAILED", Message: err.Error()}})
		return
	}
	c.JSON(http.StatusOK, resp)
}

func (h *RouteRuleHandler) ListSubscriptions(c *gin.Context) {
	items, err := h.svc.ListSubscriptions()
	if err != nil {
		apiresponse.JSON(c, http.StatusInternalServerError, model.ErrorResponse{Error: model.APIError{Code: "ROUTE_RULE_SUBSCRIPTION_LIST_FAILED", Message: err.Error()}})
		return
	}
	c.JSON(http.StatusOK, items)
}

func (h *RouteRuleHandler) CreateSubscription(c *gin.Context) {
	var req model.RouteRuleSubscriptionRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "ROUTE_RULE_SUBSCRIPTION_INVALID", Message: err.Error()}})
		return
	}
	item, err := h.svc.CreateSubscription(&req)
	if err != nil {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "ROUTE_RULE_SUBSCRIPTION_CREATE_FAILED", Message: err.Error()}})
		return
	}
	c.JSON(http.StatusOK, item)
}

func (h *RouteRuleHandler) UpdateSubscription(c *gin.Context) {
	id, ok := parseRouteRuleID(c)
	if !ok {
		return
	}
	var req model.RouteRuleSubscriptionRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "ROUTE_RULE_SUBSCRIPTION_INVALID", Message: err.Error()}})
		return
	}
	item, err := h.svc.UpdateSubscription(id, &req)
	if err != nil {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "ROUTE_RULE_SUBSCRIPTION_UPDATE_FAILED", Message: err.Error()}})
		return
	}
	c.JSON(http.StatusOK, item)
}

func (h *RouteRuleHandler) DeleteSubscription(c *gin.Context) {
	id, ok := parseRouteRuleID(c)
	if !ok {
		return
	}
	resp, err := h.svc.DeleteSubscription(id)
	if err != nil {
		apiresponse.JSON(c, http.StatusInternalServerError, model.ErrorResponse{Error: model.APIError{Code: "ROUTE_RULE_SUBSCRIPTION_DELETE_FAILED", Message: err.Error()}})
		return
	}
	apiresponse.JSON(c, http.StatusOK, resp)
}

func (h *RouteRuleHandler) SyncSubscription(c *gin.Context) {
	id, ok := parseRouteRuleID(c)
	if !ok {
		return
	}
	resp, err := h.svc.SyncSubscription(id)
	if err != nil {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "ROUTE_RULE_SUBSCRIPTION_SYNC_FAILED", Message: err.Error()}})
		return
	}
	apiresponse.JSON(c, http.StatusOK, resp)
}

func (h *RouteRuleHandler) SyncAllSubscriptions(c *gin.Context) {
	resp, err := h.svc.SyncAllSubscriptions()
	if err != nil {
		apiresponse.JSON(c, http.StatusInternalServerError, model.ErrorResponse{Error: model.APIError{Code: "ROUTE_RULE_SUBSCRIPTION_SYNC_FAILED", Message: err.Error()}})
		return
	}
	apiresponse.JSON(c, http.StatusOK, resp)
}

func (h *RouteRuleHandler) SubscriptionContent(c *gin.Context) {
	id, ok := parseRouteRuleID(c)
	if !ok {
		return
	}
	data, contentType, err := h.svc.SubscriptionContent(c.Request.Context(), id)
	if err != nil {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "ROUTE_RULE_SUBSCRIPTION_CONTENT_FAILED", Message: err.Error()}})
		return
	}
	c.Data(http.StatusOK, contentType, data)
}

func (h *RouteRuleHandler) GeneratedGeoRuleSetContent(c *gin.Context) {
	data, contentType, err := h.svc.GeneratedGeoRuleSetContentForSource(c.Request.Context(), c.Param("tag"), c.Query("source"), c.Query("version"), c.Query("format"))
	if err != nil {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "GEO_RULE_SET_CONTENT_FAILED", Message: err.Error()}})
		return
	}
	c.Data(http.StatusOK, contentType, data)
}

func (h *RouteRuleHandler) ListGeoAssets(c *gin.Context) {
	items, err := h.svc.ListGeoAssets()
	if err != nil {
		apiresponse.JSON(c, http.StatusInternalServerError, model.ErrorResponse{Error: model.APIError{Code: "GEO_LIST_FAILED", Message: err.Error()}})
		return
	}
	c.JSON(http.StatusOK, items)
}

func (h *RouteRuleHandler) UpdateGeoAsset(c *gin.Context) {
	id, ok := parseRouteRuleID(c)
	if !ok {
		return
	}
	var req model.GeoAssetRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "GEO_INVALID", Message: err.Error()}})
		return
	}
	item, err := h.svc.UpdateGeoAsset(id, &req)
	if err != nil {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "GEO_UPDATE_FAILED", Message: err.Error()}})
		return
	}
	c.JSON(http.StatusOK, item)
}

func (h *RouteRuleHandler) SyncGeoAsset(c *gin.Context) {
	id, ok := parseRouteRuleID(c)
	if !ok {
		return
	}
	var resp *model.ActionResponse
	var err error
	if tag, specified := c.GetQuery("tag"); specified {
		resp, err = h.svc.SyncGeoRule(id, tag)
	} else {
		resp, err = h.svc.SyncGeoAsset(id)
	}
	if err != nil {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "GEO_SYNC_FAILED", Message: err.Error()}})
		return
	}
	apiresponse.JSON(c, http.StatusOK, resp)
}

func (h *RouteRuleHandler) SyncAllGeoAssets(c *gin.Context) {
	resp, err := h.svc.SyncAllGeoAssets()
	if err != nil {
		apiresponse.JSON(c, http.StatusInternalServerError, model.ErrorResponse{Error: model.APIError{Code: "GEO_SYNC_FAILED", Message: err.Error()}})
		return
	}
	apiresponse.JSON(c, http.StatusOK, resp)
}

func (h *RouteRuleHandler) GeoLookup(c *gin.Context) {
	target := c.Query("target")
	dnsServer := c.Query("dns_server")
	resp, err := h.svc.GeoLookup(target, dnsServer)
	if err != nil {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "GEO_LOOKUP_FAILED", Message: err.Error()}})
		return
	}
	resp.Message = apiresponse.Message(c, resp.Message)
	c.JSON(http.StatusOK, resp)
}

func (h *RouteRuleHandler) GeoTags(c *gin.Context) {
	assetType := c.DefaultQuery("type", "geosite")
	query := c.Query("q")
	limit := 100
	if raw := c.Query("limit"); raw != "" {
		if parsed, err := strconv.Atoi(raw); err == nil {
			limit = parsed
		}
	}
	resp, err := h.svc.GeoTags(assetType, query, limit)
	if err != nil {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "GEO_TAGS_FAILED", Message: err.Error()}})
		return
	}
	resp.Message = apiresponse.Message(c, resp.Message)
	c.JSON(http.StatusOK, resp)
}

func (h *RouteRuleHandler) GeoDomains(c *gin.Context) {
	tag := c.Query("tag")
	limit := 1000
	if raw := c.Query("limit"); raw != "" {
		if parsed, err := strconv.Atoi(raw); err == nil {
			limit = parsed
		}
	}
	offset := 0
	if raw := c.Query("offset"); raw != "" {
		if parsed, err := strconv.Atoi(raw); err == nil {
			offset = parsed
		}
	}
	resp, err := h.svc.GeoDomains(tag, limit, offset)
	if err != nil {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "GEO_DOMAINS_FAILED", Message: err.Error()}})
		return
	}
	resp.Message = apiresponse.Message(c, resp.Message)
	c.JSON(http.StatusOK, resp)
}

func parseRouteRuleID(c *gin.Context) (int64, bool) {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil || id <= 0 {
		apiresponse.JSON(c, http.StatusBadRequest, model.ErrorResponse{Error: model.APIError{Code: "ID_INVALID", Message: "invalid id"}})
		return 0, false
	}
	return id, true
}

func requestBaseURL(c *gin.Context) string {
	scheme := "http"
	if c.Request.TLS != nil || c.GetHeader("X-Forwarded-Proto") == "https" {
		scheme = "https"
	}
	return scheme + "://" + c.Request.Host
}
