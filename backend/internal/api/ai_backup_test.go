//go:build with_ai

package api

import (
	"bytes"
	"encoding/json"
	"net/http/httptest"
	"path/filepath"
	"testing"

	"github.com/ackwrap/ackrun/internal/handler"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/paths"
	"github.com/ackwrap/ackrun/internal/service"
	"github.com/ackwrap/ackrun/internal/store"
	"github.com/gin-gonic/gin"
)

func TestAIBackupOnlyLocal(t *testing.T) {
	dir := t.TempDir()
	db, err := store.Open(filepath.Join(dir, "empty.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	var a service.AIGateway
	a.Configure(db, &paths.Paths{DataDir: dir})
	defer a.Close()
	h := handler.AIHandler{Gateway: &a}
	router := gin.New()
	router.POST("/ai/backup", requireLocalAI, h.Backup)
	for _, tc := range []struct {
		origin, action string
		status         int
	}{{"https://example.invalid", "export", 403}, {"", "manifest", 200}, {"", "export", 200}, {"", "preview", 400}, {"", "undo", 409}} {
		raw, _ := json.Marshal(model.AIBackupRequest{Action: tc.action, Password: "synthetic-marker"})
		req := httptest.NewRequest("POST", "http://127.0.0.1/ai/backup", bytes.NewReader(raw))
		req.Header.Set("Content-Type", "application/json")
		req.RemoteAddr = "127.0.0.1:10000"
		req.Header.Set("Origin", tc.origin)
		res := httptest.NewRecorder()
		router.ServeHTTP(res, req)
		if res.Code != tc.status || res.Code != 403 && res.Header().Get("Cache-Control") != "no-store" || bytes.Contains(res.Body.Bytes(), []byte("synthetic-marker")) {
			t.Fatal(tc.action, res.Code)
		}
		if tc.status == 400 && !bytes.Contains(res.Body.Bytes(), []byte("AI_ARCHIVE")) {
			t.Fatal("error contract")
		}
	}
}
