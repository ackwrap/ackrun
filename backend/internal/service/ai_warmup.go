//go:build with_ai

package service

import (
	"context"
	"crypto/rand"
	"slices"
	"strings"
	"time"

	"github.com/ackwrap/ackrun/internal/ai/gateway"
	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/model"
)

func validWarmupHM(hm string) bool {
	hm = strings.TrimSpace(hm)
	if hm == "" {
		return true
	}
	_, err := time.Parse("15:04", hm)
	return err == nil
}

func (a *AIGateway) saveWarmupSettingsLocked(w *model.AIWorkspace, edit model.AIEdit) string {
	ws := edit.Warmup
	if len(ws.Rules) > 16 {
		return "AI_INVALID"
	}
	prevByID := make(map[string]model.AIWarmupRule, len(w.Settings.Warmup.Rules))
	for _, r := range w.Settings.Warmup.Rules {
		prevByID[r.ID] = r
	}
	clean := make([]model.AIWarmupRule, 0, len(ws.Rules))
	seenIDs := map[string]bool{}
	for _, r := range ws.Rules {
		r.ID = strings.TrimSpace(r.ID)
		if r.ID == "" {
			r.ID = "wu-" + rand.Text()
		}
		if seenIDs[r.ID] {
			return "AI_INVALID"
		}
		seenIDs[r.ID] = true
		r.Name = strings.TrimSpace(r.Name)
		r.ProviderID = strings.TrimSpace(r.ProviderID)
		r.AccountID = strings.TrimSpace(r.AccountID)
		r.Model = strings.TrimSpace(r.Model)
		r.ScheduleHM = strings.TrimSpace(r.ScheduleHM)
		if !aiName(r.Name, 96) || r.ProviderID == "" || !aiName(r.Model, 256) || !validWarmupHM(r.ScheduleHM) {
			return "AI_INVALID"
		}
		if r.IntervalMinutes != 0 && (r.IntervalMinutes < 60 || r.IntervalMinutes > 1440) {
			return "AI_INVALID"
		}
		if r.ScheduleHM == "" && r.IntervalMinutes == 0 {
			r.IntervalMinutes = 300 // default 5h window
		}
		p := aiProvider(w, r.ProviderID)
		if p == nil {
			return "AI_CHANGED"
		}
		if r.AccountID != "" && !slices.ContainsFunc(p.Accounts, func(c model.AIAccount) bool { return c.ID == r.AccountID }) {
			return "AI_ACCOUNT_CHANGED"
		}
		if prev, ok := prevByID[r.ID]; ok {
			r.LastRunAt = prev.LastRunAt
			r.LastStatus = prev.LastStatus
			r.LastError = prev.LastError
		}
		clean = append(clean, r)
	}
	w.Settings.Warmup = model.AIWarmupSettings{
		Enabled: ws.Enabled,
		Rules:   clean,
	}
	if a.db.SaveAISettings(w.Settings) != nil {
		return "AI_STORE"
	}
	a.scheduleWarmupLocked(w)
	logging.Info("ai.warmup.settings", "Updated AI warmup schedule (enabled=%t rules=%d)", ws.Enabled, len(clean))
	a.emit("ai.gateway", map[string]any{"action": "warmup_settings", "enabled": ws.Enabled})
	return ""
}

func (a *AIGateway) stopWarmupLocked() {
	if a.warmupTimer != nil {
		a.warmupTimer.Stop()
		a.warmupTimer = nil
	}
}

func nextWarmupDelay(rule model.AIWarmupRule, now time.Time) time.Duration {
	if rule.ScheduleHM != "" {
		t, err := time.ParseInLocation("15:04", rule.ScheduleHM, time.Local)
		if err == nil {
			next := time.Date(now.Year(), now.Month(), now.Day(), t.Hour(), t.Minute(), 0, 0, time.Local)
			if !next.After(now) {
				next = next.Add(24 * time.Hour)
			}
			return next.Sub(now)
		}
	}
	mins := rule.IntervalMinutes
	if mins < 60 {
		mins = 300
	}
	interval := time.Duration(mins) * time.Minute
	if rule.LastRunAt > 0 {
		elapsed := now.Sub(time.UnixMilli(rule.LastRunAt))
		if elapsed < interval {
			return interval - elapsed
		}
		return 2 * time.Second
	}
	return interval
}

func (a *AIGateway) scheduleWarmupLocked(w *model.AIWorkspace) {
	a.stopWarmupLocked()
	if a.closed || w == nil || !w.Settings.Warmup.Enabled {
		return
	}
	now := time.Now()
	var soonest time.Duration
	var dueID string
	for _, r := range w.Settings.Warmup.Rules {
		if !r.Enabled {
			continue
		}
		d := nextWarmupDelay(r, now)
		if dueID == "" || d < soonest {
			soonest = d
			dueID = r.ID
		}
	}
	if dueID == "" {
		return
	}
	a.warmupTimer = time.AfterFunc(soonest, func() {
		_, _ = a.RunWarmup(context.Background(), dueID)
		a.mu.Lock()
		defer a.mu.Unlock()
		if a.closed {
			return
		}
		if cur, err := a.workspace(); err == nil {
			a.scheduleWarmupLocked(cur)
		}
	})
}

// RunWarmup executes a single warmup rule immediately (either on user click or
// when its opt-in schedule fires) using the provider's configured AI network exit.
func (a *AIGateway) RunWarmup(ctx context.Context, ruleID string) (map[string]any, string) {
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
	idx := slices.IndexFunc(w.Settings.Warmup.Rules, func(r model.AIWarmupRule) bool { return r.ID == strings.TrimSpace(ruleID) })
	if idx < 0 {
		a.mu.Unlock()
		return nil, "AI_CHANGED"
	}
	rule := w.Settings.Warmup.Rules[idx]
	p := aiProvider(w, rule.ProviderID)
	if p == nil || !p.Enabled {
		a.mu.Unlock()
		return nil, "AI_CHANGED"
	}
	accounts, code := a.accountsFor(w, *p, "", "")
	if code != "" || len(accounts) == 0 {
		a.mu.Unlock()
		if code == "" {
			code = "AI_ACCOUNT_UNAVAILABLE"
		}
		return nil, code
	}
	selected := accounts[0]
	if rule.AccountID != "" {
		found := false
		for _, acct := range accounts {
			if acct.ID == rule.AccountID {
				selected = acct
				found = true
				break
			}
		}
		if !found {
			a.mu.Unlock()
			return nil, "AI_ACCOUNT_UNAVAILABLE"
		}
	}
	entry := gateway.Entry{
		Transport:       a.network.provider(p.ID),
		Provider:        *p,
		Key:             selected.Key,
		AccountID:       selected.ID,
		AccountName:     selected.Name,
		AccountKind:     selected.Kind,
		AccountRevision: selected.Revision,
		Model:           rule.Model,
	}
	a.mu.Unlock()

	statusCode, errCode := gateway.WarmupEntry(ctx, entry, rule.Model)
	nowMs := time.Now().UnixMilli()

	a.mu.Lock()
	defer a.mu.Unlock()
	if !a.closed {
		if latest, lerr := a.workspace(); lerr == nil {
			if i := slices.IndexFunc(latest.Settings.Warmup.Rules, func(r model.AIWarmupRule) bool { return r.ID == rule.ID }); i >= 0 {
				latest.Settings.Warmup.Rules[i].LastRunAt = nowMs
				if errCode == "" {
					latest.Settings.Warmup.Rules[i].LastStatus = "ok"
					latest.Settings.Warmup.Rules[i].LastError = ""
				} else {
					latest.Settings.Warmup.Rules[i].LastStatus = "failed"
					latest.Settings.Warmup.Rules[i].LastError = errCode
				}
				_ = a.db.SaveAISettings(latest.Settings)
				rule = latest.Settings.Warmup.Rules[i]
			}
		}
	}
	logging.Info("ai.warmup.run", "Executed AI warmup rule (id=%s ok=%t code=%s)", rule.ID, errCode == "", errCode)
	a.emit("ai.gateway", map[string]any{"action": "warmup_run", "id": rule.ID, "ok": errCode == ""})
	return map[string]any{
		"warmup": map[string]any{
			"rule_id":     rule.ID,
			"ok":          errCode == "",
			"status_code": statusCode,
			"error":       errCode,
			"ran_at":      nowMs,
		},
	}, ""
}
