//go:build with_ai

package store

import (
	"encoding/json"
	"github.com/ackwrap/ackrun/internal/model"
)

func (s *Store) HasAIResources() (bool, error) {
	var found bool
	err := s.db.QueryRow("SELECT EXISTS(SELECT 1 FROM ai_resources)").Scan(&found)
	return found, err
}

func (s *Store) AIResources() ([]model.AIResourceInfo, error) {
	rows, err := s.db.Query("SELECT info FROM ai_resources ORDER BY rowid")
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	items := []model.AIResourceInfo{}
	for rows.Next() {
		var raw []byte
		var item model.AIResourceInfo
		if err = rows.Scan(&raw); err != nil {
			return nil, err
		}
		if err = json.Unmarshal(raw, &item); err != nil {
			return nil, err
		}
		items = append(items, item)
	}
	return items, rows.Err()
}

func (s *Store) AIResourceData(id string, revision int64) ([]byte, []byte, error) {
	var data, nonce []byte
	err := s.db.QueryRow("SELECT ciphertext,nonce FROM ai_resources WHERE id=? AND revision=?", id, revision).Scan(&data, &nonce)
	return data, nonce, err
}

func (s *Store) SaveAIResource(info model.AIResourceInfo, data, nonce []byte) (bool, error) {
	raw, err := json.Marshal(info)
	if err != nil {
		return false, err
	}
	if info.Revision == 1 {
		_, err = s.db.Exec("INSERT INTO ai_resources(id,revision,info,ciphertext,nonce) VALUES(?,?,?,?,?)", info.ID, info.Revision, raw, data, nonce)
		return err == nil, err
	}
	res, err := s.db.Exec("UPDATE ai_resources SET revision=?,info=?,ciphertext=?,nonce=? WHERE id=? AND revision=?", info.Revision, raw, data, nonce, info.ID, info.Revision-1)
	if err != nil {
		return false, err
	}
	n, err := res.RowsAffected()
	return n == 1, err
}

func (s *Store) DeleteAIResource(id string, revision int64) (bool, error) {
	res, err := s.db.Exec("DELETE FROM ai_resources WHERE id=? AND revision=?", id, revision)
	if err != nil {
		return false, err
	}
	n, err := res.RowsAffected()
	return n == 1, err
}
