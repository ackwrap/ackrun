package store

import (
	"database/sql"
	"errors"
	"time"
)

func (s *Store) GetLanguage() (string, error) {
	var value string
	err := s.db.QueryRow(`SELECT value FROM app_settings WHERE key = 'app.language'`).Scan(&value)
	if errors.Is(err, sql.ErrNoRows) {
		return "", nil
	}
	return value, err
}

func (s *Store) SetLanguage(value string) error {
	_, err := s.db.Exec(`
		INSERT INTO app_settings (key, value, updated_at)
		VALUES ('app.language', ?, ?)
		ON CONFLICT(key) DO UPDATE SET value = excluded.value, updated_at = excluded.updated_at
	`, value, time.Now().Unix())
	return err
}
