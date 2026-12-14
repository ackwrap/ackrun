package application

import (
	"fmt"
	"io"
	"io/fs"
	"mime"
	"net/http"
	"path"
	"strings"
	"time"

	"github.com/gin-gonic/gin"

	"github.com/ackwrap/ackrun/internal/apiresponse"
	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/webui"
)

type accessTokenRedactingWriter struct {
	io.Writer
}

func (writer accessTokenRedactingWriter) Write(value []byte) (int, error) {
	if _, err := writer.Writer.Write([]byte(logging.RedactAccessToken(string(value)))); err != nil {
		return 0, err
	}
	return len(value), nil
}

func registerWebUI(router *gin.Engine) error {
	dist, err := fs.Sub(webui.Files, "dist")
	if err != nil {
		return fmt.Errorf("open embedded UI: %w", err)
	}
	index, err := fs.ReadFile(dist, "index.html")
	if err != nil {
		return fmt.Errorf("read embedded UI index: %w", err)
	}
	router.NoRoute(func(c *gin.Context) {
		if strings.HasPrefix(c.Request.URL.Path, "/api") {
			apiresponse.JSON(c, http.StatusNotFound, model.ErrorResponse{Error: model.APIError{Code: "NOT_FOUND"}})
			return
		}
		fileName := strings.TrimPrefix(c.Request.URL.Path, "/")
		if fileName != "" && fs.ValidPath(fileName) {
			if file, openErr := dist.Open(fileName); openErr == nil {
				defer file.Close()
				if content, ok := file.(io.ReadSeeker); ok {
					contentType := mime.TypeByExtension(path.Ext(fileName))
					if contentType == "" {
						contentType = "application/octet-stream"
					}
					if strings.HasPrefix(fileName, "assets/") {
						c.Header("Cache-Control", "public, max-age=31536000, immutable")
					}
					c.Header("Content-Type", contentType)
					http.ServeContent(c.Writer, c.Request, fileName, time.Time{}, content)
					return
				}
			}
		}
		c.Header("Cache-Control", "no-store, no-cache, must-revalidate, max-age=0")
		c.Header("Pragma", "no-cache")
		c.Header("Expires", "0")
		c.Data(http.StatusOK, "text/html; charset=utf-8", index)
	})
	return nil
}
