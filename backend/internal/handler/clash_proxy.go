package handler

import (
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/http/httputil"
	"net/url"
	"strconv"
	"strings"
	"time"

	"github.com/ackwrap/ackrun/internal/httpclient"
	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/service"
	"github.com/gin-gonic/gin"
)

type ClashProxyHandler struct {
	settingsSvc *service.SettingsService
	selector    proxySelector
}

type proxySelector interface {
	SelectProxy(group, member string) error
}

func NewClashProxyHandler(settingsSvc *service.SettingsService, selector proxySelector) *ClashProxyHandler {
	return &ClashProxyHandler{
		settingsSvc: settingsSvc,
		selector:    selector,
	}
}

func (h *ClashProxyHandler) SelectProxy(c *gin.Context) {
	// Use the original encoded path so a slash inside a group name is not
	// confused with a separator. The Clash route matches a single segment.
	escapedName := strings.TrimPrefix(c.Request.URL.EscapedPath(), "/api/v1/clash/proxies/")
	escapedName = strings.TrimSuffix(escapedName, "/")
	if escapedName == "" || strings.Contains(escapedName, "/") {
		c.JSON(http.StatusNotFound, gin.H{"message": "Resource not found"})
		return
	}
	group, err := url.PathUnescape(escapedName)
	if err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"message": "Invalid proxy name"})
		return
	}
	var req struct {
		Name string `json:"name"`
	}
	if err := json.NewDecoder(http.MaxBytesReader(c.Writer, c.Request.Body, 1<<20)).Decode(&req); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"message": "Body invalid"})
		return
	}
	if err := h.selector.SelectProxy(group, req.Name); err != nil {
		logging.Error("core.proxy_selection", "策略组切换失败: %s", err)
		switch {
		case errors.Is(err, service.ErrCoreOutboundNotFound):
			c.JSON(http.StatusNotFound, gin.H{"message": "Resource not found"})
		case errors.Is(err, service.ErrCoreOutboundNotSelector), errors.Is(err, service.ErrCoreSelectorMember):
			c.JSON(http.StatusBadRequest, gin.H{"message": err.Error()})
		default:
			c.JSON(http.StatusBadGateway, model.ErrorResponse{
				Error: model.APIError{Code: "CLASH_PROXY_ERROR", Message: err.Error()},
			})
		}
		return
	}
	logging.Info("core.proxy_selection", "核心策略组节点已切换")
	c.Status(http.StatusNoContent)
}

func (h *ClashProxyHandler) targetBase() (string, string) {
	port := "9090"
	secret := ""
	if h.settingsSvc != nil {
		if settings, err := h.settingsSvc.GetExperimentalSettings(); err == nil && settings != nil {
			if portNumber, parseErr := strconv.Atoi(settings.ClashAPIPort); parseErr == nil && portNumber > 0 && portNumber <= 65535 {
				port = settings.ClashAPIPort
			}
			secret = settings.ClashAPISecret
		}
	}
	return "http://127.0.0.1:" + port, secret
}

// Proxy 代理已注册的 Clash API 请求。
func (h *ClashProxyHandler) Proxy(c *gin.Context) {
	if strings.EqualFold(c.GetHeader("Upgrade"), "websocket") {
		h.ProxyWebSocket(c)
		return
	}

	// 构建目标 URL
	targetPath := strings.TrimPrefix(c.Request.URL.Path, "/api/v1/clash")
	if targetPath == "" {
		targetPath = "/"
	}

	clashURL, secret := h.targetBase()
	targetURL, err := url.Parse(clashURL)
	if err != nil {
		c.JSON(http.StatusInternalServerError, model.ErrorResponse{
			Error: model.APIError{Code: "CLASH_PROXY_ERROR", Message: "Invalid Clash API URL"},
		})
		return
	}
	// Preserve encoded group names, including spaces, slashes, '?' and '#'.
	targetURL.Path = targetPath
	targetURL.RawPath = strings.TrimPrefix(c.Request.URL.EscapedPath(), "/api/v1/clash")

	// 复制查询参数
	targetURL.RawQuery = c.Request.URL.RawQuery

	// 创建代理请求
	proxyReq, err := http.NewRequestWithContext(c.Request.Context(), c.Request.Method, targetURL.String(), c.Request.Body)
	if err != nil {
		c.JSON(http.StatusInternalServerError, model.ErrorResponse{
			Error: model.APIError{Code: "CLASH_PROXY_ERROR", Message: "Failed to create proxy request"},
		})
		return
	}

	// 复制请求头
	for key, values := range c.Request.Header {
		for _, value := range values {
			proxyReq.Header.Add(key, value)
		}
	}
	httpclient.SetBrowserUserAgent(proxyReq)

	// 添加 Clash API 认证
	if secret != "" {
		proxyReq.Header.Set("Authorization", "Bearer "+secret)
	}

	// 设置超时
	client := &http.Client{
		Timeout: 30 * time.Second,
	}

	// 发送请求
	resp, err := client.Do(proxyReq)
	if err != nil {
		c.JSON(http.StatusBadGateway, model.ErrorResponse{
			Error: model.APIError{Code: "CLASH_PROXY_ERROR", Message: "Failed to connect to Clash API (" + clashURL + "): " + err.Error()},
		})
		return
	}
	defer resp.Body.Close()

	// 复制响应头
	for key, values := range resp.Header {
		for _, value := range values {
			c.Writer.Header().Add(key, value)
		}
	}

	// 设置状态码
	c.Status(resp.StatusCode)

	// 复制响应体
	io.Copy(c.Writer, resp.Body)
}

// ProxyWebSocket 代理 WebSocket 连接
func (h *ClashProxyHandler) ProxyWebSocket(c *gin.Context) {
	// WebSocket 代理使用反向代理
	clashURL, secret := h.targetBase()
	targetURL, _ := url.Parse(clashURL)

	proxy := httputil.NewSingleHostReverseProxy(targetURL)
	proxy.ModifyResponse = func(resp *http.Response) error {
		return nil
	}

	// 重写请求路径
	originalPath := c.Request.URL.Path
	c.Request.URL.Path = strings.TrimPrefix(originalPath, "/api/v1/clash")
	if c.Request.URL.Path == "" {
		c.Request.URL.Path = "/"
	}

	// 添加认证
	if secret != "" {
		c.Request.Header.Set("Authorization", "Bearer "+secret)
	}
	httpclient.SetBrowserUserAgent(c.Request)

	proxy.ServeHTTP(c.Writer, c.Request)
}
