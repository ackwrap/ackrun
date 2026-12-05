package application

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/gorilla/websocket"

	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/service"
)

func TestEmbeddedLogsKeepCoreAndApplicationSeparate(t *testing.T) {
	const (
		corePath = "/logs/core"
		appPath  = "/logs/tool"
		coreLine = "sing-box started"
		appLine  = "embedded sing-box is ready"
	)
	f := newEmbeddedBridgeFixture(t)
	f.config(map[string]any{"log": map[string]any{"level": "info"}})
	for _, path := range []string{corePath, appPath} {
		f.api(http.MethodGet, path, nil, "", http.StatusUnauthorized)
		f.api(http.MethodDelete, path, nil, "", http.StatusUnauthorized)
	}

	server := httptest.NewServer(f.app.Handler())
	defer server.Close()
	headers := http.Header{"Authorization": {"Bearer " + bridgeAdminToken}}
	conn, _, err := websocket.DefaultDialer.Dial("ws"+strings.TrimPrefix(server.URL, "http")+"/api/v1/realtime/ws", headers)
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	type logEvent struct {
		Type string
		Data json.RawMessage
	}
	readEvent := func() logEvent {
		t.Helper()
		var event logEvent
		if err := conn.ReadJSON(&event); err != nil {
			t.Fatal(err)
		}
		return event
	}
	_ = conn.SetReadDeadline(time.Now().Add(5 * time.Second))
	if event := readEvent(); event.Type != "runtime.status" {
		t.Fatalf("missing initial runtime status, got %s", event.Type)
	}
	f.api(http.MethodPost, "/core/start", nil, bridgeAdminToken, http.StatusOK)
	_ = conn.SetReadDeadline(time.Now().Add(5 * time.Second))
	var liveCore service.CoreLogEntry
	var liveApp logging.ToolLogEntry
	for liveCore.ID == 0 || liveApp.ID == 0 {
		event := readEvent()
		switch event.Type {
		case "core.log":
			var entry service.CoreLogEntry
			if err := json.Unmarshal(event.Data, &entry); err != nil {
				t.Fatal(err)
			}
			if strings.Contains(entry.Line, coreLine) {
				liveCore = entry
			}
		case "tool.log":
			var entry logging.ToolLogEntry
			if err := json.Unmarshal(event.Data, &entry); err != nil {
				t.Fatal(err)
			}
			if entry.Tag == "core.start" && entry.Message == appLine {
				liveApp = entry
			}
		}
	}
	if liveCore.Level != "info" || liveCore.Source != "stdout" || liveApp.Level != "info" {
		t.Fatal("realtime log levels or legacy source missing")
	}

	readLogs := func(path string, entries any) []byte {
		t.Helper()
		body := f.api(http.MethodGet, path, nil, bridgeAdminToken, http.StatusOK)
		if err := json.Unmarshal(body, entries); err != nil {
			t.Fatal(err)
		}
		return body
	}
	var coreLogs []service.CoreLogEntry
	var appLogs []logging.ToolLogEntry
	if body := readLogs(corePath, &coreLogs); strings.Contains(string(body), appLine) || !slices.Contains(coreLogs, liveCore) {
		t.Fatal("core history differs from realtime or contains the application log")
	}
	if body := readLogs(appPath, &appLogs); strings.Contains(string(body), coreLine) || !slices.Contains(appLogs, liveApp) {
		t.Fatal("application history differs from realtime or contains the core log")
	}

	f.api(http.MethodDelete, appPath, nil, bridgeAdminToken, http.StatusOK)
	readLogs(corePath, &coreLogs)
	readLogs(appPath, &appLogs)
	if slices.Contains(appLogs, liveApp) || !slices.Contains(coreLogs, liveCore) {
		t.Fatal("clearing application logs did not preserve the core history")
	}
	f.api(http.MethodPost, "/core/stop", nil, bridgeAdminToken, http.StatusOK)
	f.api(http.MethodDelete, corePath, nil, bridgeAdminToken, http.StatusOK)
	readLogs(corePath, &coreLogs)
	readLogs(appPath, &appLogs)
	if len(coreLogs) != 0 || !slices.ContainsFunc(appLogs, func(entry logging.ToolLogEntry) bool { return entry.Tag == "core.stop" }) {
		t.Fatal("clearing core logs did not preserve the application history")
	}
}
