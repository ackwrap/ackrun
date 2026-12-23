//go:build with_ai

package service

import (
	"context"
	"net/http"
	"time"

	"github.com/ackwrap/ackrun/internal/ai/gateway"
	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/model"
)

// ProbeNetwork is explicit and local-management only. Use the saved exit and
// fixed checkup endpoints. Never forward provider credentials or a user URL.
func (a *AIGateway) ProbeNetwork(ctx context.Context, id string) (map[string]any, string) {
	a.mu.Lock()
	if a.closed {
		a.mu.Unlock()
		return nil, "AI_UNAVAILABLE"
	}
	w, err := a.workspace()
	if err != nil {
		a.mu.Unlock()
		return nil, "AI_STORE"
	}
	exit := w.Settings.NetworkExit
	if id != "" {
		p := aiProvider(w, id)
		if p == nil {
			a.mu.Unlock()
			return nil, "AI_CHANGED"
		}
		if localAIProvider(p.BaseURL) {
			a.mu.Unlock()
			return nil, "AI_EXIT_LOCAL"
		}
		if p.NetworkExit.Mode != "" {
			exit = p.NetworkExit
		}
	}
	a.mu.Unlock()

	start := time.Now()
	ctx, cancel := context.WithTimeout(ctx, checkupTotalTimeout)
	defer cancel()
	trace := &model.AINetworkTrace{}
	ctx = gateway.WithNetworkTrace(ctx, trace)
	client := &http.Client{
		Transport:     aiProviderTransport{network: &a.network, id: id, fixed: &exit},
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
	}
	sample, err := fetchCFTrace(ctx, client, checkupTraceIPv4URL, false)
	// IPv6-only exits are valid. Never switch policy or fall back to direct.
	if err != nil && ctx.Err() == nil && trace.Error != "AI_EXIT_UNAVAILABLE" {
		sample, err = fetchCFTrace(ctx, client, checkupTraceIPv6URL, true)
	}
	ms := time.Since(start).Milliseconds()
	result := map[string]any{"ok": err == nil, "network": trace, "latency_ms": ms}
	if err != nil {
		code := trace.Error
		if code == "" {
			code = aiNetworkCode(err)
		}
		result["code"] = code
	} else {
		result["ip"] = sample.IP
	}
	logging.Info("ai.network.probe", "AI network probe finished (ok=%t, latency=%dms)", err == nil, ms)
	return result, ""
}
