package api

import (
	"net/http"

	"github.com/ackwrap/ackrun/internal/apiresponse"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/gin-gonic/gin"
)

func requireLocalAI(c *gin.Context) {
	r := c.Request
	if !isLoopbackHost(r.Host) || !isLoopbackHost(r.RemoteAddr) || r.Header.Get("Origin") != "" || r.Header.Get("Sec-Fetch-Site") != "" {
		apiresponse.AbortJSON(c, http.StatusForbidden, model.ErrorResponse{Error: model.APIError{Code: "AI_LOCAL_ONLY", Message: "Manage the AI gateway from the local desktop"}})
	}
}
