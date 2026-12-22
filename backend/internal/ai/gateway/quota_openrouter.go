//go:build with_ai

package gateway

import (
	"encoding/json"
	"time"

	"github.com/ackwrap/ackrun/internal/model"
)

const openRouterKeyURL = "https://openrouter.ai/api/v1/key"

// Null limits and missing balances have no percentage. A reported zero
// remaining balance, on the other hand, is an exhausted window.
func readOpenRouterQuota(body []byte, q *model.AIProviderQuota) bool {
	var response struct {
		Data *struct {
			Limit     *float64 `json:"limit"`
			Remaining *float64 `json:"limit_remaining"`
			Reset     string   `json:"limit_reset"`
			ExpiresAt string   `json:"expires_at"`
			Budget    *struct {
				Limit     *float64 `json:"limit_usd"`
				Remaining *float64 `json:"remaining_usd"`
				Reset     string   `json:"reset_interval"`
				ResetsAt  string   `json:"resets_at"`
			} `json:"effective_budget"`
			Free *struct {
				Limit     *float64 `json:"limit"`
				Remaining *float64 `json:"remaining"`
			} `json:"free_model_daily_requests"`
		} `json:"data"`
	}
	if json.Unmarshal(body, &response) != nil || response.Data == nil {
		return false
	}
	d := response.Data
	if t, err := time.Parse(time.RFC3339, d.ExpiresAt); err == nil {
		q.ExpiresAt = t.UnixMilli()
	}
	add := func(name, unit, reset, resetsAt string, limit, remaining *float64) {
		if limit == nil || remaining == nil || *limit < 0 {
			return
		}
		switch reset {
		case "daily", "weekly", "monthly":
			name += " · " + reset
		}
		pct := 100.0
		if *limit > 0 {
			pct = clampQuotaPct(100 * (1 - *remaining / *limit))
		} else if *remaining > 0 {
			return
		}
		w := model.AIQuotaWindow{Name: name, Unit: unit, Limit: *limit, Amount: max(0, *limit-*remaining), UsedPercent: pct}
		if t, err := time.Parse(time.RFC3339, resetsAt); err == nil {
			w.ResetsAt = t.UnixMilli()
		}
		q.Windows = append(q.Windows, w)
	}
	if b := d.Budget; b != nil {
		add("Budget", "USD", b.Reset, b.ResetsAt, b.Limit, b.Remaining)
	}
	if len(q.Windows) == 0 {
		add("Key", "USD", d.Reset, "", d.Limit, d.Remaining)
	}
	if f := d.Free; f != nil {
		add("Free models", "requests", "daily", "", f.Limit, f.Remaining)
	}
	return true
}
