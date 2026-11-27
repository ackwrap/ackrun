package api

import (
	"net"
	"net/http"
	"net/netip"
	"strings"

	"github.com/ackwrap/ackrun/internal/handler"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/service"
	"github.com/gin-gonic/gin"
)

func RegisterAckTierCenterRoutes(r *gin.Engine, center *service.AckTierCenterService, setupErr error, localAccess bool) {
	h := handler.NewAckTierCenterHandler(center, setupErr)
	group := r.Group("/api/v1/acktier/center", func(c *gin.Context) {
		c.Header("Cache-Control", "no-store")
		if localAccess && !isLoopbackHost(c.Request.Host) {
			c.AbortWithStatusJSON(http.StatusForbidden, model.ErrorResponse{Error: model.APIError{
				Code: "ACKTIER_CENTER_LOCAL_ONLY", Message: "中心管理需要通过本机地址或已认证的 Ackrun 访问",
			}})
		}
	})
	group.GET("", h.Status)
	group.Use(h.RequireConfigured)
	group.GET("/requests", h.JoinRequests)
	group.GET("/keys", h.Keys)
	group.POST("/keys", h.CreateKey)
	group.DELETE("/keys/:id", h.RevokeKey)
	group.GET("/authorization", h.Publication)
	group.PUT("/authorization", h.Publish)
}

func isLoopbackHost(host string) bool {
	if name, _, err := net.SplitHostPort(host); err == nil {
		host = name
	}
	ip, _ := netip.ParseAddr(strings.Trim(host, "[]"))
	return ip.Unmap().IsLoopback() || strings.EqualFold(host, "localhost")
}
