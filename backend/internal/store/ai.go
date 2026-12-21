//go:build with_ai

package store

import (
	"encoding/json"
	"time"

	"github.com/ackwrap/ackrun/internal/model"
)

func (s *Store) InitAI() error {
	for _, stmt := range []string{aiProvidersSchema, aiRoutesSchema, aiRequestsSchema,
		"CREATE INDEX IF NOT EXISTS ai_requests_time ON ai_requests(ts)"} {
		if _, err := s.db.Exec(stmt); err != nil {
			return err
		}
	}
	return nil
}

func (s *Store) AIWorkspace() (*model.AIWorkspace, error) {
	result := &model.AIWorkspace{Providers: []model.AIProvider{}, Routes: []model.AIRoute{}}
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
	return result, routes.Err()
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

func (s *Store) RecordAI(r model.AIRequest) error {
	data, err := json.Marshal(r)
	if err != nil {
		return err
	}
	_, err = s.db.Exec("INSERT INTO ai_requests(ts,data) VALUES(?,?)", r.Time, string(data))
	if err != nil {
		return err
	}
	_, err = s.db.Exec("DELETE FROM ai_requests WHERE ts<?", time.Now().AddDate(0, 0, -30).UnixMilli())
	return err
}

func (s *Store) AIHistory() (model.AIHistory, error) {
	h := model.AIHistory{Recent: []model.AIRequest{}, Days: []model.AIDay{}}
	now := time.Now()
	since := time.Date(now.Year(), now.Month(), now.Day(), 0, 0, 0, 0, now.Location()).AddDate(0, 0, -29).UnixMilli()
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
 sum(json_extract(data,'$.priced')),sum(json_extract(data,'$.metered'))
 FROM ai_requests WHERE ts>=? GROUP BY 1 ORDER BY 1 DESC`, since)
	if err != nil {
		return h, err
	}
	defer days.Close()
	for days.Next() {
		var d model.AIDay
		if err = days.Scan(&d.Day, &d.Count, &d.Failed, &d.Input, &d.Output, &d.CacheRead, &d.CacheWrite, &d.Cost, &d.Priced, &d.Metered); err != nil {
			return h, err
		}
		h.Days = append(h.Days, d)
	}
	return h, days.Err()
}
