//go:build with_ai

package gateway

// Official provider plan quota parsers adapted from yetone/magpie
// internal/provider/planquota.go at commit
// f1ba51c1bd1151756d1f9b7c79ba2ed0ed2c4335 (MIT, see AI-Gateway-LICENSE.txt).
// Only officially documented key-based quota endpoints are queried; accounts
// without an official key endpoint are marked unsupported rather than scraped.

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"

	"github.com/ackwrap/ackrun/internal/model"
)

type planQuotaEndpoint struct {
	url    string
	bearer bool
	read   func(body []byte) (plan string, windows []model.AIQuotaWindow, err error)
}

func resolvePlanQuotaEndpoint(baseURL, apiKey string) (planQuotaEndpoint, bool) {
	u, err := url.Parse(strings.TrimSpace(baseURL))
	if err != nil || u.Hostname() == "" {
		return planQuotaEndpoint{}, false
	}
	host := strings.ToLower(u.Hostname())
	lowerBase := strings.ToLower(baseURL)

	if baseURL == "https://openrouter.ai/api/v1" {
		return planQuotaEndpoint{url: openRouterKeyURL, bearer: true}, true
	}
	if host == "opencode.ai" && strings.Contains(lowerBase, "/zen/go") {
		return planQuotaEndpoint{url: "https://opencode.ai/zen/go/v1/usage", bearer: true, read: readOpenCodeGoQuota}, true
	}
	switch host {
	case "open.bigmodel.cn":
		return planQuotaEndpoint{url: "https://open.bigmodel.cn/api/monitor/usage/quota/limit", bearer: false, read: readZhipuPlanQuota}, true
	case "api.z.ai":
		return planQuotaEndpoint{url: "https://api.z.ai/api/monitor/usage/quota/limit", bearer: false, read: readZhipuPlanQuota}, true
	case "api.kimi.com", "api.kimi.ai":
		if strings.Contains(lowerBase, "/coding") {
			root := strings.TrimRight(baseURL, "/")
			if idx := strings.Index(strings.ToLower(root), "/coding"); idx >= 0 {
				root = root[:idx+len("/coding")]
			}
			return planQuotaEndpoint{url: root + "/usages", bearer: true, read: readKimiCodeQuota}, true
		}
	case "api.minimaxi.com", "api.minimax.cn", "api.minimax.io":
		if (host == "api.minimaxi.com" || host == "api.minimax.cn") && strings.HasPrefix(apiKey, "sk-api-") {
			return planQuotaEndpoint{}, false
		}
		return planQuotaEndpoint{url: "https://" + host + "/v1/token_plan/remains", bearer: true, read: readMiniMaxPlanQuota}, true
	case "token-plan-cn.xiaomimimo.com", "token-plan-sgp.xiaomimimo.com", "token-plan-ams.xiaomimimo.com":
		return planQuotaEndpoint{url: "https://" + host + "/v1/platform/token_plan", bearer: true, read: readXiaomiTokenPlanQuota}, true
	case "api.synthetic.new":
		return planQuotaEndpoint{url: "https://api.synthetic.new/v2/quotas", bearer: true, read: readSyntheticPlanQuota}, true
	}
	return planQuotaEndpoint{}, false
}

// FetchProviderQuota queries an officially supported plan quota endpoint for
// entry. Providers without an official quota API return Supported=false.
func FetchProviderQuota(parent context.Context, entry Entry) model.AIProviderQuota {
	result := model.AIProviderQuota{
		ProviderID:   entry.Provider.ID,
		ProviderName: entry.Provider.Name,
	}
	ep, ok := resolvePlanQuotaEndpoint(entry.Provider.BaseURL, entry.Key)
	if !ok {
		return result
	}
	result.Supported = true
	if strings.TrimSpace(entry.Key) == "" {
		result.Error = "AI_QUOTA_AUTH"
		return result
	}
	ctx, cancel := context.WithTimeout(parent, 6*time.Second)
	defer cancel()
	client := &http.Client{
		Transport:     entry.Transport,
		Timeout:       6 * time.Second,
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
	}
	return fetchQuotaFromEndpoint(ctx, client, ep, entry)
}

func fetchQuotaFromEndpoint(ctx context.Context, client *http.Client, ep planQuotaEndpoint, entry Entry) model.AIProviderQuota {
	result := model.AIProviderQuota{
		ProviderID:   entry.Provider.ID,
		ProviderName: entry.Provider.Name,
		Supported:    true,
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, ep.url, nil)
	if err != nil {
		result.Error = "AI_QUOTA_FAILED"
		return result
	}
	req.Header.Set("Accept", "application/json")
	if ep.bearer {
		req.Header.Set("Authorization", "Bearer "+entry.Key)
	} else {
		req.Header.Set("Authorization", entry.Key)
	}
	resp, err := client.Do(req)
	if err != nil {
		if code := NetworkErrorCode(err); code != "" {
			result.Error = code
			return result
		}
		if ctx.Err() == context.DeadlineExceeded {
			result.Error = "AI_QUOTA_TIMEOUT"
		} else {
			result.Error = "AI_QUOTA_FAILED"
		}
		return result
	}
	defer resp.Body.Close()
	switch resp.StatusCode {
	case 200:
	case 401, 403:
		result.Error = "AI_QUOTA_AUTH"
		return result
	case 429:
		result.Error = "AI_QUOTA_LIMIT"
		return result
	default:
		result.Error = "AI_QUOTA_FAILED"
		return result
	}
	const maxQuotaBody = 1 << 20
	body, err := io.ReadAll(io.LimitReader(resp.Body, maxQuotaBody+1))
	if code := NetworkErrorCode(err); code != "" {
		result.Error = code
		return result
	}
	if err != nil || len(body) > maxQuotaBody {
		result.Error = "AI_QUOTA_FAILED"
		return result
	}
	if ep.url == openRouterKeyURL {
		if !readOpenRouterQuota(body, &result) {
			result.Error = "AI_QUOTA_FORMAT"
		}
		return result
	}
	plan, windows, err := ep.read(body)
	if err != nil {
		result.Error = "AI_QUOTA_FORMAT"
		return result
	}
	result.Plan = plan
	result.Windows = windows
	return result
}

func quotaNumber(v any) (float64, bool) {
	switch x := v.(type) {
	case float64:
		return x, true
	case string:
		f, err := strconv.ParseFloat(strings.TrimSpace(x), 64)
		return f, err == nil
	}
	return 0, false
}

func clampQuotaPct(v float64) float64 {
	return max(0, min(100, v))
}

func readZhipuPlanQuota(b []byte) (string, []model.AIQuotaWindow, error) {
	var r struct {
		Success *bool  `json:"success"`
		Msg     string `json:"msg"`
		Data    *struct {
			Level  string `json:"level"`
			Limits []struct {
				Type          string   `json:"type"`
				Unit          int      `json:"unit"`
				Number        int      `json:"number"`
				Percentage    *float64 `json:"percentage"`
				NextResetTime int64    `json:"nextResetTime"`
			} `json:"limits"`
		} `json:"data"`
	}
	if err := json.Unmarshal(b, &r); err != nil {
		return "", nil, err
	}
	if (r.Success != nil && !*r.Success) || r.Data == nil {
		return "", nil, errors.New("no zhipu plan data")
	}
	out := make([]model.AIQuotaWindow, 0, len(r.Data.Limits))
	for _, l := range r.Data.Limits {
		w := model.AIQuotaWindow{}
		if l.Percentage == nil {
			continue
		}
		w.UsedPercent = clampQuotaPct(*l.Percentage)
		if l.NextResetTime > 0 {
			w.ResetsAt = l.NextResetTime
			if w.ResetsAt < 1e11 {
				w.ResetsAt *= 1000
			}
		}
		switch {
		case strings.EqualFold(l.Type, "TIME_LIMIT"):
			w.Name, w.Aside = "MCP · Month", true
		case l.Unit == 3:
			n := max(l.Number, 1)
			if l.Number <= 0 {
				n = 5
			}
			w.Name = fmt.Sprintf("%d hours", n)
		case l.Unit == 6:
			w.Name = "7 days"
		default:
			w.Name = "Allowance"
		}
		out = append(out, w)
	}
	return r.Data.Level, out, nil
}

func readOpenCodeGoQuota(b []byte) (string, []model.AIQuotaWindow, error) {
	type window struct {
		Percent  *float64 `json:"percent"`
		ResetsAt string   `json:"resetsAt"`
	}
	var r struct {
		Usage map[string]window `json:"usage"`
	}
	if err := json.Unmarshal(b, &r); err != nil {
		return "", nil, err
	}
	var out []model.AIQuotaWindow
	for _, spec := range []struct{ key, name string }{
		{"rolling", "5 hours"},
		{"weekly", "7 days"},
		{"monthly", "Month"},
	} {
		w, ok := r.Usage[spec.key]
		if !ok || w.Percent == nil {
			continue
		}
		q := model.AIQuotaWindow{Name: spec.name, UsedPercent: clampQuotaPct(*w.Percent)}
		if t, err := time.Parse(time.RFC3339, w.ResetsAt); err == nil && *w.Percent > 0 {
			q.ResetsAt = t.UnixMilli()
		}
		out = append(out, q)
	}
	if len(out) == 0 {
		return "", nil, errors.New("no opencode go windows")
	}
	return "OpenCode Go", out, nil
}

func readXiaomiTokenPlanQuota(b []byte) (string, []model.AIQuotaWindow, error) {
	var r struct {
		Plan   string `json:"plan_code"`
		Period struct {
			EndAt string `json:"end_at"`
		} `json:"period"`
		Quota struct {
			Total any `json:"total_credits"`
			Used  any `json:"used_credits"`
		} `json:"quota"`
	}
	if err := json.Unmarshal(b, &r); err != nil {
		return "", nil, err
	}
	total, tok := quotaNumber(r.Quota.Total)
	used, uok := quotaNumber(r.Quota.Used)
	if !tok || !uok || total <= 0 {
		return "", nil, errors.New("no xiaomi token plan quota")
	}
	used = max(0, used)
	w := model.AIQuotaWindow{
		Name:        "Credits",
		UsedPercent: clampQuotaPct(used / total * 100),
		Amount:      used,
		Limit:       total,
		Unit:        "credits",
	}
	if end, err := time.ParseInLocation("2006-01-02 15:04:05", strings.TrimSpace(r.Period.EndAt), time.UTC); err == nil {
		w.ResetsAt = end.UnixMilli()
	}
	return r.Plan, []model.AIQuotaWindow{w}, nil
}

func readSyntheticPlanQuota(b []byte) (string, []model.AIQuotaWindow, error) {
	type counter struct {
		Limit    *float64 `json:"limit"`
		Requests *float64 `json:"requests"`
		RenewsAt string   `json:"renewsAt"`
	}
	var r struct {
		PlanWeeklyLimit *struct {
			PercentRemaining *float64 `json:"percentRemaining"`
			NextRegenAt      string   `json:"nextRegenAt"`
		} `json:"planWeeklyLimit"`
		RollingFiveHourLimit *struct {
			Remaining  *float64 `json:"remaining"`
			Max        *float64 `json:"max"`
			NextTickAt string   `json:"nextTickAt"`
		} `json:"rollingFiveHourLimit"`
		WeeklyTokenLimit *struct {
			PercentRemaining *float64 `json:"percentRemaining"`
			NextRegenAt      string   `json:"nextRegenAt"`
		} `json:"weeklyTokenLimit"`
		Subscription *counter `json:"subscription"`
	}
	if err := json.Unmarshal(b, &r); err != nil {
		return "", nil, err
	}
	parseMs := func(s string) int64 {
		if t, err := time.Parse(time.RFC3339Nano, strings.TrimSpace(s)); err == nil {
			return t.UnixMilli()
		}
		return 0
	}
	var out []model.AIQuotaWindow
	switch {
	case r.PlanWeeklyLimit != nil && r.PlanWeeklyLimit.PercentRemaining != nil:
		used := clampQuotaPct(100 - *r.PlanWeeklyLimit.PercentRemaining)
		w := model.AIQuotaWindow{Name: "7 days", UsedPercent: used}
		if used > 0 {
			w.ResetsAt = parseMs(r.PlanWeeklyLimit.NextRegenAt)
		}
		out = append(out, w)
	case r.RollingFiveHourLimit != nil || r.WeeklyTokenLimit != nil:
		if r.RollingFiveHourLimit != nil && r.RollingFiveHourLimit.Max != nil && *r.RollingFiveHourLimit.Max > 0 && r.RollingFiveHourLimit.Remaining != nil {
			used := max(0, *r.RollingFiveHourLimit.Max-*r.RollingFiveHourLimit.Remaining)
			out = append(out, model.AIQuotaWindow{
				Name:        "5 hours",
				UsedPercent: clampQuotaPct(used / *r.RollingFiveHourLimit.Max * 100),
				Amount:      used,
				Limit:       *r.RollingFiveHourLimit.Max,
				ResetsAt:    parseMs(r.RollingFiveHourLimit.NextTickAt),
			})
		}
		if r.WeeklyTokenLimit != nil && r.WeeklyTokenLimit.PercentRemaining != nil {
			used := clampQuotaPct(100 - *r.WeeklyTokenLimit.PercentRemaining)
			out = append(out, model.AIQuotaWindow{
				Name:        "7 days",
				UsedPercent: used,
				ResetsAt:    parseMs(r.WeeklyTokenLimit.NextRegenAt),
			})
		}
	case r.Subscription != nil && r.Subscription.Limit != nil && *r.Subscription.Limit > 0 && r.Subscription.Requests != nil:
		used := max(0, *r.Subscription.Requests)
		out = append(out, model.AIQuotaWindow{
			Name:        "5 hours",
			UsedPercent: clampQuotaPct(used / *r.Subscription.Limit * 100),
			Amount:      used,
			Limit:       *r.Subscription.Limit,
			ResetsAt:    parseMs(r.Subscription.RenewsAt),
		})
	}
	if len(out) == 0 {
		return "", nil, errors.New("no synthetic quota windows")
	}
	return "Synthetic", out, nil
}

func readMiniMaxPlanQuota(b []byte) (string, []model.AIQuotaWindow, error) {
	type bucket struct {
		Model      string   `json:"model_name"`
		End        int64    `json:"end_time"`
		Left       *float64 `json:"current_interval_remaining_percent"`
		Status     int      `json:"current_interval_status"`
		Total      *float64 `json:"current_interval_total_count"`
		Count      *float64 `json:"current_interval_usage_count"`
		WeekEnd    int64    `json:"weekly_end_time"`
		WeekLeft   *float64 `json:"current_weekly_remaining_percent"`
		WeekStatus int      `json:"current_weekly_status"`
		WeekTotal  *float64 `json:"current_weekly_total_count"`
		WeekCount  *float64 `json:"current_weekly_usage_count"`
	}
	var r struct {
		Remains []bucket `json:"model_remains"`
		Base    *struct {
			Code int    `json:"status_code"`
			Msg  string `json:"status_msg"`
		} `json:"base_resp"`
	}
	if err := json.Unmarshal(b, &r); err != nil {
		return "", nil, err
	}
	if r.Base == nil || r.Base.Code != 0 {
		return "", nil, errors.New("invalid minimax quota reply")
	}
	toMs := func(n int64) int64 {
		if n <= 0 {
			return 0
		}
		if n < 1e12 {
			return n * 1000
		}
		return n
	}
	var out []model.AIQuotaWindow
	for _, k := range r.Remains {
		name := strings.TrimSpace(k.Model)
		if name == "" {
			continue
		}
		for _, x := range []struct {
			left         *float64
			status       int
			end          int64
			week         bool
			count, total *float64
		}{
			{k.Left, k.Status, k.End, false, k.Count, k.Total},
			{k.WeekLeft, k.WeekStatus, k.WeekEnd, true, k.WeekCount, k.WeekTotal},
		} {
			if x.status == 3 || (x.left == nil && x.status != 2) {
				continue
			}
			w := model.AIQuotaWindow{
				Name:        name + " · 5 hours",
				UsedPercent: 100,
				ResetsAt:    toMs(x.end),
			}
			if x.week {
				w.Name = name + " · 7 days"
			}
			if x.status != 2 && x.left != nil {
				w.UsedPercent = clampQuotaPct(100 - *x.left)
			}
			if x.total != nil && *x.total > 0 && x.count != nil {
				w.Amount = max(0, *x.count)
				w.Limit = *x.total
			}
			out = append(out, w)
		}
	}
	if len(out) == 0 {
		return "", nil, errors.New("no minimax quota windows")
	}
	return "MiniMax", out, nil
}

func readKimiCodeQuota(b []byte) (string, []model.AIQuotaWindow, error) {
	type row map[string]any
	var r struct {
		Usage  row `json:"usage"`
		Limits []struct {
			Window row `json:"window"`
			Detail row `json:"detail"`
		} `json:"limits"`
	}
	if err := json.Unmarshal(b, &r); err != nil {
		return "", nil, err
	}
	resetMs := func(d row) int64 {
		for _, k := range []string{"resetTime", "resetAt", "reset_at", "reset_time"} {
			if s, _ := d[k].(string); s != "" {
				if t, err := time.Parse(time.RFC3339Nano, s); err == nil {
					return t.UnixMilli()
				}
			}
			if n, ok := quotaNumber(d[k]); ok && n > 0 {
				if n > 1e11 {
					return int64(n)
				}
				return int64(n) * 1000
			}
		}
		return 0
	}
	parseWin := func(d row, name string) (model.AIQuotaWindow, bool) {
		limit, ok := quotaNumber(d["limit"])
		if !ok || limit <= 0 {
			return model.AIQuotaWindow{}, false
		}
		used, ok := quotaNumber(d["used"])
		if !ok {
			left, ok := quotaNumber(d["remaining"])
			if !ok {
				return model.AIQuotaWindow{}, false
			}
			used = limit - left
		}
		return model.AIQuotaWindow{
			Name:        name,
			UsedPercent: clampQuotaPct(used / limit * 100),
			Amount:      max(0, used),
			Limit:       limit,
			ResetsAt:    resetMs(d),
		}, true
	}
	var out []model.AIQuotaWindow
	for _, l := range r.Limits {
		d := l.Detail
		if d == nil {
			d = l.Window
		}
		n, _ := quotaNumber(l.Window["duration"])
		unit, _ := l.Window["timeUnit"].(string)
		name := "Window"
		switch {
		case strings.Contains(strings.ToUpper(unit), "HOUR") && n > 0:
			name = fmt.Sprintf("%.0f hours", n)
		case strings.Contains(strings.ToUpper(unit), "DAY") && n > 0:
			name = fmt.Sprintf("%.0f days", n)
		case strings.Contains(strings.ToUpper(unit), "MINUTE") && n > 0:
			name = fmt.Sprintf("%.0f minutes", n)
		}
		if w, ok := parseWin(d, name); ok {
			out = append(out, w)
		}
	}
	if len(out) == 0 && r.Usage != nil {
		if w, ok := parseWin(r.Usage, "7 days"); ok {
			out = append(out, w)
		}
	}
	if len(out) == 0 {
		return "", nil, errors.New("no kimi quota windows")
	}
	return "Kimi Code", out, nil
}
