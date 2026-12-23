package handler

import (
	"net/http"
	"strconv"
	"strings"

	"github.com/ackwrap/ackrun/internal/apiresponse"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/service"
	"github.com/gin-gonic/gin"
)

type AIHandler struct{ Gateway *service.AIGateway }

func (h *AIHandler) Status(c *gin.Context) {
	c.Header("Cache-Control", "no-store")
	c.JSON(http.StatusOK, h.Gateway.Status())
}

func (h *AIHandler) Models(c *gin.Context) {
	c.Header("Cache-Control", "no-store")
	models, code := h.Gateway.Models(c.Request.Context())
	if code != "" {
		aiError(c, code)
		return
	}
	c.JSON(http.StatusOK, models)
}

func (h *AIHandler) Start(c *gin.Context) {
	c.Header("Cache-Control", "no-store")
	var cfg model.AIStart
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, 16384)
	if c.ContentType() != "application/json" || c.ShouldBindJSON(&cfg) != nil {
		aiError(c, "AI_INVALID")
		return
	}
	status, code := h.Gateway.Start(cfg)
	if code != "" {
		aiError(c, code)
		return
	}
	full := h.Gateway.Status()
	if full.Instance == status.Instance {
		full.AccessKey = status.AccessKey
	}
	c.JSON(http.StatusOK, full)
}

func (h *AIHandler) Stop(c *gin.Context) {
	h.Gateway.Stop()
	h.Status(c)
}

func aiError(c *gin.Context, code string) {
	status := http.StatusConflict
	message := "AI gateway is already running"
	switch code {
	case "AI_MIXED_REQUIRED":
		message = "Enable Mixed or TUN + Mixed and start the core"
	case "AI_EXIT_UNAVAILABLE":
		status = http.StatusServiceUnavailable
		message = "The selected AI network exit is unavailable"
	case "AI_EXIT_LOCAL":
		status = http.StatusBadRequest
		message = "Loopback providers always connect locally"
	case "AI_NETWORK_TIMEOUT":
		status = http.StatusGatewayTimeout
		message = "The AI network request timed out"
	case "AI_NETWORK_CERTIFICATE", "AI_NETWORK_TLS", "AI_NETWORK_CLOSED", "AI_NETWORK_CONNECT", "AI_NETWORK_DNS", "AI_NETWORK_CANCELLED", "AI_NETWORK_FAILED":
		status = http.StatusBadGateway
		message = "AI network request failed"
	case "AI_ARCHIVE":
		status = http.StatusBadRequest
		message = "Check the AI backup, format version and passphrase"
	case "AI_PLAN_CHANGED":
		message = "Workspace or selection changed. Preview again"
	case "AI_MODEL_LIMIT":
		message = "Save up to 128 models per provider"
	case "AI_STORE":
		message = "Cannot read or save the AI workspace"
	case "AI_SECRET":
		message = "Cannot access saved credentials. Check the local key file"
	case "AI_NEW_KEY":
		message = "Enter a new key after changing the address or protocol"
	case "AI_RESOURCE_CHANGED":
		message = "The resource changed. Refresh the resource library"
	case "AI_RESOURCE_ASSIGNED":
		message = "Unassign this resource before changing the target or removing it"
	case "AI_SESSION_UNAVAILABLE":
		status = http.StatusConflict
		message = "The conversation is no longer available for this project"
	case "AI_PROJECT_CHANGED":
		status = http.StatusConflict
		message = "Project changed. Refresh and retry"
	case "AI_PROJECT_DUPLICATE":
		message = "This client and directory are already saved in the selected environment"
	case "AI_CHANGED":
		message = "Provider is disabled or unavailable. Refresh the workspace"
	case "AI_DUPLICATE":
		message = "This name is already in use"
	case "AI_IN_USE":
		message = "Switch or stop the gateway before editing its active configuration"
	case "AI_ROUTE":
		message = "Choose enabled providers and distinct model targets"
	case "AI_ROUTE_CYCLE":
		status = http.StatusBadRequest
		message = "Route group contains a circular reference"
	case "AI_REFERENCED":
		message = "Remove this target from projects, routing groups, bindings or rules first"
	case "AI_PROTOCOL":
		message = "Stop the gateway to change protocol or port"
	case "AI_STOPPED":
		status = 409
		message = "Refresh the gateway status before loading models"
	case "AI_MODELS_AUTH":
		status = 502
		message = "Provider denied access. Check the provider key and model list permission"
	case "AI_MODELS_TIMEOUT":
		status = 504
		message = "Model list request timed out. Try again"
	case "AI_MODELS_FORMAT":
		status = 502
		message = "Model list unavailable. Check the API base URL and model list support"
	case "AI_MODELS_FAILED":
		status = 502
		message = "Cannot reach the model list. Check the provider and try again"
	case "AI_MODELS_LIMIT":
		status = 429
		message = "The provider is rate limiting requests. Try again later"
	case "AI_CATALOG_FAILED":
		status = 502
		message = "Cannot fetch the open model catalog. Check network exit and try again"
	case "AI_CATALOG_FORMAT":
		status = 502
		message = "Open model catalog returned an unrecognized format"
	case "AI_ACCOUNT_UNAVAILABLE":
		message = "Enable an unexpired provider account first"
	case "AI_ACCOUNT_CHANGED":
		status = 409
		message = "Refresh the provider accounts and try again"
	case "AI_ACCOUNT_LIMIT":
		message = "A provider can have up to 32 accounts"
	case "AI_AUTH_EXPIRED":
		status = 409
		message = "Start a new authorization"
	case "AI_AUTH_FAILED":
		status = 502
		message = "Could not exchange the authorization code"
	case "AI_UNAVAILABLE":
		status = http.StatusServiceUnavailable
		message = "AI gateway is unavailable"
	case "AI_INVALID":
		status = http.StatusBadRequest
		message = "Check the provider URL, protocol, key and port"
	case "AI_LISTEN":
		message = "Cannot listen on this port. Choose another port"
	}
	apiresponse.JSON(c, status, model.ErrorResponse{Error: model.APIError{Code: code, Message: message}})
}

func (h *AIHandler) History(c *gin.Context) {
	c.Header("Cache-Control", "no-store")
	days := 30
	if raw := c.Query("days"); raw != "" {
		if parsed, err := strconv.Atoi(raw); err == nil && parsed >= 1 && parsed <= 365 {
			days = parsed
		}
	}
	var filter model.AIHistoryFilter
	if c.Request.Method == http.MethodPost {
		c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, 8192)
		if c.ContentType() != "application/json" || c.ShouldBindJSON(&filter) != nil || len(filter.Query) > 512 || len(filter.Value) > 512 || filter.BeforeID < 0 || filter.BeforeTime < 0 || (filter.BeforeID == 0) != (filter.BeforeTime == 0) {
			aiError(c, "AI_INVALID")
			return
		}
		sessions := filter.View == "sessions"
		if (filter.View != "" && !sessions) || filter.SnapshotID < 0 || len(filter.Client) > 128 || len(filter.ProjectID) > 128 ||
			(sessions && (filter.Dimension != "" || filter.Query != "" || filter.Failed || filter.CompactionsOnly || (filter.BeforeID > 0 && filter.SnapshotID == 0))) ||
			(!sessions && (filter.Client != "" || filter.ProjectID != "" || filter.SnapshotID != 0)) {
			aiError(c, "AI_INVALID")
			return
		}
		switch filter.Dimension {
		case "", "client", "model", "provider", "route", "key", "account", "project", "session":
		default:
			aiError(c, "AI_INVALID")
			return
		}
		filter.PageOnly = true
		filter.Limit = 12
		filter.SummaryDays = days
	} else {
		filter.SummaryDays, _ = strconv.Atoi(c.Query("window"))
	}
	result, code := h.Gateway.History(days, filter)
	if code != "" {
		aiError(c, code)
		return
	}
	c.JSON(http.StatusOK, result)
}

func (h *AIHandler) Preview(c *gin.Context) {
	c.Header("Cache-Control", "no-store")
	var edit model.AIEdit
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, 64<<10)
	if c.ContentType() != "application/json" || c.ShouldBindJSON(&edit) != nil {
		aiError(c, "AI_INVALID")
		return
	}
	var res map[string]any
	var code string
	switch edit.Action {
	case "network_probe":
		res, code = h.Gateway.ProbeNetwork(c.Request.Context(), edit.ID)
	case "catalog_sync_preview":
		res, code = h.Gateway.PreviewCatalogSync(c.Request.Context(), edit.ID, edit.Sample)
	case "warmup_run":
		res, code = h.Gateway.RunWarmup(c.Request.Context(), edit.ID)
	case "local_agents_scan":
		res, code = h.Gateway.ScanLocalAgents(c.Request.Context())
	case "local_agents_preview":
		res, code = h.Gateway.PreviewLocalAgentSession(c.Request.Context(), edit.ID, edit.Sample)
	default:
		res, code = h.Gateway.Preview(edit)
	}
	if code != "" {
		aiError(c, code)
		return
	}
	c.JSON(http.StatusOK, res)
}

func (h *AIHandler) Authorize(c *gin.Context) {
	c.Header("Cache-Control", "no-store")
	var input model.AIAuthorization
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, 16<<10)
	if c.ContentType() != "application/json" || c.ShouldBindJSON(&input) != nil {
		aiError(c, "AI_INVALID")
		return
	}
	result, code := h.Gateway.Authorize(c.Request.Context(), input)
	if code != "" {
		aiError(c, code)
		return
	}
	c.JSON(http.StatusOK, result)
}

func (h *AIHandler) Quotas(c *gin.Context) {
	c.Header("Cache-Control", "no-store")
	result, code := h.Gateway.Quotas(c.Request.Context())
	if code != "" {
		aiError(c, code)
		return
	}
	c.JSON(http.StatusOK, result)
}

func (h *AIHandler) Edit(c *gin.Context) {
	c.Header("Cache-Control", "no-store")
	var edit model.AIEdit
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, 128<<10)
	if c.ContentType() != "application/json" || c.ShouldBindJSON(&edit) != nil {
		aiError(c, "AI_INVALID")
		return
	}
	createdKey, code := h.Gateway.EditWithResult(edit)
	if code != "" {
		aiError(c, code)
		return
	}
	full := h.Gateway.Status()
	if createdKey != "" {
		full.CreatedKey = createdKey
	}
	c.JSON(http.StatusOK, full)
}

func (h *AIHandler) Backup(c *gin.Context) {
	c.Header("Cache-Control", "no-store")
	var req model.AIBackupRequest
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, 12<<20)
	if c.ContentType() != "application/json" || c.ShouldBindJSON(&req) != nil {
		aiError(c, "AI_ARCHIVE")
		return
	}
	out, code := h.Gateway.Backup(req)
	if code != "" {
		aiError(c, code)
		return
	}
	c.JSON(http.StatusOK, out)
}

func (h *AIHandler) Switch(c *gin.Context) {
	var cfg model.AIStart
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, 16384)
	if c.ContentType() != "application/json" || c.ShouldBindJSON(&cfg) != nil {
		aiError(c, "AI_INVALID")
		return
	}
	if code := h.Gateway.SwitchChecked(cfg); code != "" {
		aiError(c, code)
		return
	}
	h.Status(c)
}

func (h *AIHandler) TestProvider(c *gin.Context) {
	c.Header("Cache-Control", "no-store")
	var req model.AIProviderTestRequest
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, 8192)
	if c.ContentType() != "application/json" || c.ShouldBindJSON(&req) != nil {
		aiError(c, "AI_INVALID")
		return
	}
	var (
		result model.AIProviderTestResult
		code   string
	)
	if strings.TrimSpace(req.ID) == "" && strings.TrimSpace(req.BaseURL) != "" {
		result, code = h.Gateway.ProbeDraftProvider(c.Request.Context(), req)
	} else {
		result, code = h.Gateway.TestProvider(c.Request.Context(), req.ID, req.SyncModels)
	}
	if code != "" {
		aiError(c, code)
		return
	}
	c.JSON(http.StatusOK, result)
}
