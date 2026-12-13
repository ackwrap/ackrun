package service

import (
	"fmt"
	"sync/atomic"
	"testing"

	"github.com/ackwrap/ackrun/internal/store"
)

var testStoreSeq atomic.Uint64

func openTestStore(t *testing.T) *store.Store {
	t.Helper()
	db, err := openTestStoreErr(t)
	if err != nil {
		t.Fatalf("open test store: %v", err)
	}
	return db
}

func openTestStoreErr(t *testing.T) (*store.Store, error) {
	t.Helper()
	// Use a unique named shared-cache in-memory database per test so concurrent
	// connections from the same *sql.DB pool (e.g. nested queries) share state
	// without hitting Windows disk fsyncs.
	dsn := fmt.Sprintf(
		"file:ackwrap_test_%d?mode=memory&cache=shared&_pragma=busy_timeout(5000)&_pragma=foreign_keys(ON)&_ignored=",
		testStoreSeq.Add(1),
	)
	db, err := store.Open(dsn)
	if err != nil {
		return nil, err
	}
	t.Cleanup(func() { _ = db.Close() })
	return db, nil
}
