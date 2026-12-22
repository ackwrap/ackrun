//go:build with_ai

package store

import (
	"encoding/json"
	"errors"
	"strings"
	"time"

	"github.com/ackwrap/ackrun/internal/model"
)

func (s *Store) InitAI() error {
	for _, stmt := range []string{aiProvidersSchema, aiProviderAccountsSchema, aiRoutesSchema, aiRequestsSchema, aiSettingsSchema, aiResourcesSchema,
		"CREATE INDEX IF NOT EXISTS ai_requests_time ON ai_requests(ts)"} {
		if _, err := s.db.Exec(stmt); err != nil {
			return err
		}
	}
	// Move pre-account credentials without decrypting or changing their AAD.
	// The old columns and the new rows change in a single transaction.
	tx, err := s.db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if _, err = tx.Exec(`INSERT INTO ai_provider_accounts(id,provider_id,name,kind,enabled,revision,ciphertext,nonce)
 SELECT id,id,'Default','api_key',1,1,ciphertext,nonce FROM ai_providers WHERE length(ciphertext)>0`); err != nil {
		return err
	}
	if _, err = tx.Exec("UPDATE ai_providers SET ciphertext=NULL,nonce=NULL WHERE length(ciphertext)>0"); err != nil {
		return err
	}
	return tx.Commit()
}

func (s *Store) AIWorkspace() (*model.AIWorkspace, error) {
	result := &model.AIWorkspace{
		Providers: []model.AIProvider{},
		Routes:    []model.AIRoute{},
		Settings:  model.AISettings{RetentionDays: 30},
	}
	indexes := map[string]int{}
	rows, err := s.db.Query("SELECT config FROM ai_providers ORDER BY rowid")
	if err != nil {
		return nil, err
	}
	for rows.Next() {
		var data []byte
		var p model.AIProvider
		if err = rows.Scan(&data); err == nil {
			err = json.Unmarshal(data, &p)
		}
		if err != nil {
			rows.Close()
			return nil, err
		}
		p.HasKey = false
		p.Accounts = nil
		indexes[p.ID] = len(result.Providers)
		result.Providers = append(result.Providers, p)
	}
	rows.Close()
	if err = rows.Err(); err != nil {
		return nil, err
	}
	accounts, err := s.db.Query("SELECT provider_id,id,name,kind,enabled,revision,expires_at FROM ai_provider_accounts ORDER BY rowid")
	if err != nil {
		return nil, err
	}
	for accounts.Next() {
		var id string
		var account model.AIAccount
		if err = accounts.Scan(&id, &account.ID, &account.Name, &account.Kind, &account.Enabled, &account.Revision, &account.ExpiresAt); err != nil {
			accounts.Close()
			return nil, err
		}
		if i, ok := indexes[id]; ok {
			p := &result.Providers[i]
			p.Accounts = append(p.Accounts, account)
			p.HasKey = true
			p.RequiresAccount = true
			if p.PreferredAccount == "" {
				p.PreferredAccount = account.ID
			}
		}
	}
	accounts.Close()
	if err = accounts.Err(); err != nil {
		return nil, err
	}
	routes, err := s.db.Query("SELECT config FROM ai_routes ORDER BY rowid")
	if err != nil {
		return nil, err
	}
	defer routes.Close()
	for routes.Next() {
		var data []byte
		var r model.AIRoute
		if err = routes.Scan(&data); err != nil {
			return nil, err
		}
		if err = json.Unmarshal(data, &r); err != nil {
			return nil, err
		}
		result.Routes = append(result.Routes, r)
	}
	if err = routes.Err(); err != nil {
		return nil, err
	}
	var cfgData []byte
	if err = s.db.QueryRow("SELECT config FROM ai_settings WHERE id=1").Scan(&cfgData); err == nil && len(cfgData) > 0 {
		var cfg model.AISettings
		if json.Unmarshal(cfgData, &cfg) == nil {
			if cfg.RetentionDays < 1 || cfg.RetentionDays > 365 {
				cfg.RetentionDays = 30
			}
			result.Settings = cfg
		}
	}
	return result, nil
}

func (s *Store) SaveAISettings(cfg model.AISettings) error {
	data, err := json.Marshal(cfg)
	if err != nil {
		return err
	}
	_, err = s.db.Exec("INSERT INTO ai_settings(id,config) VALUES(1,?) ON CONFLICT(id) DO UPDATE SET config=excluded.config", data)
	return err
}

func (s *Store) AIAccountSecret(providerID, id string) ([]byte, []byte, error) {
	var data, nonce []byte
	err := s.db.QueryRow("SELECT ciphertext,nonce FROM ai_provider_accounts WHERE provider_id=? AND id=?", providerID, id).Scan(&data, &nonce)
	return data, nonce, err
}

// Saving model metadata must not rewrite any credentials.
func (s *Store) SaveAIProvider(p model.AIProvider, encrypted, nonce []byte) error {
	if len(encrypted) == 0 {
		return s.SaveAIProviderAccount(p, nil, nil, nil, "")
	}
	account := model.AIAccount{ID: p.ID, Name: "Default", Kind: "api_key", Enabled: true, Revision: 1}
	p.PreferredAccount = account.ID
	p.RequiresAccount = true
	return s.SaveAIProviderAccount(p, &account, encrypted, nonce, "")
}

// Commit the preferred account and any corresponding credential change together.
func (s *Store) SaveAIProviderAccount(p model.AIProvider, account *model.AIAccount, encrypted, nonce []byte, removeID string) error {
	p.Accounts = nil
	p.HasKey = false
	data, err := json.Marshal(p)
	if err != nil {
		return err
	}
	tx, err := s.db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	_, err = tx.Exec(`INSERT INTO ai_providers(id,config) VALUES(?,?) ON CONFLICT(id) DO UPDATE SET config=excluded.config`, p.ID, data)
	if err != nil {
		return err
	}
	if removeID != "" {
		if _, err = tx.Exec("DELETE FROM ai_provider_accounts WHERE provider_id=? AND id=?", p.ID, removeID); err != nil {
			return err
		}
	}
	if account != nil {
		a := *account
		if len(encrypted) > 0 {
			_, err = tx.Exec(`INSERT INTO ai_provider_accounts(id,provider_id,name,kind,enabled,revision,expires_at,ciphertext,nonce)
      VALUES(?,?,?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET name=excluded.name,kind=excluded.kind,enabled=excluded.enabled,
      revision=excluded.revision,expires_at=excluded.expires_at,ciphertext=excluded.ciphertext,nonce=excluded.nonce
      WHERE provider_id=excluded.provider_id`, a.ID, p.ID, a.Name, a.Kind, a.Enabled, a.Revision, a.ExpiresAt, encrypted, nonce)
		} else {
			_, err = tx.Exec(`UPDATE ai_provider_accounts SET name=?,enabled=?,revision=?,expires_at=? WHERE provider_id=? AND id=?`,
				a.Name, a.Enabled, a.Revision, a.ExpiresAt, p.ID, a.ID)
		}
		if err != nil {
			return err
		}
	}
	return tx.Commit()
}

// CreateAIRoutes makes a single "create all" operation atomic.
func (s *Store) CreateAIRoutes(routes []model.AIRoute) error {
	tx, err := s.db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	for _, route := range routes {
		data, err := json.Marshal(route)
		if err != nil {
			return err
		}
		if _, err = tx.Exec("INSERT INTO ai_routes(id,config) VALUES(?,?)", route.ID, data); err != nil {
			return err
		}
	}
	return tx.Commit()
}

func (s *Store) SaveAIRoute(r model.AIRoute) error {
	data, err := json.Marshal(r)
	if err != nil {
		return err
	}
	_, err = s.db.Exec("INSERT INTO ai_routes(id,config) VALUES(?,?) ON CONFLICT(id) DO UPDATE SET config=excluded.config", r.ID, data)
	return err
}
func (s *Store) DeleteAIItem(id string, route bool) error {
	if route {
		_, err := s.db.Exec("DELETE FROM ai_routes WHERE id=?", id)
		return err
	}
	tx, err := s.db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if _, err = tx.Exec("DELETE FROM ai_provider_accounts WHERE provider_id=?", id); err != nil {
		return err
	}
	if _, err = tx.Exec("DELETE FROM ai_providers WHERE id=?", id); err != nil {
		return err
	}
	return tx.Commit()
}

func (s *Store) RecordAI(r model.AIRequest, retentionDays int) error {
	if retentionDays < 1 || retentionDays > 365 {
		retentionDays = 30
	}
	data, err := json.Marshal(storedAIRequest{AIRequest: r, Conversation: r.ResumeID})
	if err != nil {
		return err
	}
	_, err = s.db.Exec("INSERT INTO ai_requests(ts,data) VALUES(?,?)", r.Time, string(data))
	if err != nil {
		return err
	}
	_, err = s.db.Exec("DELETE FROM ai_requests WHERE ts<?", time.Now().AddDate(0, 0, -retentionDays).UnixMilli())
	return err
}

func (s *Store) AIBudgetSpend() (dailyUSD, monthlyUSD float64) {
	now := time.Now()
	dayStart := time.Date(now.Year(), now.Month(), now.Day(), 0, 0, 0, 0, now.Location()).UnixMilli()
	monthStart := time.Date(now.Year(), now.Month(), 1, 0, 0, 0, 0, now.Location()).UnixMilli()
	_ = s.db.QueryRow("SELECT coalesce(sum(json_extract(data,'$.cost')),0) FROM ai_requests WHERE ts>=?", dayStart).Scan(&dailyUSD)
	_ = s.db.QueryRow("SELECT coalesce(sum(json_extract(data,'$.cost')),0) FROM ai_requests WHERE ts>=?", monthStart).Scan(&monthlyUSD)
	return dailyUSD, monthlyUSD
}

func (s *Store) AIHistory(windowDays int, filters ...model.AIHistoryFilter) (model.AIHistory, error) {
	var f model.AIHistoryFilter
	if len(filters) > 0 {
		f = filters[0]
	}
	if windowDays < 1 {
		windowDays = 30
	}
	windowDays = min(windowDays, 365)
	if f.Limit <= 0 || f.Limit > 200 {
		f.Limit = 200
	}
	if f.SummaryDays < 1 || f.SummaryDays > windowDays {
		f.SummaryDays = windowDays
	}
	h := model.AIHistory{Recent: []model.AIRequest{}, Days: []model.AIDay{}}
	now := time.Now()
	today := time.Date(now.Year(), now.Month(), now.Day(), 0, 0, 0, 0, now.Location())
	since := today.AddDate(0, 0, 1-windowDays).UnixMilli()
	period := today.AddDate(0, 0, 1-f.SummaryDays).UnixMilli()
	if f.View == "sessions" {
		return s.aiSessions(period, f)
	}
	where := "ts>=?"
	args := []any{period}
	if f.BeforeID > 0 {
		where += " AND (ts,id)<(?,?)"
		args = append(args, f.BeforeTime, f.BeforeID)
	}
	if f.CompactionsOnly {
		where += " AND (json_extract(data,'$.context.compacted')=1 OR json_extract(data,'$.context.compact_request')=1)"
	}
	if f.Failed {
		where += " AND json_extract(data,'$.status')>=400"
	}
	if f.Dimension != "" {
		expr, ok := aiDimensions[f.Dimension]
		if !ok {
			return h, errors.New("unknown AI usage dimension")
		}
		where += " AND " + expr + "=?"
		args = append(args, f.Value)
	}
	if q := strings.TrimSpace(f.Query); q != "" {
		var search []string
		for _, field := range []string{"client", "provider", "account_name", "key_name", "status", "model", "requested_model", "protocol", "route", "path", "failover_reason"} {
			search = append(search, "instr(lower(json_extract(data,'$."+field+"')),lower(?))>0")
			args = append(args, q)
		}
		where += " AND (" + strings.Join(search, " OR ") + ")"
	}
	rows, err := s.db.Query("SELECT ts,id,data FROM ai_requests WHERE "+where+" ORDER BY ts DESC,id DESC LIMIT ?", append(args, f.Limit+1)...)
	if err != nil {
		return h, err
	}
	var lastTime, lastID int64
	for rows.Next() {
		if len(h.Recent) == f.Limit {
			h.NextTime, h.NextID = lastTime, lastID
			break
		}
		var data []byte
		var request model.AIRequest
		if err = rows.Scan(&lastTime, &lastID, &data); err == nil {
			err = json.Unmarshal(data, &request)
		}
		if err != nil {
			rows.Close()
			return h, err
		}
		request.RowID = lastID
		h.Recent = append(h.Recent, request)
	}
	rows.Close()
	if err = rows.Err(); err != nil || f.PageOnly {
		return h, err
	}
	days, err := s.db.Query(`SELECT date(ts/1000,'unixepoch','localtime'),count(*),
 sum(json_extract(data,'$.status')>=400),sum(json_extract(data,'$.input_tokens')),
 sum(json_extract(data,'$.output_tokens')),
 coalesce(sum(json_extract(data,'$.cache_read_tokens')),0),
 coalesce(sum(json_extract(data,'$.cache_write_tokens')),0),
 sum(json_extract(data,'$.cost')),
 sum(json_extract(data,'$.priced')),sum(json_extract(data,'$.metered')),
 coalesce(sum(CASE WHEN json_extract(data,'$.first_byte_ms')>0 THEN json_extract(data,'$.first_byte_ms') ELSE 0 END),0),
 coalesce(sum(CASE WHEN json_extract(data,'$.first_byte_ms')>0 THEN 1 ELSE 0 END),0),
 coalesce(sum(CASE WHEN json_extract(data,'$.tokens_per_sec')>0 THEN json_extract(data,'$.tokens_per_sec') ELSE 0 END),0),
 coalesce(sum(CASE WHEN json_extract(data,'$.tokens_per_sec')>0 THEN 1 ELSE 0 END),0),
 coalesce(sum(json_extract(data,'$.billing.cache_savings')),0),count(json_extract(data,'$.billing.cache_savings'))
 FROM ai_requests WHERE ts>=? GROUP BY 1 ORDER BY 1 DESC`, since)
	if err != nil {
		return h, err
	}
	defer days.Close()
	for days.Next() {
		var d model.AIDay
		if err = days.Scan(&d.Day, &d.Count, &d.Failed, &d.Input, &d.Output, &d.CacheRead, &d.CacheWrite, &d.Cost, &d.Priced, &d.Metered, &d.FirstByteSum, &d.FirstByteCount, &d.SpeedSum, &d.SpeedCount, &d.CacheSavings, &d.SavingsKnown); err != nil {
			return h, err
		}
		h.Days = append(h.Days, d)
	}
	if err = days.Err(); err != nil {
		return h, err
	}
	for dim, dest := range map[string]*[]model.AIBreakdown{"client": &h.ByClient, "model": &h.ByModel, "provider": &h.ByProvider, "route": &h.ByRoute, "key": &h.ByKey, "account": &h.ByAccount} {
		if *dest, err = s.aiBreakdown(period, aiDimensions[dim]); err != nil {
			return h, err
		}
	}
	return h, nil
}

// Only these expressions can be used for grouping or exact drill-down.
var aiDimensions = map[string]string{
	"session":  "json_extract(data,'$.session_key')",
	"project":  "json_extract(data,'$.project_id')",
	"account":  "coalesce(nullif(json_extract(data,'$.account_id'),''),'unassigned')",
	"client":   "coalesce(nullif(json_extract(data,'$.client'),''),'unknown')",
	"model":    "coalesce(nullif(json_extract(data,'$.model'),''),'unknown')",
	"provider": "coalesce(nullif(json_extract(data,'$.provider'),''),'unknown')",
	"route":    "coalesce(json_extract(data,'$.route'),'')",
	"key":      "coalesce(json_extract(data,'$.key_id'),json_extract(data,'$.key_name'),'')",
}

func (s *Store) aiBreakdown(since int64, groupExpr string) ([]model.AIBreakdown, error) {
	label := "''"
	if groupExpr == aiDimensions["account"] {
		// Keep the last recorded name for deleted accounts. Match the same
		// timestamp and row ID ordering as the request history cursor.
		label = `coalesce(substr(max(printf('%020d%020d',ts,id)||json_extract(data,'$.provider')||' · '||json_extract(data,'$.account_name')),41),'')`
	}
	q := `SELECT ` + groupExpr + ` AS k,
 count(*),
 sum(json_extract(data,'$.status')>=400),
 sum(CASE WHEN json_extract(data,'$.attempts')>1 THEN 1 ELSE 0 END),
 coalesce(sum(json_extract(data,'$.input_tokens')),0),
 coalesce(sum(json_extract(data,'$.output_tokens')),0),
 coalesce(sum(json_extract(data,'$.cache_read_tokens')),0),
 coalesce(sum(json_extract(data,'$.cache_write_tokens')),0),
 coalesce(sum(json_extract(data,'$.cost')),0),
 coalesce(avg(CASE WHEN json_extract(data,'$.duration_ms')>0 THEN json_extract(data,'$.duration_ms') END),0),
 coalesce(avg(CASE WHEN json_extract(data,'$.first_byte_ms')>0 THEN json_extract(data,'$.first_byte_ms') END),0),
 coalesce(avg(CASE WHEN json_extract(data,'$.tokens_per_sec')>0 THEN json_extract(data,'$.tokens_per_sec') END),0),
 coalesce(sum(json_extract(data,'$.priced')),0),coalesce(sum(json_extract(data,'$.metered')),0),
 ` + label + `
 FROM ai_requests WHERE ts>=? GROUP BY 1 HAVING k != '' ORDER BY 9 DESC, 2 DESC, 1`
	rows, err := s.db.Query(q, since)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := make([]model.AIBreakdown, 0, 8)
	for rows.Next() {
		var b model.AIBreakdown
		var avgDur, avgFb float64
		if err := rows.Scan(&b.Key, &b.Count, &b.Failed, &b.Failovers, &b.Input, &b.Output, &b.CacheRead, &b.CacheWrite, &b.Cost, &avgDur, &avgFb, &b.AvgSpeed, &b.Priced, &b.Metered, &b.Label); err != nil {
			return nil, err
		}
		b.AvgDurationMs = int64(avgDur)
		b.AvgFirstByteMs = int64(avgFb)
		out = append(out, b)
	}
	return out, rows.Err()
}

// Rebuild daily counters from successful inference summaries. Stable key IDs
// preserve usage across renames and rotations.
func (s *Store) AIKeyUsageToday(keys []model.AIGatewayKey) error {
	if len(keys) == 0 {
		return nil
	}
	now := time.Now()
	since := time.Date(now.Year(), now.Month(), now.Day(), 0, 0, 0, 0, now.Location()).UnixMilli()
	rows, err := s.db.Query(`SELECT json_extract(data,'$.key_id'),
 sum(CASE WHEN json_extract(data,'$.path')='/internal/intent' THEN 0 ELSE 1 END),
 sum(json_extract(data,'$.cost')),max(ts)
 FROM ai_requests WHERE ts>=? AND json_extract(data,'$.status')<400 AND json_extract(data,'$.key_id') IS NOT NULL GROUP BY 1`, since)
	if err != nil {
		return err
	}
	defer rows.Close()
	for rows.Next() {
		var id string
		var n int
		var cost float64
		var ts int64
		if err = rows.Scan(&id, &n, &cost, &ts); err != nil {
			return err
		}
		for i, k := range keys {
			if k.ID == id {
				keys[i].TodayRequests = n
				keys[i].TodayCost = cost
				keys[i].LastUsedAt = ts
			}
		}
	}
	return rows.Err()
}
