//go:build !android && !ios

package store

import (
	"database/sql"
	"net/url"
	"path/filepath"
	"strings"

	_ "modernc.org/sqlite"
)

const (
	sqliteDriver        = "sqlite"
	sqliteStoreOptions  = "_pragma=journal_mode(WAL)&_pragma=busy_timeout(5000)&_pragma=foreign_keys(ON)"
	sqliteRepairOptions = "_pragma=busy_timeout(5000)"
)

func sqliteDataSource(path, options string) string {
	return path + "?" + options
}

// OpenReadOnlySQLite opens an external SQLite database in strict read-only mode
// without creating files or mutating WAL state.
func OpenReadOnlySQLite(path string) (*sql.DB, error) {
	abs, err := filepath.Abs(path)
	if err == nil {
		path = abs
	}
	slashed := filepath.ToSlash(path)
	if !strings.HasPrefix(slashed, "/") {
		slashed = "/" + slashed
	}
	dsn := (&url.URL{
		Scheme:   "file",
		Path:     slashed,
		RawQuery: "mode=ro&_pragma=busy_timeout(2000)&_pragma=query_only(ON)",
	}).String()
	return sql.Open(sqliteDriver, dsn)
}
