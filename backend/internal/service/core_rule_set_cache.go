package service

import (
	"bytes"
	"crypto/sha256"
	"os"
	"path/filepath"
	"time"

	"github.com/sagernet/bbolt"
	"github.com/sagernet/sing-box/adapter"
	C "github.com/sagernet/sing-box/constant"
	"github.com/sagernet/sing-box/option"
	singservice "github.com/sagernet/sing/service"
)

func ruleSetCachePath(experimental *option.ExperimentalOptions) string {
	if experimental == nil || experimental.CacheFile == nil || !experimental.CacheFile.Enabled {
		return ""
	}
	path := experimental.CacheFile.Path
	if path == "" {
		path = "cache.db"
	}
	if abs, err := filepath.Abs(path); err == nil {
		return abs
	}
	return filepath.Clean(path)
}

func sameFilePath(a, b string) bool {
	if a == "" || b == "" {
		return false
	}
	if a == b {
		return true
	}
	infoA, err := os.Stat(a)
	if err != nil {
		return false
	}
	infoB, err := os.Stat(b)
	if err != nil {
		return false
	}
	return os.SameFile(infoA, infoB)
}

func (svc *SingboxService) hasGuardedRuleSet(experimental *option.ExperimentalOptions, tag, url, format string) bool {
	path := ruleSetCachePath(experimental)
	if path == "" {
		return false
	}
	cacheID := experimental.CacheFile.CacheID
	svc.mu.Lock()
	var live *embeddedLibraryInstance
	if run := svc.readyEmbeddedRunLocked(); run != nil {
		live, _ = run.instance.(*embeddedLibraryInstance)
	}
	svc.mu.Unlock()

	var saved *adapter.SavedBinary
	if live != nil && sameFilePath(live.cachePath, path) {
		// The running core holds the database's exclusive lock.
		cache := singservice.FromContext[adapter.CacheFile](live.ctx)
		if cache == nil || cache.CacheID() != cacheID {
			return false
		}
		saved = cache.LoadRuleSet(tag)
	} else {
		saved = readRuleSetCache(path, cacheID, tag)
	}
	// A tag alone cannot distinguish desktop, filtered and guarded content.
	// In particular, never infer safety from a legacy record without a hash.
	expected := sha256.Sum256([]byte(url))
	if saved == nil || saved.LastUpdated.IsZero() || !bytes.Equal(saved.URLHash, expected[:]) {
		return false
	}
	_, err := filterSubscriptionProcesses(saved.Content, format == C.RuleSetFormatBinary, true)
	return err == nil
}

// Match the pinned core's experimental/cachefile bucket layout. Starting a
// cache service here would create, migrate or reset a database during preflight.
func readRuleSetCache(path, cacheID, tag string) (saved *adapter.SavedBinary) {
	info, err := os.Stat(path)
	if err != nil || !info.Mode().IsRegular() || info.Size() == 0 {
		return nil
	}
	// Damaged Bolt pages can panic on access. Treat them as a cache miss.
	defer func() {
		if recover() != nil {
			saved = nil
		}
	}()
	db, err := bbolt.Open(path, 0600, &bbolt.Options{ReadOnly: true, Timeout: 100 * time.Millisecond})
	if err != nil {
		return nil
	}
	defer db.Close()
	var record adapter.SavedBinary
	err = db.View(func(tx *bbolt.Tx) error {
		key := []byte("rule_set")
		var bucket *bbolt.Bucket
		if cacheID == "" {
			bucket = tx.Bucket(key)
		} else if parent := tx.Bucket([]byte("\x00" + cacheID)); parent != nil {
			bucket = parent.Bucket(key)
		}
		if bucket == nil {
			return os.ErrNotExist
		}
		return record.UnmarshalBinary(bucket.Get([]byte(tag)))
	})
	if err != nil {
		return nil
	}
	return &record
}
