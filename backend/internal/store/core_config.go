package store

import (
	"database/sql"
	"errors"
	"time"
)

func (s *Store) GetSavedCoreConfigManifest(name string) ([]byte, error) {
	var data []byte
	err := s.db.QueryRow(`SELECT value FROM app_settings WHERE key = ?`, "core.config.saved."+name).Scan(&data)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, nil
	}
	return data, err
}

func (s *Store) SetSavedCoreConfigManifest(name string, data []byte) error {
	_, err := s.db.Exec(`
		INSERT INTO app_settings (key, value, updated_at) VALUES (?, ?, ?)
		ON CONFLICT(key) DO UPDATE SET value = excluded.value, updated_at = excluded.updated_at
	`, "core.config.saved."+name, string(data), time.Now().UnixMilli())
	return err
}
