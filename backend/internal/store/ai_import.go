//go:build with_ai

package store

import (
	"crypto/sha256"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"github.com/ackwrap/ackrun/internal/model"
)

// Import never writes credentials, usage, grants, or managed files. Keep only
// the affected rows for one local undo, sealed before committing the changes.
type AIImportResource struct {
	Info        model.AIResourceInfo
	Data, Nonce []byte
}
type AIImport struct {
	Providers []model.AIProvider
	Routes    []model.AIRoute
	Resources []AIImportResource
	Settings  *model.AISettings
}
type aiBefore struct {
	Table               string
	ID                  string
	Config, Data, Nonce []byte
	Revision            int64
}
type aiUndo struct {
	After []byte
	Rows  []aiBefore
}

var ErrAIImportChanged = errors.New("AI workspace changed since preview")

func (s *Store) HasAIUndo() bool {
	var yes bool
	return s.db.QueryRow("SELECT EXISTS(SELECT 1 FROM ai_undo)").Scan(&yes) == nil && yes
}

type aiQuerier interface {
	Query(string, ...any) (*sql.Rows, error)
}

func aiStamp(q aiQuerier) ([]byte, error) {
	h := sha256.New()
	for _, query := range []string{
		"SELECT id,config FROM ai_settings ORDER BY id",
		"SELECT id,config FROM ai_providers ORDER BY id",
		"SELECT id,config FROM ai_routes ORDER BY id",
		"SELECT id,json_array(provider_id,revision,enabled,expires_at) FROM ai_provider_accounts ORDER BY id",
		"SELECT id,info FROM ai_resources ORDER BY id",
	} {
		rows, err := q.Query(query)
		if err != nil {
			return nil, err
		}
		fmt.Fprint(h, query)
		for rows.Next() {
			var id string
			var raw []byte
			if err = rows.Scan(&id, &raw); err != nil {
				rows.Close()
				return nil, err
			}
			fmt.Fprintf(h, "%d:%s%d:", len(id), id, len(raw))
			h.Write(raw)
		}
		rows.Close()
		if err = rows.Err(); err != nil {
			return nil, err
		}
	}
	return h.Sum(nil), nil
}
func (s *Store) AIImportStamp() ([]byte, error) { return aiStamp(s.db) }

func changeAIWorkspace(tx *sql.Tx, row aiBefore) error {
	var err error
	switch row.Table {
	case "ai_providers", "ai_routes", "ai_settings":
		if row.Config == nil {
			_, err = tx.Exec("DELETE FROM "+row.Table+" WHERE id=?", row.ID)
		} else {
			_, err = tx.Exec("INSERT INTO "+row.Table+"(id,config) VALUES(?,?) ON CONFLICT(id) DO UPDATE SET config=excluded.config", row.ID, row.Config)
		}
	case "ai_resources":
		if row.Config == nil {
			_, err = tx.Exec("DELETE FROM ai_resources WHERE id=?", row.ID)
		} else {
			_, err = tx.Exec(`INSERT INTO ai_resources(id,revision,info,ciphertext,nonce) VALUES(?,?,?,?,?)
 ON CONFLICT(id) DO UPDATE SET revision=excluded.revision,info=excluded.info,ciphertext=excluded.ciphertext,nonce=excluded.nonce`, row.ID, row.Revision, row.Config, row.Data, row.Nonce)
		}
	default:
		return ErrAIImportChanged
	}
	return err
}
func (s *Store) ApplyAIImport(changes AIImport, stamp []byte, seal func([]byte) ([]byte, []byte, error)) error {
	tx, err := s.db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	current, err := aiStamp(tx)
	if err != nil {
		return err
	}
	if string(stamp) != string(current) {
		return ErrAIImportChanged
	}
	var undo aiUndo
	put := func(row aiBefore, value any) error {
		old := aiBefore{Table: row.Table, ID: row.ID}
		if row.Table == "ai_resources" {
			err = tx.QueryRow("SELECT revision,info,ciphertext,nonce FROM ai_resources WHERE id=?", row.ID).Scan(&old.Revision, &old.Config, &old.Data, &old.Nonce)
		} else {
			err = tx.QueryRow("SELECT config FROM "+row.Table+" WHERE id=?", row.ID).Scan(&old.Config)
		}
		if err != nil && err != sql.ErrNoRows {
			return err
		}
		undo.Rows = append(undo.Rows, old)
		row.Config, err = json.Marshal(value)
		if err != nil {
			return err
		}
		return changeAIWorkspace(tx, row)
	}
	for _, p := range changes.Providers {
		p.Accounts = nil
		p.HasKey = false
		if err = put(aiBefore{Table: "ai_providers", ID: p.ID}, p); err != nil {
			return err
		}
	}
	for _, r := range changes.Routes {
		if err = put(aiBefore{Table: "ai_routes", ID: r.ID}, r); err != nil {
			return err
		}
	}
	for _, r := range changes.Resources {
		if err = put(aiBefore{Table: "ai_resources", ID: r.Info.ID, Revision: r.Info.Revision, Data: r.Data, Nonce: r.Nonce}, r.Info); err != nil {
			return err
		}
	}
	if changes.Settings != nil {
		if err = put(aiBefore{Table: "ai_settings", ID: "1"}, changes.Settings); err != nil {
			return err
		}
	}
	if undo.After, err = aiStamp(tx); err != nil {
		return err
	}
	raw, err := json.Marshal(undo)
	if err != nil {
		return err
	}
	data, nonce, err := seal(raw)
	if err != nil {
		return err
	}
	if _, err = tx.Exec("INSERT INTO ai_undo(id,ciphertext,nonce) VALUES(1,?,?) ON CONFLICT(id) DO UPDATE SET ciphertext=excluded.ciphertext,nonce=excluded.nonce", data, nonce); err != nil {
		return err
	}
	return tx.Commit()
}

func (s *Store) UndoAIImport(open func([]byte, []byte) ([]byte, error), inUse func(string) bool) error {
	tx, err := s.db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	var data, nonce []byte
	if err = tx.QueryRow("SELECT ciphertext,nonce FROM ai_undo WHERE id=1").Scan(&data, &nonce); err != nil {
		return err
	}
	raw, err := open(data, nonce)
	if err != nil {
		return err
	}
	var undo aiUndo
	if err = json.Unmarshal(raw, &undo); err != nil {
		return err
	}
	current, err := aiStamp(tx)
	if err != nil {
		return err
	}
	if string(current) != string(undo.After) {
		return ErrAIImportChanged
	}
	for _, old := range undo.Rows {
		if inUse(old.ID) {
			return ErrAIImportChanged
		}
		if err = changeAIWorkspace(tx, old); err != nil {
			return err
		}
	}
	if _, err = tx.Exec("DELETE FROM ai_undo"); err != nil {
		return err
	}
	return tx.Commit()
}
