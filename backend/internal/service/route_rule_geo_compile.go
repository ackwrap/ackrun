package service

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"time"

	"github.com/sagernet/sing-box/common/srs"
	"github.com/sagernet/sing-box/option"
	"github.com/sagernet/sing/common/json"

	"github.com/ackwrap/ackrun/internal/logging"
)

// The caller holds a shared database lock to protect the snapshot from cleanup.
func (svc *RouteRuleService) compiledGeoRuleSetContent(ctx context.Context, tag, kind, code, databasePath, cacheDir string) ([]byte, string, error) {
	cachePath := filepath.Join(cacheDir, tag+".srs")
	if task := geoTransferFor(ctx); task != nil {
		task.path = cachePath
	}
	unlock := svc.lockGeneratedGeoRuleSet(cachePath)
	defer unlock()
	if err := ctx.Err(); err != nil {
		return nil, "", err
	}
	if data, err := os.ReadFile(cachePath); err == nil {
		if err := svc.validateCachedGeoRuleSet(ctx, data, cachePath); err == nil {
			return data, "application/octet-stream", nil
		}
	} else if !os.IsNotExist(err) {
		return nil, "", fmt.Errorf("read compiled Geo rule set: %w", err)
	}
	if task := geoTransferFor(ctx); task != nil {
		task.report(-1)
	}
	data, err := geoDatabaseRuleSetSource(kind, code, databasePath)
	if err != nil {
		return nil, "", err
	}
	if err := os.MkdirAll(cacheDir, 0755); err != nil {
		return nil, "", err
	}
	file, err := os.CreateTemp(cacheDir, "."+tag+"-*.srs")
	if err != nil {
		return nil, "", err
	}
	tmpPath := file.Name()
	defer os.Remove(tmpPath)
	if err := file.Close(); err != nil {
		return nil, "", err
	}
	if err := svc.compileGeoRuleSet(ctx, data, tmpPath); err != nil {
		return nil, "", err
	}
	binary, err := os.ReadFile(tmpPath)
	if err != nil {
		return nil, "", err
	}
	if err := svc.validateCachedGeoRuleSet(ctx, binary, tmpPath); err != nil {
		return nil, "", fmt.Errorf("compiled Geo rule set is invalid: %w", err)
	}
	if err := atomicReplaceFile(tmpPath, cachePath); err != nil {
		return nil, "", err
	}
	logging.Info("route_rule_geo.compile", "_Other Organiser %s,%d -> %d  Bytes", tag, len(data), len(binary))
	return binary, "application/octet-stream", nil
}

func (svc *RouteRuleService) compileGeoRuleSet(ctx context.Context, source []byte, outputPath string) error {
	compileCtx, cancel := context.WithTimeout(ctx, 2*time.Minute)
	defer cancel()
	if svc.ruleSetCompiler != nil {
		return svc.ruleSetCompiler(compileCtx, source, outputPath)
	}
	if err := compileCtx.Err(); err != nil {
		return err
	}
	plain, err := json.UnmarshalExtended[option.PlainRuleSetCompat](source)
	if err != nil {
		return fmt.Errorf("Could not parse the source Geo rule set: %w", err)
	}
	file, err := os.OpenFile(outputPath, os.O_WRONLY|os.O_CREATE|os.O_TRUNC, 0600)
	if err != nil {
		return err
	}
	writeErr := srs.Write(file, plain.Options, plain.Version)
	if err := errors.Join(writeErr, file.Close(), compileCtx.Err()); err != nil {
		return fmt.Errorf("sing-box could not compile the Geo rule set: %w", err)
	}
	return nil
}
