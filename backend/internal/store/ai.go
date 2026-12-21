//go:build with_ai

package store

import (
	"encoding/json"
	"time"

	"github.com/ackwrap/ackrun/internal/model"
)

func (s *Store) InitAI() error {
	for _, stmt := range []string{aiProvidersSchema, aiRoutesSchema, aiRequestsSchema, aiSettingsSchema,
		"CREATE INDEX IF NOT EXISTS ai_requests_time ON ai_requests(ts)"} {
		if _, err := s.db.Exec(stmt); err != nil {
			return err
		}
	}
	return nil
}

func (s *Store) AIWorkspace() (*model.AIWorkspace, error) {
	result := &model.AIWorkspace{
		Providers: []model.AIProvider{},
		Routes:    []model.AIRoute{},
		Settings:  model.AISettings{RetentionDays: 30},
	}
	rows, err := s.db.Query("SELECT config,coalesce(length(ciphertext),0)>0 FROM ai_providers ORDER BY rowid")
	if err != nil {
		return nil, err
	}
	for rows.Next() {
		var data []byte
		var has bool
		var p model.AIProvider
		if err = rows.Scan(&data, &has); err == nil {
			err = json.Unmarshal(data, &p)
		}
		if err != nil {
			rows.Close()
			return nil, err
		}
		p.HasKey = has
		result.Providers = append(result.Providers, p)
	}
	rows.Close()
	if err = rows.Err(); err != nil {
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

func (s *Store) AISecret(id string) ([]byte, []byte, error) {
	var data, nonce []byte
	err := s.db.QueryRow("SELECT ciphertext,nonce FROM ai_providers WHERE id=?", id).Scan(&data, &nonce)
	return data, nonce, err
}

func (s *Store) SaveAIProvider(p model.AIProvider, encrypted, nonce []byte) error {
	data, err := json.Marshal(p)
	if err != nil {
		return err
	}
	_, err = s.db.Exec(`INSERT INTO ai_providers(id,config,ciphertext,nonce) VALUES(?,?,?,?)
 ON CONFLICT(id) DO UPDATE SET config=excluded.config,ciphertext=excluded.ciphertext,nonce=excluded.nonce`, p.ID, data, encrypted, nonce)
	return err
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
	stmt := "DELETE FROM ai_providers WHERE id=?"
	if route {
		stmt = "DELETE FROM ai_routes WHERE id=?"
	}
	_, err := s.db.Exec(stmt, id)
	return err
}

func (s *Store) RecordAI(r model.AIRequest, retentionDays int) error {
	if retentionDays < 1 || retentionDays > 365 {
		retentionDays = 30
	}
	data, err := json.Marshal(r)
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

func (s *Store) AIHistory(windowDays int) (model.AIHistory, error) {
	if windowDays < 1 {
		windowDays = 30
	}
	if windowDays > 365 {
		windowDays = 365
	}
	h := model.AIHistory{Recent: []model.AIRequest{}, Days: []model.AIDay{}}
	now := time.Now()
	since := time.Date(now.Year(), now.Month(), now.Day(), 0, 0, 0, 0, now.Location()).AddDate(0, 0, -(windowDays - 1)).UnixMilli()
	rows, err := s.db.Query("SELECT data FROM ai_requests WHERE ts>=? ORDER BY ts DESC,id DESC LIMIT 200", since)
	if err != nil {
		return h, err
	}
	for rows.Next() {
		var data []byte
		var r model.AIRequest
		if err = rows.Scan(&data); err == nil {
			err = json.Unmarshal(data, &r)
		}
		if err != nil {
			rows.Close()
			return h, err
		}
		h.Recent = append(h.Recent, r)
	}
	rows.Close()
	if err = rows.Err(); err != nil {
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
 coalesce(sum(CASE WHEN json_extract(data,'$.tokens_per_sec')>0 THEN 1 ELSE 0 END),0)
 FROM ai_requests WHERE ts>=? GROUP BY 1 ORDER BY 1 DESC`, since)
	if err != nil {
		return h, err
	}
	defer days.Close()
	for days.Next() {
		var d model.AIDay
		if err = days.Scan(&d.Day, &d.Count, &d.Failed, &d.Input, &d.Output, &d.CacheRead, &d.CacheWrite, &d.Cost, &d.Priced, &d.Metered, &d.FirstByteSum, &d.FirstByteCount, &d.SpeedSum, &d.SpeedCount); err != nil {
			return h, err
		}
		h.Days = append(h.Days, d)
	}
	if err = days.Err(); err != nil {
		return h, err
	}
	h.ByClient = s.aiBreakdown(since, "coalesce(nullif(json_extract(data,'$.client'),''),'unknown')")
	h.ByModel = s.aiBreakdown(since, "coalesce(nullif(json_extract(data,'$.model'),''),'unknown')")
	h.ByProvider = s.aiBreakdown(since, "coalesce(nullif(json_extract(data,'$.provider'),''),'unknown')")
	h.ByRoute = s.aiBreakdown(since, "coalesce(json_extract(data,'$.route'),'')")
	return h, nil
}

func (s *Store) aiBreakdown(since int64, groupExpr string) []model.AIBreakdown {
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
 coalesce(avg(CASE WHEN json_extract(data,'$.tokens_per_sec')>0 THEN json_extract(data,'$.tokens_per_sec') END),0)
 FROM ai_requests WHERE ts>=? GROUP BY 1 HAVING k != '' ORDER BY 9 DESC, 2 DESC LIMIT 32`
	rows, err := s.db.Query(q, since)
	if err != nil {
		return nil
	}
	defer rows.Close()
	out := make([]model.AIBreakdown, 0, 8)
	for rows.Next() {
		var b model.AIBreakdown
		var avgDur, avgFb float64
		if err := rows.Scan(&b.Key, &b.Count, &b.Failed, &b.Failovers, &b.Input, &b.Output, &b.CacheRead, &b.CacheWrite, &b.Cost, &avgDur, &avgFb, &b.AvgSpeed); err != nil {
			return out
		}
		b.AvgDurationMs = int64(avgDur)
		b.AvgFirstByteMs = int64(avgFb)
		out = append(out, b)
	}
	return out
}
