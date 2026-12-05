package api

import (
	"net/http"

	"github.com/ackwrap/ackrun/internal/apiresponse"
	"github.com/ackwrap/ackrun/internal/handler"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/service"
	"github.com/gin-gonic/gin"
)

func RegisterAckTierTrustedNodeRoutes(r *gin.Engine, node *service.AckTierTrustedNodeService) {
	h := handler.NewAckTierTrustedNodeHandler(node)
	group := r.Group("/api/v1/acktier/trusted-node", requireAckTierSignerAccess)
	group.GET("", h.Status)
	if node == nil {
		return
	}
	group.POST("/pair", h.Pair)
	group.PUT("/policy", h.Publish)
	group.POST("/members/prepare", h.PrepareMember)
	group.POST("/renew", h.Renew)
	group.GET("/requests", h.Requests)
	group.GET("/keys", h.Keys)
	group.POST("/keys", h.CreateKey)
	group.POST("/keys/revoke", h.RevokeKey)
}

func requireAckTierSignerAccess(c *gin.Context) {
	c.Header("Cache-Control", "no-store")
	c.Header("Cross-Origin-Resource-Policy", "same-origin")
	if c.GetBool(apiTokenVerified) ||
		isLoopbackHost(c.Request.Host) && isLoopbackHost(c.Request.RemoteAddr) {
		return
	}
	apiresponse.AbortJSON(c, http.StatusForbidden, model.ErrorResponse{Error: model.APIError{
		Code: "ACKTIER_TRUSTED_NODE_FORBIDDEN", Message: "Trusted node management requires an authenticated management session or local access",
	}})
}
