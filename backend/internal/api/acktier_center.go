package api

import (
	"net"
	"net/http"
	"net/netip"
	"strings"

	"github.com/ackwrap/ackrun/internal/apiresponse"
	"github.com/ackwrap/ackrun/internal/handler"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/service"
	"github.com/ackwrap/acktier/pkg/client"
	"github.com/gin-gonic/gin"
)

func RegisterAckTierCenterRoutes(r *gin.Engine, center *service.AckTierCenterService, setupErr error, localAccess bool) {
	h := handler.NewAckTierCenterHandler(center, setupErr)
	group := r.Group("/api/v1/acktier/center", func(c *gin.Context) {
		c.Header("Cache-Control", "no-store")
		if localAccess && !isLoopbackHost(c.Request.Host) {
			apiresponse.AbortJSON(c, http.StatusForbidden, model.ErrorResponse{Error: model.APIError{
				Code: "ACKTIER_CENTER_LOCAL_ONLY", Message: "Center management requires local access or authentication with Ackrun",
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

	policy := group.Group("/policy")
	policy.GET("/active", h.Policy(client.PolicyActive))
	policy.POST("/validate", h.Policy(client.PolicyValidate))
	policy.GET("/drafts", h.Policy(client.PolicyListDrafts))
	policy.POST("/drafts", h.Policy(client.PolicyCreateDraft))
	policy.GET("/drafts/:id", h.Policy(client.PolicyGetDraft, "id"))
	policy.PUT("/drafts/:id", h.Policy(client.PolicyUpdateDraft, "id"))
	policy.DELETE("/drafts/:id", h.Policy(client.PolicyDeleteDraft, "id"))
	policy.POST("/drafts/:id/acl", h.Policy(client.PolicySaveACL, "id"))
	policy.POST("/drafts/:id/members", h.Policy(client.PolicyAddMember, "id"))
	policy.DELETE("/drafts/:id/members/:key", h.Policy(client.PolicyRemoveMember, "id", "key"))
	policy.GET("/drafts/:id/export", h.Policy(client.PolicyExportDraft, "id"))
	policy.POST("/authorization/preview", h.Policy(client.PolicyPreviewPublication))
	policy.POST("/authorization", h.Policy(client.PolicyPublish))
	policy.GET("/authorization/history", h.Policy(client.PolicyPublicationHistory))
	policy.GET("/authorization/history/:version", h.Policy(client.PolicyGetPublication, "version"))
}

func isLoopbackHost(host string) bool {
	if name, _, err := net.SplitHostPort(host); err == nil {
		host = name
	}
	ip, _ := netip.ParseAddr(strings.Trim(host, "[]"))
	return ip.Unmap().IsLoopback() || strings.EqualFold(host, "localhost")
}
