//go:build with_ai

package store

import (
	"database/sql"
	"encoding/json"
	"slices"
	"time"

	"github.com/ackwrap/ackrun/internal/model"
)

// Only aggregates and delivery marks survive request retention. No request
// text, user names, client paths or authorization data are copied here.
type AINotices struct {
	Marks    map[string]int64
	Failures map[string]int
	Latest   []model.AIAlert
}

func initAISpend(tx *sql.Tx, now time.Time) error {
	var initialized bool
	if err := tx.QueryRow("SELECT EXISTS(SELECT 1 FROM ai_notice)").Scan(&initialized); err != nil || initialized {
		return err
	}
	if _, err := tx.Exec(`INSERT INTO ai_spend(day,cost,unknown,priced)
 SELECT date(ts/1000,'unixepoch','localtime'),sum(CASE WHEN json_extract(data,'$.priced') THEN coalesce(json_extract(data,'$.cost'),0) ELSE 0 END),
 sum(CASE WHEN json_extract(data,'$.priced') THEN 0 ELSE 1 END),sum(CASE WHEN json_extract(data,'$.priced') THEN 1 ELSE 0 END) FROM ai_requests GROUP BY 1`); err != nil {
		return err
	}
	var existing bool
	if err := tx.QueryRow("SELECT EXISTS(SELECT 1 FROM ai_requests UNION ALL SELECT 1 FROM ai_providers UNION ALL SELECT 1 FROM ai_settings)").Scan(&existing); err != nil {
		return err
	}
	partial := ""
	if existing {
		partial = now.Format("2006-01")
	}
	_, err := tx.Exec("INSERT INTO ai_notice(id,data,partial_month) VALUES(1,'{}',?)", partial)
	return err
}

type aiReader interface{ QueryRow(string, ...any) *sql.Row }

func readAISpend(q aiReader, now time.Time) (b model.AIBudget, err error) {
	day := now.Format(time.DateOnly)
	err = q.QueryRow(`SELECT coalesce(sum(CASE WHEN day=? THEN cost END),0),coalesce(sum(cost),0),
 coalesce(sum(CASE WHEN day=? THEN unknown END),0),coalesce(sum(unknown),0),
 coalesce(sum(CASE WHEN day=? THEN priced END),0),coalesce(sum(priced),0),
 (SELECT partial_month=? FROM ai_notice WHERE id=1)
 FROM ai_spend WHERE day>=? AND day<=?`, day, day, day, day[:7], day[:7]+"-01", day).Scan(&b.Day, &b.Month, &b.DayUnknown, &b.MonthUnknown, &b.DayPriced, &b.MonthPriced, &b.Incomplete)
	return
}
func (s *Store) AISpend(now time.Time) (model.AIBudget, error) { return readAISpend(s.db, now) }

func readNotices(q aiReader) (AINotices, error) {
	n := AINotices{Marks: map[string]int64{}, Failures: map[string]int{}}
	var raw []byte
	if err := q.QueryRow("SELECT data FROM ai_notice WHERE id=1").Scan(&raw); err != nil {
		return n, err
	}
	err := json.Unmarshal(raw, &n)
	return n, err
}
func (s *Store) AIAlerts() ([]model.AIAlert, error) {
	n, err := readNotices(s.db)
	return n.Latest, err
}

type AIAlertUpdate func(*AINotices, model.AIBudget, model.AISettings)

func updateNotices(tx *sql.Tx, update AIAlertUpdate) error {
	n, err := readNotices(tx)
	if err != nil {
		return err
	}
	b, err := readAISpend(tx, time.Now())
	if err != nil {
		return err
	}
	var raw []byte
	var settings model.AISettings
	if err = tx.QueryRow("SELECT config FROM ai_settings WHERE id=1").Scan(&raw); err != nil && err != sql.ErrNoRows {
		return err
	}
	if len(raw) > 0 {
		if err = json.Unmarshal(raw, &settings); err != nil {
			return err
		}
	}
	update(&n, b, settings)
	raw, err = json.Marshal(n)
	if err != nil {
		return err
	}
	_, err = tx.Exec("UPDATE ai_notice SET data=? WHERE id=1", raw)
	return err
}
func (s *Store) SaveAIAlerts(settings model.AISettings, old model.AIAlertSettings) error {
	raw, err := json.Marshal(settings)
	if err != nil {
		return err
	}
	tx, err := s.db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if _, err = tx.Exec("INSERT INTO ai_settings(id,config) VALUES(1,?) ON CONFLICT(id) DO UPDATE SET config=excluded.config", raw); err != nil {
		return err
	}
	if err = updateNotices(tx, func(n *AINotices, _ model.AIBudget, _ model.AISettings) {
		if old.Failures != settings.Alerts.Failures {
			clear(n.Failures)
		}
		n.Latest = slices.DeleteFunc(n.Latest, func(item model.AIAlert) bool {
			switch item.Kind {
			case "quota":
				return !settings.Alerts.Quota
			case "failures":
				return old.Failures != settings.Alerts.Failures
			default:
				return !settings.Alerts.Budget
			}
		})
	}); err != nil {
		return err
	}
	return tx.Commit()
}
func (s *Store) UpdateAINotices(update AIAlertUpdate) error {
	tx, err := s.db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if err = updateNotices(tx, update); err != nil {
		return err
	}
	return tx.Commit()
}

func (s *Store) RecordAIWithAlerts(r model.AIRequest, retentionDays int, update AIAlertUpdate) error {
	data, err := json.Marshal(storedAIRequest{AIRequest: r, Conversation: r.ResumeID})
	if err != nil {
		return err
	}
	tx, err := s.db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if _, err = tx.Exec("INSERT INTO ai_requests(ts,data) VALUES(?,?)", r.Time, string(data)); err != nil {
		return err
	}
	if retentionDays == 0 {
		var stored sql.NullInt64
		if err = tx.QueryRow("SELECT json_extract(config,'$.retention_days') FROM ai_settings WHERE id=1").Scan(&stored); err != nil && err != sql.ErrNoRows {
			return err
		}
		retentionDays = int(stored.Int64)
	}
	if retentionDays < 1 || retentionDays > 365 {
		retentionDays = 30
	}
	cost, unknown := r.Cost, 0
	if !r.Priced {
		cost = 0
		unknown = 1
	}
	if _, err = tx.Exec(`INSERT INTO ai_spend(day,cost,unknown,priced) VALUES(?,?,?,?)
 ON CONFLICT(day) DO UPDATE SET cost=cost+excluded.cost,unknown=unknown+excluded.unknown,priced=priced+excluded.priced`, time.UnixMilli(r.Time).Format(time.DateOnly), cost, unknown, 1-unknown); err != nil {
		return err
	}
	now := time.Now()
	if _, err = tx.Exec("DELETE FROM ai_requests WHERE ts<?", now.AddDate(0, 0, -retentionDays).UnixMilli()); err != nil {
		return err
	}
	if _, err = tx.Exec("DELETE FROM ai_spend WHERE day<?", now.Format("2006-01")+"-01"); err != nil {
		return err
	}
	if update != nil {
		if err = updateNotices(tx, update); err != nil {
			return err
		}
	}
	return tx.Commit()
}
