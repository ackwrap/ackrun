//go:build with_ai

package service

import (
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"slices"
	"time"

	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/store"
)

func aiDigest(v any) string {
	b, _ := json.Marshal(v)
	sum := sha256.Sum256(b)
	return hex.EncodeToString(sum[:])
}
func switchRevision(st model.AIStatus, w *model.AIWorkspace) string {
	return aiDigest([]any{st.Instance, st.Source, st.Model, w.Providers, w.Routes, w.Settings.ClientBindings, w.Settings.Profiles})
}
func addAlert(n *store.AINotices, alerts *[]model.AIAlert, kind string, now time.Time) {
	item := model.AIAlert{ID: rand.Text(), Kind: kind, At: now.UnixMilli()}
	*alerts = append(*alerts, item)
	n.Latest = append([]model.AIAlert{item}, n.Latest...)
	if len(n.Latest) > 8 {
		n.Latest = n.Latest[:8]
	}
}
func (a *AIGateway) emitAlerts(alerts []model.AIAlert) {
	for _, item := range alerts {
		logging.Info("ai.alert", "AI reminder issued (%s)", item.Kind)
		a.emit("ai.alert", item)
	}
}
func requestAlerts(n *store.AINotices, b model.AIBudget, s model.AISettings, r model.AIRequest, now time.Time) (alerts []model.AIAlert, exceeded bool) {
	for k, end := range n.Marks {
		if end < now.AddDate(0, 0, -1).UnixMilli() {
			delete(n.Marks, k)
		}
	}
	if r.Priced {
		for _, period := range []struct {
			kind         string
			spent, limit float64
			end          time.Time
		}{
			{"day", b.Day, s.DailyBudgetUSD, time.Date(now.Year(), now.Month(), now.Day()+1, 0, 0, 0, 0, now.Location())},
			{"month", b.Month, s.MonthlyBudgetUSD, time.Date(now.Year(), now.Month()+1, 1, 0, 0, 0, 0, now.Location())},
		} {
			if period.limit <= 0 || period.spent < period.limit {
				continue
			}
			key := fmt.Sprintf("%s/%g", period.kind, period.limit)
			if n.Marks[key] != period.end.UnixMilli() {
				n.Marks[key] = period.end.UnixMilli()
				exceeded = true
			}
			if s.Alerts.Budget && n.Marks["sent/"+key] != period.end.UnixMilli() {
				n.Marks["sent/"+key] = period.end.UnixMilli()
				addAlert(n, &alerts, period.kind, now)
			}
		}
	}
	if s.Alerts.Failures > 0 {
		key := aiDigest([]string{r.Route, r.Provider, r.Model})
		if r.Status < 400 {
			delete(n.Failures, key)
		} else if n.Failures[key] < s.Alerts.Failures {
			if len(n.Failures) >= 1024 && n.Failures[key] == 0 {
				for old := range n.Failures {
					delete(n.Failures, old)
					break
				}
			}
			n.Failures[key]++
			if n.Failures[key] == s.Alerts.Failures {
				addAlert(n, &alerts, "failures", now)
			}
		}
	}
	return
}

// As in upstream provider/quota_alert.go, identify a window by account and
// reset, allowing small drift. Only reuse snapshots explicitly fetched by the user.
func (a *AIGateway) scheduleQuotaLocked(w *model.AIWorkspace) {
	if a.quotaTimer != nil {
		a.quotaTimer.Stop()
		a.quotaTimer = nil
	}
	if !w.Settings.Alerts.Quota || a.closed {
		return
	}
	now := time.Now()
	due := map[string]int64{}
	var next time.Time
	for _, q := range a.quotaCache {
		p := aiProvider(w, q.ProviderID)
		if p == nil || !p.Enabled || q.Error != "" || !q.Supported || q.CheckedAt <= 0 || q.ExpiresAt > 0 && q.ExpiresAt <= now.UnixMilli() {
			continue
		}
		if q.AccountID != "" && !slices.ContainsFunc(p.Accounts, func(c model.AIAccount) bool {
			return c.ID == q.AccountID && c.Enabled && c.Revision == q.AccountRevision
		}) {
			continue
		}
		for _, v := range q.Windows {
			reset := v.ResetsAt
			if reset < 100000000000 {
				reset *= 1000
			}
			if reset <= now.UnixMilli() {
				continue
			}
			at := time.UnixMilli(reset).Add(-15 * time.Minute)
			if at.After(now) {
				if next.IsZero() || at.Before(next) {
					next = at
				}
				continue
			}
			due[aiDigest([]any{p.ID, q.AccountID, q.AccountRevision, v.Name})] = reset
		}
	}
	if !next.IsZero() {
		a.quotaTimer = time.AfterFunc(time.Until(next), func() {
			a.mu.Lock()
			defer a.mu.Unlock()
			if !a.closed {
				if w, err := a.workspace(); err == nil {
					a.scheduleQuotaLocked(w)
				}
			}
		})
	}
	if len(due) == 0 {
		return
	}
	var alerts []model.AIAlert
	err := a.db.UpdateAINotices(func(n *store.AINotices, _ model.AIBudget, s model.AISettings) {
		if !s.Alerts.Quota {
			return
		}
		for key, end := range due {
			delta := end - n.Marks[key]
			if delta <= (10*time.Minute).Milliseconds() && delta >= -(10*time.Minute).Milliseconds() {
				continue
			}
			n.Marks[key] = end
			if len(alerts) == 0 {
				addAlert(n, &alerts, "quota", now)
			}
		}
	})
	if err == nil {
		a.emitAlerts(alerts)
	} else {
		logging.Error("ai.alert.save", "Cannot save AI reminder")
	}
}
