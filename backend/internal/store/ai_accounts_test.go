//go:build with_ai

package store

import (
	"bytes"
	"path/filepath"
	"testing"
)

func TestAIProviderCredentialMigration(t *testing.T) {
	db, err := Open(filepath.Join(t.TempDir(), "fixture.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	if _, err = db.db.Exec(aiProvidersSchema); err != nil {
		t.Fatal(err)
	}
	ciphertext, nonce := []byte{1, 2, 3}, []byte{4, 5}
	if _, err = db.db.Exec("INSERT INTO ai_providers(id,config,ciphertext,nonce) VALUES(?,?,?,?)", "p", []byte(`{"id":"p","name":"fixture"}`), ciphertext, nonce); err != nil {
		t.Fatal(err)
	}
	for range 2 {
		if err = db.InitAI(); err != nil {
			t.Fatal(err)
		}
		w, err := db.AIWorkspace()
		if err != nil || len(w.Providers) != 1 || len(w.Providers[0].Accounts) != 1 || w.Providers[0].PreferredAccount != "p" {
			t.Fatal("credential migration was not idempotent")
		}
		data, n, err := db.AIAccountSecret("p", "p")
		if err != nil || !bytes.Equal(data, ciphertext) || !bytes.Equal(n, nonce) {
			t.Fatal("credential changed in migration")
		}
	}
	var count int
	if err = db.db.QueryRow("SELECT count(*) FROM ai_providers WHERE ciphertext IS NOT NULL OR nonce IS NOT NULL").Scan(&count); err != nil || count != 0 {
		t.Fatal("legacy credential remains")
	}
}
