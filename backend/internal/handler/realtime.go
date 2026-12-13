package handler

import (
	"net/http"

	"github.com/gin-gonic/gin"
	"github.com/gorilla/websocket"

	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/service"
)

var upgrader = websocket.Upgrader{
	CheckOrigin: func(r *http.Request) bool { return true },
}

type RealtimeHandler struct {
	reconciler *service.ConfigReconcileService
	svc        *service.RealtimeService
	runtime    *service.RuntimeService
	config     *service.ConfigService
}

func NewRealtimeHandler(
	svc *service.RealtimeService,
	rt *service.RuntimeService,
	cfg *service.ConfigService,
) *RealtimeHandler {
	return &RealtimeHandler{
		svc:     svc,
		runtime: rt,
		config:  cfg,
	}
}

func (h *RealtimeHandler) SetConfigReconciler(reconciler *service.ConfigReconcileService) {
	h.reconciler = reconciler
}

func (h *RealtimeHandler) HandleWS(c *gin.Context) {
	conn, err := upgrader.Upgrade(c.Writer, c.Request, nil)
	if err != nil {
		return
	}

	if !h.svc.AddClientWithInitialState(conn, h.initialState) {
		return
	}
	defer h.svc.RemoveClient(conn)

	for {
		var command model.WSCommand
		if err := conn.ReadJSON(&command); err != nil {
			break
		}
		h.svc.HandleCommand(conn, command)
	}
}

func (h *RealtimeHandler) initialState() []model.WSEvent {
	events := make([]model.WSEvent, 0, 4)
	var runtimeStatus string
	if rt, err := h.runtime.GetStatus(); err == nil {
		runtimeStatus = string(rt.Status)
		events = append(events, model.WSEvent{Type: "runtime.status", Time: 0, Data: rt})
	}
	events = append(events, model.WSEvent{Type: "installer.status", Time: 0, Data: service.EmbeddedInstallStatus()})
	if status, err := h.config.GetConfigStatus(); err == nil {
		events = append(events, model.WSEvent{Type: "config.status", Time: 0, Data: status})
	}
	switch model.RuntimeStatus(runtimeStatus) {
	case model.RuntimeRunning, model.RuntimeStopped, model.RuntimeError:
		events = append(events, model.WSEvent{
			Type: "core.status", Time: 0, Data: map[string]any{"status": runtimeStatus, "pid": 0},
		})
	}
	if h.reconciler != nil {
		events = append(events, model.WSEvent{Type: "config.reconcile", Data: h.reconciler.State()})
	}
	return events
}
