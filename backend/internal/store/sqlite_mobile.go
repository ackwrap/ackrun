//go:build android || ios

package store

import (
	"net/url"

	// Use the platform libc on mobile. The translated Linux driver can issue
	// legacy syscalls rejected in an Android app's seccomp sandbox.
	_ "github.com/mattn/go-sqlite3"
)

const (
	sqliteDriver        = "sqlite3"
	sqliteStoreOptions  = "_journal_mode=WAL&_synchronous=FULL&_busy_timeout=5000&_foreign_keys=on"
	sqliteRepairOptions = "mode=rw&_busy_timeout=5000"
)

func sqliteDataSource(path, options string) string {
	return (&url.URL{Scheme: "file", Path: path, RawQuery: options}).String()
}
