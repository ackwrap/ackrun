//go:build with_ai

package service

import (
	"context"
	"sync"
	"time"

	"github.com/ackwrap/ackrun/internal/ai/gateway"
	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/model"
)

type AIGateway struct {
	aiLibrary
	network     aiNetwork
	mu          sync.Mutex
	active      *gateway.Server
	warmupTimer *time.Timer
	closed      bool
}

func (a *AIGateway) Status() model.AIStatus {
	a.mu.Lock()
	defer a.mu.Unlock()
	status := model.AIStatus{Available: !a.closed}
	if a.active != nil {
		status = a.active.Status()
	}
	if !a.closed && a.db != nil {
		w, err := a.workspace()
		if w != nil {
			var lastUsed map[string]int64
			if a.active != nil {
				lastUsed = a.active.KeyLastUsedSnapshot()
				a.active.FillUsage(w.Settings.GatewayKeys)
			} else if err == nil {
				err = a.db.AIKeyUsageToday(w.Settings.GatewayKeys)
			}
			for i := range w.Settings.GatewayKeys {
				w.Settings.GatewayKeys[i].KeyHash = ""
				if ts := lastUsed[w.Settings.GatewayKeys[i].ID]; ts > w.Settings.GatewayKeys[i].LastUsedAt {
					w.Settings.GatewayKeys[i].LastUsedAt = ts
				}
			}
		}
		if err == nil && w != nil {
			status.SwitchRevision = switchRevision(status, w)
			if b, e := a.db.AISpend(time.Now()); e == nil {
				status.Budget = &b
			}
			status.Alerts, _ = a.db.AIAlerts()
			status.CanUndo = a.db.HasAIUndo()
		}
		status.Workspace = w
		status.WorkspaceError = err != nil
	}
	return status
}

func (a *AIGateway) SetRealtime(rt *RealtimeService) {
	a.realtime.Store(rt)
}

func (a *AIGateway) emit(eventType string, data any) {
	if rt := a.realtime.Load(); rt != nil {
		rt.Broadcast(eventType, data)
	}
}

func gatewayEventPayload(s model.AIStatus) map[string]any {
	return map[string]any{
		"running":  s.Running,
		"port":     s.Port,
		"protocol": s.Protocol,
		"source":   s.Source,
		"model":    s.Model,
		"instance": s.Instance,
	}
}

func (a *AIGateway) Start(cfg model.AIStart) (model.AIStatus, string) {
	a.mu.Lock()
	defer a.mu.Unlock()
	if a.closed {
		return model.AIStatus{}, "AI_UNAVAILABLE"
	}
	if a.active != nil {
		return model.AIStatus{}, "AI_RUNNING"
	}
	a.pools = make(map[string]*gateway.AccountPool)
	defer func() {
		if a.active == nil {
			a.pools = nil
		}
	}()
	plan, code := a.resolve(cfg)
	if code != "" {
		return model.AIStatus{}, code
	}
	if !hasAvailableAccount(plan) {
		return model.AIStatus{}, "AI_ACCOUNT_UNAVAILABLE"
	}
	w, err := a.workspace()
	if err != nil || a.db.AIKeyUsageToday(w.Settings.GatewayKeys) != nil {
		return model.AIStatus{}, "AI_STORE"
	}
	bindings, code := a.bindingPlans(w.Settings.ClientBindings)
	if code != "" {
		return model.AIStatus{}, code
	}
	for _, target := range bindings {
		if !target.ValidForPort(cfg.Port) {
			return model.AIStatus{}, "AI_INVALID"
		}
	}
	for _, rule := range w.Settings.ConditionRules {
		if !rule.Enabled {
			continue
		}
		target, code := a.resolve(model.AIStart{Source: rule.TargetSource, Model: rule.TargetModel})
		if code != "" {
			return model.AIStatus{}, code
		}
		if !target.ValidForPort(cfg.Port) {
			return model.AIStatus{}, "AI_INVALID"
		}
	}
	server, key, code := gateway.ListenPlan(plan, cfg.Port, a.recorder())
	if code != "" {
		logging.Error("ai.gateway.start", "Gateway start failed (%s)", code)
		return model.AIStatus{}, code
	}
	a.active = server
	server.SetLiveEventHook(a.emit)
	a.syncGatewayRuntimeLocked()
	server.RestoreKeyUsage(w.Settings.GatewayKeys)
	logging.Info("ai.gateway.start", "Started local AI gateway")
	status := server.Status()
	a.emit("ai.gateway", gatewayEventPayload(status))
	status.AccessKey = key
	return status, ""
}

func (a *AIGateway) Models(ctx context.Context) (model.AIModels, string) {
	a.mu.Lock()
	active := a.active
	a.mu.Unlock()
	if active == nil {
		return model.AIModels{}, "AI_STOPPED"
	}
	result, code := active.Models(ctx)
	a.mu.Lock()
	defer a.mu.Unlock()
	if active != a.active {
		return model.AIModels{}, "AI_STOPPED"
	}
	return result, code
}

func (a *AIGateway) Stop() { a.stop(false) }

func (a *AIGateway) Close() { a.stop(true) }

func (a *AIGateway) stop(closing bool) {
	a.mu.Lock()
	defer a.mu.Unlock()
	a.closed = a.closed || closing
	if closing && a.quotaTimer != nil {
		a.quotaTimer.Stop()
		a.quotaTimer = nil
	}
	if closing {
		a.stopWarmupLocked()
	}
	a.pools = nil
	a.network.closeIdle()
	a.cancelAuthorization()
	if a.active != nil {
		a.active.Close()
		a.active = nil
		logging.Info("ai.gateway.stop", "Stopped local AI gateway")
		a.emit("ai.gateway", map[string]any{"running": false})
	}
}
