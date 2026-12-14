package store

import (
	"database/sql"
	"fmt"
	"strings"
	"sync"
	"time"

	"github.com/ackwrap/ackrun/internal/logging"
)

type Store struct {
	db             *sql.DB
	nodeRefsMu     sync.Mutex
	dnsDefaultsMu  sync.Mutex
	configUpdateMu sync.RWMutex
	vpnDefault     bool
}

// UseVPNDefaultInboundMode is set by the application before the store is shared.
func (s *Store) UseVPNDefaultInboundMode() { s.vpnDefault = true }

func Open(dbPath string) (*Store, error) {
	return openStore(dbPath, false)
}

// OpenApplication installs first-run preferences in addition to the schema.
func OpenApplication(dbPath string) (*Store, error) {
	return openStore(dbPath, true)
}

func openStore(dbPath string, application bool) (*Store, error) {
	db, err := sql.Open(sqliteDriver, sqliteDataSource(dbPath, sqliteStoreOptions))
	if err != nil {
		return nil, fmt.Errorf("open db: %w", err)
	}

	// Release per-connection page caches after idle periods. Memory-only
	// databases must keep their connection for the lifetime of the store.
	if dbPath != "" && !strings.Contains(dbPath, ":memory:") && !strings.Contains(dbPath, "mode=memory") {
		db.SetMaxIdleConns(1)
		db.SetConnMaxIdleTime(time.Minute)
	}
	if err := db.Ping(); err != nil {
		db.Close()
		return nil, fmt.Errorf("ping db: %w", err)
	}

	s := &Store{db: db}
	if application {
		if err := s.prepareApplicationSettings(); err != nil {
			db.Close()
			return nil, fmt.Errorf("initialize application settings: %w", err)
		}
	}
	if err := s.migrate(); err != nil {
		db.Close()
		return nil, fmt.Errorf("migrate: %w", err)
	}
	if application {
		if err := s.initializeDNSDefaults(); err != nil {
			db.Close()
			return nil, fmt.Errorf("initialize DNS defaults: %w", err)
		}
	}

	logging.Info("store", "database opened: %s", dbPath)
	return s, nil
}

func (s *Store) Close() error {
	return s.db.Close()
}

func (s *Store) DB() *sql.DB {
	return s.db
}

// HoldConfigUpdate marks a node mutation that must finish before a configuration
// snapshot is generated. Multiple subscription syncs may run concurrently.
func (s *Store) HoldConfigUpdate() func() {
	s.configUpdateMu.RLock()
	return s.configUpdateMu.RUnlock
}

// HoldConfigSnapshot blocks new configuration-visible mutations until the
// generated configuration has been applied and its core lifecycle action ends.
func (s *Store) HoldConfigSnapshot() func() {
	s.configUpdateMu.Lock()
	return s.configUpdateMu.Unlock
}
