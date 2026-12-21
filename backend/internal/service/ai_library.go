//go:build with_ai

package service

import (
	"context"
	"crypto/rand"
	"errors"
	"slices"
	"strings"
	"sync/atomic"
	"unicode"

	"github.com/ackwrap/ackrun/internal/ai/gateway"
	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/paths"
	"github.com/ackwrap/ackrun/internal/store"
)

type aiLibrary struct {
	db       *store.Store
	paths    *paths.Paths
	realtime atomic.Pointer[RealtimeService]
	ready    bool
}

func (a *AIGateway) Configure(db *store.Store, p *paths.Paths) { a.db = db; a.paths = p }

func (a *AIGateway) workspace() (*model.AIWorkspace, error) {
	if a.db == nil {
		return nil, errors.New("AI store unavailable")
	}
	if !a.ready {
		if err := a.db.InitAI(); err != nil {
			return nil, err
		}
		a.ready = true
	}
	return a.db.AIWorkspace()
}

func (a *AIGateway) recorder() func(model.AIRequest) {
	if a.db == nil {
		return nil
	}
	return func(r model.AIRequest) {
		retention := 30
		var dailyBudget, monthlyBudget float64
		if w, err := a.db.AIWorkspace(); err == nil {
			retention = w.Settings.RetentionDays
			dailyBudget = w.Settings.DailyBudgetUSD
			monthlyBudget = w.Settings.MonthlyBudgetUSD
		}
		if err := a.db.RecordAI(r, retention); err != nil {
			logging.Error("ai.usage.write", "Cannot save request metadata")
		}
		a.emit("ai.request", r)
		if r.Priced && (dailyBudget > 0 || monthlyBudget > 0) {
			daySpent, monthSpent := a.db.AIBudgetSpend()
			if (dailyBudget > 0 && daySpent >= dailyBudget) || (monthlyBudget > 0 && monthSpent >= monthlyBudget) {
				a.emit("ai.budget", map[string]any{
					"daily_spent_usd":    daySpent,
					"daily_budget_usd":   dailyBudget,
					"monthly_spent_usd":  monthSpent,
					"monthly_budget_usd": monthlyBudget,
					"exceeded":           true,
				})
			}
		}
	}
}

func (a *AIGateway) History(days int) (model.AIHistory, string) {
	a.mu.Lock()
	defer a.mu.Unlock()
	if a.closed || a.db == nil {
		return model.AIHistory{}, "AI_UNAVAILABLE"
	}
	if !a.ready {
		if _, err := a.workspace(); err != nil {
			return model.AIHistory{}, "AI_STORE"
		}
	}
	h, err := a.db.AIHistory(days)
	if err != nil {
		return h, "AI_STORE"
	}
	return h, ""
}

func aiProvider(w *model.AIWorkspace, id string) *model.AIProvider {
	for i := range w.Providers {
		if w.Providers[i].ID == id {
			return &w.Providers[i]
		}
	}
	return nil
}

func aiName(v string, n int) bool {
	return v != "" && len(v) <= n && strings.IndexFunc(v, unicode.IsControl) < 0
}

func (a *AIGateway) cipherForAI(w *model.AIWorkspace) (*secretCipher, error) {
	create := !slices.ContainsFunc(w.Providers, func(p model.AIProvider) bool { return p.HasKey })
	return loadOrCreateSecretCipher(a.paths.AISecretKeyPath(), create, errors.New("AI credential key unavailable"))
}

func (a *AIGateway) Edit(edit model.AIEdit) string {
	a.mu.Lock()
	defer a.mu.Unlock()
	if a.closed {
		return "AI_UNAVAILABLE"
	}
	w, err := a.workspace()
	if err != nil {
		return "AI_STORE"
	}
	id := edit.ID
	if edit.Action == "provider" {
		id = edit.Provider.ID
	}
	if edit.Action == "route" {
		id = edit.Route.ID
	}
	if edit.Action == "settings" {
		s := edit.Settings
		if s.RetentionDays < 1 || s.RetentionDays > 365 || s.DailyBudgetUSD < 0 || s.MonthlyBudgetUSD < 0 || s.DailyBudgetUSD > 1e6 || s.MonthlyBudgetUSD > 1e6 {
			return "AI_INVALID"
		}
		if a.db.SaveAISettings(s) != nil {
			return "AI_STORE"
		}
		logging.Info("ai.settings.save", "AI workspace settings updated")
		a.emit("ai.budget", map[string]any{
			"retention_days":     s.RetentionDays,
			"daily_budget_usd":   s.DailyBudgetUSD,
			"monthly_budget_usd": s.MonthlyBudgetUSD,
		})
		return ""
	}
	if edit.Action == "model_spec" {
		p := aiProvider(w, id)
		sp := edit.ModelSpec
		sp.ID = strings.TrimSpace(sp.ID)
		sp.Alias = strings.TrimSpace(sp.Alias)
		if p == nil || !aiName(sp.ID, 256) || (sp.Alias != "" && !aiName(sp.Alias, 256)) ||
			sp.ContextWindow < 0 || sp.ContextWindow > 100_000_000 ||
			sp.InputPrice < 0 || sp.OutputPrice < 0 || sp.CacheReadPrice < 0 || sp.CacheWritePrice < 0 ||
			sp.InputPrice > 1e6 || sp.OutputPrice > 1e6 || sp.CacheReadPrice > 1e6 || sp.CacheWritePrice > 1e6 {
			return "AI_INVALID"
		}
		if !slices.Contains(p.Models, sp.ID) {
			if len(p.Models) >= 128 {
				return "AI_MODEL_LIMIT"
			}
			p.Models = append(p.Models, sp.ID)
		}
		replaced := false
		for i := range p.ModelCatalog {
			if p.ModelCatalog[i].ID == sp.ID {
				p.ModelCatalog[i] = sp
				replaced = true
				break
			}
		}
		if !replaced {
			p.ModelCatalog = append(p.ModelCatalog, sp)
		}
		encrypted, nonce, e := a.db.AISecret(id)
		if e != nil || a.db.SaveAIProvider(*p, encrypted, nonce) != nil {
			return "AI_STORE"
		}
		// Immediately refresh active gateway plan so model disable/alias/price takes effect live.
		if a.active != nil && a.active.Uses(id) {
			st := a.active.Status()
			if plan, code := a.resolve(model.AIStart{Source: st.Source, Model: st.Model}); code == "" {
				a.active.RefreshPlan(plan)
			}
		}
		logging.Info("ai.model.spec", "Updated model metadata")
		a.emit("ai.provider", map[string]any{"action": "model_spec", "id": id, "model": sp.ID, "disabled": sp.Disabled})
		return ""
	}
	if edit.Action == "save_model" {
		p := aiProvider(w, id)
		if p == nil || !aiName(edit.Model, 256) {
			return "AI_INVALID"
		}
		if slices.Contains(p.Models, edit.Model) {
			return ""
		}
		if len(p.Models) >= 128 {
			return "AI_MODEL_LIMIT"
		}
		p.Models = append(p.Models, edit.Model)
		encrypted, nonce, e := a.db.AISecret(id)
		if e != nil || a.db.SaveAIProvider(*p, encrypted, nonce) != nil {
			return "AI_STORE"
		}
		logging.Info("ai.model.save", "Added model to provider")
		return ""
	}
	if id != "" && a.active != nil && a.active.Uses(id) {
		return "AI_IN_USE"
	}
	switch edit.Action {
	case "delete_provider":
		for _, route := range w.Routes {
			for _, m := range route.Members {
				if m.Provider == id {
					return "AI_REFERENCED"
				}
			}
		}
		err = a.db.DeleteAIItem(id, false)
	case "delete_route":
		err = a.db.DeleteAIItem(id, true)
	case "provider":
		p := edit.Provider
		p.Name = strings.TrimSpace(p.Name)
		p.BaseURL = strings.TrimRight(strings.TrimSpace(p.BaseURL), "/")
		old := aiProvider(w, id)
		if id == "" {
			p.ID = "p-" + rand.Text()
		} else if old == nil {
			return "AI_CHANGED"
		}
		if !aiName(p.Name, 96) || len(p.BaseURL) > 2048 || len(p.Models) > 128 ||
			p.InputPrice < 0 || p.OutputPrice < 0 || p.CacheReadPrice < 0 || p.CacheWritePrice < 0 ||
			p.InputPrice > 1e6 || p.OutputPrice > 1e6 || p.CacheReadPrice > 1e6 || p.CacheWritePrice > 1e6 ||
			p.TimeoutSec < 0 || p.TimeoutSec > 1800 {
			return "AI_INVALID"
		}
		for _, m := range p.Models {
			if !aiName(m, 256) {
				return "AI_INVALID"
			}
		}
		for _, other := range w.Providers {
			if other.ID != id && strings.EqualFold(other.Name, p.Name) {
				return "AI_DUPLICATE"
			}
		}
		if old != nil && old.Protocol != p.Protocol {
			for _, r := range w.Routes {
				for _, m := range r.Members {
					if m.Provider == id {
						return "AI_REFERENCED"
					}
				}
			}
		}
		var encrypted, nonce []byte
		key := edit.APIKey
		if old != nil && old.HasKey && key == "" && !edit.ClearKey {
			if old.BaseURL != p.BaseURL || old.Protocol != p.Protocol {
				return "AI_NEW_KEY"
			}
			encrypted, nonce, err = a.db.AISecret(id)
			if err != nil {
				return "AI_STORE"
			}
			key = "unchanged"
		} else if key != "" {
			if !aiName(key, 8192) {
				return "AI_INVALID"
			}
			cipher, e := a.cipherForAI(w)
			if e != nil {
				return "AI_SECRET"
			}
			encrypted, nonce, e = cipher.encrypt(p.ID, p.Protocol+"|"+p.BaseURL, []byte(key))
			if e != nil {
				return "AI_SECRET"
			}
		}
		if !gateway.ValidProvider(p.BaseURL, p.Protocol, key, 0) {
			return "AI_INVALID"
		}
		p.HasKey = len(encrypted) > 0
		err = a.db.SaveAIProvider(p, encrypted, nonce)
	case "route":
		r := edit.Route
		r.Name = strings.TrimSpace(r.Name)
		validStrategy := slices.Contains([]string{"priority", "round_robin", "weighted", "cost", "latency", "sticky"}, r.Strategy)
		if !aiName(r.Name, 96) || len(r.Members) < 1 || len(r.Members) > 8 || !validStrategy {
			return "AI_ROUTE"
		}
		if id == "" {
			r.ID = "r-" + rand.Text()
		} else if !slices.ContainsFunc(w.Routes, func(old model.AIRoute) bool { return old.ID == id }) {
			return "AI_CHANGED"
		}
		for _, other := range w.Routes {
			if other.ID != id && strings.EqualFold(other.Name, r.Name) {
				return "AI_DUPLICATE"
			}
		}
		for i, m := range r.Members {
			p := aiProvider(w, m.Provider)
			if p == nil || !p.Enabled || !aiName(m.Model, 256) || m.Weight < 0 || m.Weight > 1000 {
				return "AI_ROUTE"
			}
			for _, prev := range r.Members[:i] {
				if prev.Provider == m.Provider && prev.Model == m.Model {
					return "AI_ROUTE"
				}
			}
		}
		err = a.db.SaveAIRoute(r)
	default:
		return "AI_INVALID"
	}
	if err != nil {
		return "AI_STORE"
	}
	logging.Info("ai.workspace.change", "AI workspace updated (%s)", edit.Action)
	if edit.Action == "route" || edit.Action == "delete_route" {
		a.emit("ai.route", map[string]any{"action": edit.Action, "id": id})
	} else {
		a.emit("ai.provider", map[string]any{"action": edit.Action, "id": id})
	}
	return ""
}

func (a *AIGateway) TestProvider(ctx context.Context, id string) (model.AIProviderTestResult, string) {
	a.mu.Lock()
	if a.closed {
		a.mu.Unlock()
		return model.AIProviderTestResult{}, "AI_UNAVAILABLE"
	}
	if strings.TrimSpace(id) == "" {
		a.mu.Unlock()
		return model.AIProviderTestResult{}, "AI_INVALID"
	}
	w, err := a.workspace()
	if err != nil {
		a.mu.Unlock()
		return model.AIProviderTestResult{}, "AI_STORE"
	}
	p := aiProvider(w, id)
	if p == nil {
		a.mu.Unlock()
		return model.AIProviderTestResult{}, "AI_CHANGED"
	}
	entry := gateway.Entry{Provider: *p}
	if p.HasKey {
		cipher, e := a.cipherForAI(w)
		if e != nil {
			a.mu.Unlock()
			return model.AIProviderTestResult{}, "AI_SECRET"
		}
		data, nonce, e := a.db.AISecret(p.ID)
		if e != nil || len(nonce) != cipher.aead.NonceSize() {
			a.mu.Unlock()
			return model.AIProviderTestResult{}, "AI_SECRET"
		}
		plain, e := cipher.decrypt(p.ID, p.Protocol+"|"+p.BaseURL, data, nonce)
		if e != nil {
			a.mu.Unlock()
			return model.AIProviderTestResult{}, "AI_SECRET"
		}
		entry.Key = string(plain)
		clearBytes(plain)
	}
	a.mu.Unlock()

	result := gateway.ProbeProvider(ctx, entry)
	logging.Info("ai.provider.test", "Provider directory check finished (ok=%t, status=%d, latency=%dms)", result.OK, result.StatusCode, result.LatencyMs)
	a.emit("ai.provider", map[string]any{
		"action":     "test",
		"id":         id,
		"ok":         result.OK,
		"kind":       result.Kind,
		"latency_ms": result.LatencyMs,
	})
	return result, ""
}

func (a *AIGateway) Quotas(ctx context.Context) (model.AIQuotas, string) {
	a.mu.Lock()
	if a.closed {
		a.mu.Unlock()
		return model.AIQuotas{}, "AI_UNAVAILABLE"
	}
	w, err := a.workspace()
	if err != nil {
		a.mu.Unlock()
		return model.AIQuotas{}, "AI_STORE"
	}
	entries := make([]gateway.Entry, 0, len(w.Providers))
	var cipher *secretCipher
	for _, p := range w.Providers {
		if !p.Enabled {
			continue
		}
		e := gateway.Entry{Provider: p}
		if p.HasKey {
			if cipher == nil {
				c, err := a.cipherForAI(w)
				if err != nil {
					a.mu.Unlock()
					return model.AIQuotas{}, "AI_SECRET"
				}
				cipher = c
			}
			data, nonce, err := a.db.AISecret(p.ID)
			if err == nil && len(nonce) == cipher.aead.NonceSize() {
				if plain, err := cipher.decrypt(p.ID, p.Protocol+"|"+p.BaseURL, data, nonce); err == nil {
					e.Key = string(plain)
					clearBytes(plain)
				}
			}
		}
		entries = append(entries, e)
	}
	a.mu.Unlock()

	out := model.AIQuotas{Providers: make([]model.AIProviderQuota, 0, len(entries))}
	for _, e := range entries {
		q := gateway.FetchProviderQuota(ctx, e)
		out.Providers = append(out.Providers, q)
	}
	a.emit("ai.quota", map[string]any{"count": len(out.Providers)})
	return out, ""
}

func (a *AIGateway) resolve(cfg model.AIStart) (gateway.Plan, string) {
	plan := gateway.Plan{ID: cfg.Source}
	if cfg.Source == "" {
		return plan, "AI_INVALID"
	}
	w, err := a.workspace()
	if err != nil {
		return plan, "AI_STORE"
	}
	if cfg.Model != "" {
		p := aiProvider(w, cfg.Source)
		if p == nil || !slices.Contains(p.Models, cfg.Model) {
			return plan, "AI_CHANGED"
		}
	}
	members := []model.AITarget{{Provider: cfg.Source, Model: cfg.Model, Weight: 1}}
	for _, r := range w.Routes {
		if r.ID == cfg.Source {
			plan.Name = r.Name
			plan.Strategy = r.Strategy
			plan.RoundRobin = r.Strategy == "round_robin"
			members = r.Members
			break
		}
	}
	for _, m := range members {
		p := aiProvider(w, m.Provider)
		if p == nil || !p.Enabled {
			return plan, "AI_CHANGED"
		}
		entry := gateway.Entry{Provider: *p, Model: m.Model, Weight: max(m.Weight, 1)}
		if p.HasKey {
			cipher, e := a.cipherForAI(w)
			if e != nil {
				return plan, "AI_SECRET"
			}
			data, nonce, e := a.db.AISecret(p.ID)
			if e != nil || len(nonce) != cipher.aead.NonceSize() {
				return plan, "AI_SECRET"
			}
			plain, e := cipher.decrypt(p.ID, p.Protocol+"|"+p.BaseURL, data, nonce)
			if e != nil {
				return plan, "AI_SECRET"
			}
			entry.Key = string(plain)
			clearBytes(plain)
		}
		plan.Entries = append(plan.Entries, entry)
	}
	return plan, ""
}

func (a *AIGateway) Switch(id, modelID string) string {
	a.mu.Lock()
	defer a.mu.Unlock()
	if a.active == nil {
		return "AI_STOPPED"
	}
	if id == "" {
		return "AI_INVALID"
	}
	plan, code := a.resolve(model.AIStart{Source: id, Model: modelID})
	if code != "" {
		return code
	}
	if !a.active.Switch(plan) {
		return "AI_PROTOCOL"
	}
	logging.Info("ai.route.switch", "Updated active AI destination")
	a.emit("ai.gateway", gatewayEventPayload(a.active.Status()))
	return ""
}
