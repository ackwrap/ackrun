//go:build with_ai

package store

import (
	"bytes"
	"errors"
	"path/filepath"
	"testing"
	"time"

	"github.com/ackwrap/ackrun/internal/model"
)

func TestAIBackupTransactionAndDeletedHistory(t *testing.T) {
	db, err := Open(filepath.Join(t.TempDir(), "data.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	if _, err = db.db.Exec(aiRequestsSchema); err != nil {
		t.Fatal(err)
	}
	now := time.Now()
	if _, err = db.db.Exec(`INSERT INTO ai_requests(ts,data) VALUES(?, '{"priced":true,"cost":7}')`, now.UnixMilli()); err != nil {
		t.Fatal(err)
	}
	if err = db.InitAI(); err != nil {
		t.Fatal(err)
	}
	if _, err = db.db.Exec("DELETE FROM ai_requests"); err != nil {
		t.Fatal(err)
	}
	if err = db.InitAI(); err != nil {
		t.Fatal(err)
	}
	b, err := db.AISpend(now)
	if err != nil || !b.Incomplete || b.Month != 7 || b.MonthPriced != 1 {
		t.Fatal("upgrade lost spend", err, b)
	}
	next, err := db.AISpend(time.Date(now.Year(), now.Month()+1, 1, 0, 0, 0, 0, now.Location()))
	if err != nil || next.Month != 0 || next.Incomplete {
		t.Fatal("month reset", err, next)
	}
	stamp, err := db.AIImportStamp()
	if err != nil {
		t.Fatal(err)
	}
	changes := AIImport{Providers: []model.AIProvider{{Name: "Test", ID: "a"}}, Settings: &model.AISettings{DailyBudgetUSD: 1}}
	err = db.ApplyAIImport(changes, stamp, func([]byte) ([]byte, []byte, error) { return nil, nil, errors.New("injected write failure") })
	if err == nil || db.HasAIUndo() {
		t.Fatal("failed import committed")
	}
	after, err := db.AIImportStamp()
	if err != nil || !bytes.Equal(stamp, after) {
		t.Fatal("partial commit")
	}
	if _, err = db.db.Exec("CREATE TRIGGER reject_spend BEFORE INSERT ON ai_spend BEGIN SELECT RAISE(ABORT,'reject'); END"); err != nil {
		t.Fatal(err)
	}
	if db.RecordAI(model.AIRequest{Time: now.UnixMilli(), Priced: true, Cost: 9}, 1) == nil {
		t.Fatal("write error ignored")
	}
	var count int
	if db.db.QueryRow("SELECT count(*) FROM ai_requests").Scan(&count) != nil || count != 0 {
		t.Fatal("request and budget not atomic")
	}
}
