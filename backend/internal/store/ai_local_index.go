//go:build with_ai

package store

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/ackwrap/ackrun/internal/model"
)

type LocalCodexThread struct {
	Title string
	Model string
}

// The state database supplies names for desktop threads absent from the CLI's
// session_index.jsonl. Only a rollout on disk can create a workbench row.
func LocalCodexThreads(ctx context.Context, dir string) map[string]LocalCodexThread {
	path := filepath.Join(dir, "state_5.sqlite")
	if fi, err := os.Lstat(path); err != nil || !fi.Mode().IsRegular() {
		return nil
	}
	db, err := OpenReadOnlySQLite(path)
	if err != nil {
		return nil
	}
	defer db.Close()
	var hasName, hasAgent bool
	if err := db.QueryRowContext(ctx, `SELECT
		EXISTS(SELECT 1 FROM pragma_table_info('threads') WHERE name='name'),
		EXISTS(SELECT 1 FROM pragma_table_info('threads') WHERE name='agent_nickname')`).Scan(&hasName, &hasAgent); err != nil {
		return nil
	}
	title := "NULLIF(trim(title),'')"
	if hasName {
		title = "NULLIF(trim(name),'')," + title
	}
	if hasAgent {
		title += ",agent_nickname"
	}
	rows, err := db.QueryContext(ctx, `SELECT id, COALESCE(`+title+`,''), COALESCE(model,'')
		FROM threads WHERE archived=0`)
	if err != nil {
		return nil
	}
	defer rows.Close()
	threads := map[string]LocalCodexThread{}
	for rows.Next() {
		var id string
		var thread LocalCodexThread
		if rows.Scan(&id, &thread.Title, &thread.Model) == nil {
			threads[strings.ToLower(id)] = thread
		}
	}
	return threads
}

// OpenCodeUsageQuery reads only accounting fields from OpenCode 2.6. Older
// snapshots without message timestamps still have usable session totals.
func OpenCodeUsageQuery(ctx context.Context, tx *sql.Tx) (*sql.Stmt, error) {
	var timed, forks bool
	err := tx.QueryRowContext(ctx, `SELECT
		EXISTS(SELECT 1 FROM pragma_table_info('session_message') WHERE name='time_created'),
		EXISTS(SELECT 1 FROM pragma_table_info('session_v2') WHERE name='fork_session_id')`).Scan(&timed, &forks)
	if err != nil || !timed {
		return nil, err
	}
	// See OpenCode v2.6.7 packages/core/src/session/stats.ts. Copied messages
	// predate a fork. Count streamed parts and older inline tools only once.
	query := `SELECT m.type, m.time_created,
		COALESCE(CASE WHEN m.type='user' THEN (
			SELECT json_extract(a.data, '$.model.id') FROM session_message a
			WHERE a.session_id=m.session_id AND a.type='assistant' AND a.seq>m.seq
			ORDER BY a.seq LIMIT 1
		) ELSE json_extract(m.data, '$.model.id') END, ''),
		COALESCE(json_extract(m.data, '$.tokens'), '{}'),
		COALESCE(json_extract(m.data, '$.cost'), 0),
		CASE WHEN m.type='assistant' THEN max(
			(SELECT count(*) FROM session_part p WHERE p.session_id=m.session_id
				AND p.message_id=m.id AND p.type='tool'),
			(SELECT count(*) FROM json_each(m.data, '$.content') c
				WHERE c.type='object' AND json_extract(c.value, '$.type')='tool')
		) ELSE 0 END
		FROM session_message m JOIN session_v2 s ON s.id=m.session_id
		WHERE m.session_id=? AND m.type IN ('user','assistant','compaction')`
	if forks {
		query += ` AND (s.fork_session_id IS NULL OR m.time_created>=s.time_created)`
	}
	return tx.PrepareContext(ctx, query+` ORDER BY m.seq`)
}

// The desktop reader runs as the signed-in user. Never put a user's local
// index in the service database, its backups or a gateway workspace.
type LocalAgentIndex struct {
	Sessions []model.AILocalAgentSession
	Modified map[string]int64
	SavedAt  int64
}

func localIndexDB(path string, create bool) (*sql.DB, error) {
	if create {
		if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
			return nil, err
		}
		f, err := os.OpenFile(path, os.O_CREATE|os.O_EXCL|os.O_RDWR, 0600)
		if err == nil {
			f.Close()
		} else if !errors.Is(err, os.ErrExist) {
			return nil, err
		}
	}
	info, err := os.Lstat(path)
	if err != nil {
		return nil, err
	}
	if !info.Mode().IsRegular() {
		return nil, os.ErrInvalid
	}
	return sql.Open(sqliteDriver, sqliteDataSource(path, sqliteRepairOptions))
}

func LoadLocalAgentIndex(path string) (LocalAgentIndex, error) {
	db, err := localIndexDB(path, false)
	if err != nil {
		return LocalAgentIndex{}, err
	}
	defer db.Close()
	// Retain opt-in and cached display across upgrades. Older Claude
	// snapshots may replay pre-compaction input into the current window.
	rows, err := db.Query(`SELECT saved_at, version, modified, metadata FROM snapshot
		LEFT JOIN sessions ON 1=1 WHERE version IN (1, 2, 3) ORDER BY sessions.rowid`)
	if err != nil {
		return LocalAgentIndex{}, err
	}
	defer rows.Close()
	result := LocalAgentIndex{Sessions: []model.AILocalAgentSession{}, Modified: map[string]int64{}}
	for rows.Next() {
		var raw []byte
		var modified sql.NullInt64
		var version int
		if err := rows.Scan(&result.SavedAt, &version, &modified, &raw); err != nil {
			return LocalAgentIndex{}, err
		}
		if raw == nil {
			continue
		}
		var s model.AILocalAgentSession
		if err := json.Unmarshal(raw, &s); err != nil {
			return LocalAgentIndex{}, err
		}
		s.PreviewMessages = nil
		if version < 3 && s.Client == "claude-code" {
			modified.Int64 = 0
			if s.Compactions > 0 {
				s.LastInput, s.RecentInputs = 0, nil
			}
		}
		result.Sessions = append(result.Sessions, s)
		if modified.Int64 != 0 {
			result.Modified[s.FilePath] = modified.Int64
		}
	}
	if err := rows.Err(); err != nil {
		return LocalAgentIndex{}, err
	}
	if result.SavedAt == 0 {
		return LocalAgentIndex{}, sql.ErrNoRows
	}
	return result, nil
}

// Replace the snapshot atomically so a cancelled scan keeps the last good
// report. Files absent from the new scan disappear from the index.
func SaveLocalAgentIndex(path string, index LocalAgentIndex) error {
	db, err := localIndexDB(path, true)
	if err != nil {
		return err
	}
	defer db.Close()
	tx, err := db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if _, err := tx.Exec(`CREATE TABLE IF NOT EXISTS snapshot(version INTEGER, saved_at INTEGER);
		CREATE TABLE IF NOT EXISTS sessions(modified INTEGER, metadata BLOB NOT NULL);
		DELETE FROM snapshot; DELETE FROM sessions;`); err != nil {
		return err
	}
	if _, err := tx.Exec("INSERT INTO snapshot VALUES(3, ?)", time.Now().UnixMilli()); err != nil {
		return err
	}
	stmt, err := tx.Prepare("INSERT INTO sessions VALUES(?, ?)")
	if err != nil {
		return err
	}
	defer stmt.Close()
	for _, s := range index.Sessions {
		s.PreviewMessages = nil
		raw, err := json.Marshal(s)
		if err != nil {
			return err
		}
		if _, err := stmt.Exec(index.Modified[s.FilePath], raw); err != nil {
			return err
		}
	}
	return tx.Commit()
}
