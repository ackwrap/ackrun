package main

import (
	"path/filepath"
	"testing"
)

func TestSystemServiceTokenIsStable(t *testing.T) {
	dir := t.TempDir()
	token, err := ensureServiceToken(dir)
	if err != nil {
		t.Fatal(err)
	}
	persisted, err := readServiceToken(filepath.Join(dir, "management-token"))
	if err != nil || persisted != token || len(token) < 32 {
		t.Fatal("system service token was not persisted")
	}
	restarted, err := ensureServiceToken(dir)
	if err != nil || restarted != token {
		t.Fatal("a service restart changed the token")
	}
}
