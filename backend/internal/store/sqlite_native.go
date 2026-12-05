//go:build !android && !ios

package store

import _ "modernc.org/sqlite"

const (
	sqliteDriver        = "sqlite"
	sqliteStoreOptions  = "_pragma=journal_mode(WAL)&_pragma=busy_timeout(5000)&_pragma=foreign_keys(ON)"
	sqliteRepairOptions = "_pragma=busy_timeout(5000)"
)

func sqliteDataSource(path, options string) string {
	return path + "?" + options
}
