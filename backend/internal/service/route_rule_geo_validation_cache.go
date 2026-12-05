package service

import (
	"bytes"
	"context"
	"crypto/sha256"
	"fmt"
	"sync"

	"github.com/sagernet/sing-box/common/srs"
	"github.com/sagernet/sing-box/route/rule"
)

const geoValidationCacheMaxEntries = 256

type geoRuleSetValidationCache struct {
	mu      sync.Mutex
	entries map[[sha256.Size]byte]struct{}
}

func (svc *RouteRuleService) validateCachedGeoRuleSet(ctx context.Context, data []byte, path string) error {
	if err := ctx.Err(); err != nil {
		return err
	}
	key := sha256.Sum256(data)
	cache := &svc.geoValidations
	cache.mu.Lock()
	_, ok := cache.entries[key]
	cache.mu.Unlock()
	if ok {
		return nil
	}
	if err := validateGeneratedGeoRuleSet(data); err != nil {
		return err
	}
	if err := svc.validateEmbeddedGeoRuleSet(ctx, data, path); err != nil {
		return err
	}
	if err := ctx.Err(); err != nil {
		return err
	}
	// The linked validator only changes when the Ackwrap process is replaced.
	cache.mu.Lock()
	defer cache.mu.Unlock()
	if cache.entries == nil {
		cache.entries = make(map[[sha256.Size]byte]struct{})
	}
	if len(cache.entries) >= geoValidationCacheMaxEntries {
		for key := range cache.entries {
			delete(cache.entries, key)
			break
		}
	}
	cache.entries[key] = struct{}{}
	return nil
}

func (svc *RouteRuleService) validateEmbeddedGeoRuleSet(ctx context.Context, data []byte, path string) error {
	ctx, cancel := context.WithTimeout(ctx, generatedGeoRuleSetValidationTimeout)
	defer cancel()
	if svc.ruleSetValidator != nil {
		return svc.ruleSetValidator(ctx, path)
	}
	compat, err := srs.Read(bytes.NewReader(data), false)
	if err != nil {
		return fmt.Errorf("sing-box parsing Geo set failed: %w", err)
	}
	plain, err := compat.Upgrade()
	if err != nil {
		return err
	}
	for i, item := range plain.Rules {
		if err := ctx.Err(); err != nil {
			return err
		}
		if _, err := rule.NewHeadlessRule(ctx, item); err != nil {
			return fmt.Errorf("Geo Rulebook Number 1 %d The rule is invalid: %w", i+1, err)
		}
	}
	return ctx.Err()
}
