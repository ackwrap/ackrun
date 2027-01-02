//go:build android || ios

package application

import (
	"net/http"

	"github.com/gin-gonic/gin"

	"github.com/ackwrap/ackrun/internal/apiresponse"
	"github.com/ackwrap/ackrun/internal/model"
)

// Flutter uses only the management API. Keep the API's JSON error contract
// without linking the browser bundle into the app or tunnel extension.
func registerWebUI(router *gin.Engine) error {
	router.NoRoute(func(c *gin.Context) {
		apiresponse.JSON(c, http.StatusNotFound, model.ErrorResponse{Error: model.APIError{Code: "NOT_FOUND"}})
	})
	return nil
}
