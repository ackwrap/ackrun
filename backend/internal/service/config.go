package service

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/paths"
	"github.com/ackwrap/ackrun/internal/store"
)

type ConfigService struct {
	paths           *paths.Paths
	store           *store.Store
	realtime        *RealtimeService
	configValidator func(string) error
	vpnDefault      bool
	validationMu    sync.Mutex
	validationCache map[string]configValidationCacheEntry
}

type configValidationCacheEntry struct {
	modTimeNS int64
	size      int64
	err       error
}

var (
	ErrConfigFileNotFound = errors.New("Configuration file not found")
	ErrConfigFileInvalid  = errors.New("Profile verification failed")
)

var configFileMu sync.Mutex

func NewConfigService(p *paths.Paths, s *store.Store, rt *RealtimeService) *ConfigService {
	return &ConfigService{paths: p, store: s, realtime: rt}
}

func (svc *ConfigService) UseVPNDefaultConfig() { svc.vpnDefault = true }

type MinimalConfig struct {
	Log       MinimalLog        `json:"log"`
	Inbounds  []MinimalInbound  `json:"inbounds"`
	Outbounds []MinimalOutbound `json:"outbounds"`
	Route     MinimalRoute      `json:"route"`
}

type MinimalLog struct {
	Level string `json:"level"`
}

type MinimalInbound struct {
	Type       string `json:"type"`
	Tag        string `json:"tag"`
	Listen     string `json:"listen"`
	ListenPort int    `json:"listen_port"`
}

type MinimalOutbound struct {
	Type      string   `json:"type"`
	Tag       string   `json:"tag"`
	Outbounds []string `json:"outbounds,omitempty"`
}

type MinimalRoute struct {
	Rules []map[string]interface{} `json:"rules"`
}

func (svc *ConfigService) HasConfig() (bool, error) {
	_, ok, err := svc.paths.ActiveConfigPath()
	return ok, err
}

func (svc *ConfigService) GetConfigStatus() (*model.ConfigStatusResponse, error) {
	return svc.getConfigStatus(true)
}

func (svc *ConfigService) GetConfigStatusMetadata() (*model.ConfigStatusResponse, error) {
	return svc.getConfigStatus(false)
}

func (svc *ConfigService) getConfigStatus(validate bool) (*model.ConfigStatusResponse, error) {
	configPath, ok, err := svc.paths.ActiveConfigPath()
	if err != nil {
		return nil, err
	}
	if !ok {
		return &model.ConfigStatusResponse{HasConfig: false}, nil
	}

	info, err := os.Stat(configPath)
	if err != nil {
		return nil, err
	}

	status := &model.ConfigStatusResponse{
		HasConfig: true,
		Validated: validate,
		FileName:  filepath.Base(configPath),
		UpdatedAt: info.ModTime().UnixMilli(),
	}

	if !validate {
		return status, nil
	}
	if err := svc.validateFileCached(configPath, info); err != nil {
		status.Valid = false
		return status, nil
	}
	status.Valid = true
	return status, nil
}

func (svc *ConfigService) ListConfigFiles() ([]model.ConfigFileItem, error) {
	return svc.listConfigFiles(true)
}

func (svc *ConfigService) ListConfigFilesMetadata() ([]model.ConfigFileItem, error) {
	return svc.listConfigFiles(false)
}

func (svc *ConfigService) listConfigFiles(validate bool) ([]model.ConfigFileItem, error) {
	logging.Info("config.list", "listing config files")
	if err := os.MkdirAll(svc.paths.ConfigDir, 0755); err != nil {
		return nil, fmt.Errorf("create config dir: %w", err)
	}
	activePath, hasActive, err := svc.paths.ActiveConfigPath()
	if err != nil {
		return nil, err
	}
	entries, err := os.ReadDir(svc.paths.ConfigDir)
	if err != nil {
		return nil, err
	}
	items := make([]model.ConfigFileItem, 0)
	for _, entry := range entries {
		if entry.IsDir() || !paths.IsConfigFileName(entry.Name()) {
			continue
		}
		path := filepath.Join(svc.paths.ConfigDir, entry.Name())
		info, err := entry.Info()
		if err != nil {
			continue
		}
		item := model.ConfigFileItem{
			Name:      entry.Name(),
			Path:      path,
			Active:    hasActive && filepath.Clean(path) == filepath.Clean(activePath),
			SizeBytes: info.Size(),
			UpdatedAt: info.ModTime().UnixMilli(),
			Validated: validate,
		}
		if validate {
			item.Valid = true
			if err := svc.validateFileCached(path, info); err != nil {
				item.Valid = false
				item.Error = err.Error()
			}
		}
		items = append(items, item)
	}
	sort.Slice(items, func(i, j int) bool {
		if items[i].Active != items[j].Active {
			return items[i].Active
		}
		return items[i].UpdatedAt > items[j].UpdatedAt
	})
	return items, nil
}

func (svc *ConfigService) SetActiveConfig(fileName string) (*model.ConfigStatusResponse, error) {
	requestedName := strings.TrimSpace(fileName)
	normalizedName, err := normalizeConfigFileName(requestedName)
	if err != nil {
		return nil, err
	}
	if filepath.Ext(requestedName) == "" {
		requestedName = normalizedName
	}

	configFileMu.Lock()
	defer configFileMu.Unlock()
	targetPath := filepath.Join(svc.paths.ConfigDir, requestedName)
	info, err := os.Stat(targetPath)
	if os.IsNotExist(err) {
		return nil, fmt.Errorf("%w: %s", ErrConfigFileNotFound, requestedName)
	}
	if err != nil {
		return nil, fmt.Errorf("Failed to read profile: %w", err)
	}
	if !info.Mode().IsRegular() {
		return nil, fmt.Errorf("%w: %s", ErrConfigFileNotFound, requestedName)
	}
	if err := svc.validateFile(targetPath); err != nil {
		return nil, fmt.Errorf("%w: %v", ErrConfigFileInvalid, err)
	}
	if err := writeActiveConfigMarker(svc.paths, targetPath); err != nil {
		return nil, fmt.Errorf("Setting the current configuration failed: %w", err)
	}
	status := &model.ConfigStatusResponse{
		HasConfig: true,
		Validated: true,
		Valid:     true,
		FileName:  requestedName,
		UpdatedAt: info.ModTime().UnixMilli(),
	}
	logging.Info("config.active", "Current configuration has been changed: %s", requestedName)
	if svc.realtime != nil {
		svc.realtime.Broadcast("config.status", status)
	}
	return status, nil
}

func (svc *ConfigService) GenerateDefault() error {
	configFileMu.Lock()
	defer configFileMu.Unlock()
	if svc.vpnDefault {
		if _, found, err := svc.paths.ActiveConfigPath(); found || err != nil {
			return err
		}
	}

	logging.Info("config.generate", "generating minimal config")
	if err := os.MkdirAll(svc.paths.ConfigDir, 0755); err != nil {
		return fmt.Errorf("create config dir: %w", err)
	}

	cfg := MinimalConfig{
		Log: MinimalLog{Level: "info"},
		Inbounds: []MinimalInbound{
			{
				Type:       "mixed",
				Tag:        "mixed-in",
				Listen:     defaultMixedListenAddress(),
				ListenPort: model.DefaultMixedInboundPort,
			},
		},
		Outbounds: []MinimalOutbound{
			{Type: "direct", Tag: "direct"},
			{Type: "selector", Tag: "proxy", Outbounds: []string{"direct"}},
		},
		Route: MinimalRoute{Rules: []map[string]interface{}{}},
	}

	var profile any = cfg
	if svc.vpnDefault {
		profile = svc.initialVPNConfig(cfg)
	}
	data, err := json.MarshalIndent(profile, "", "  ")
	if err != nil {
		return fmt.Errorf("marshal config: %w", err)
	}

	tmpPath := svc.paths.ConfigPath + ".tmp"
	if err := os.WriteFile(tmpPath, data, 0600); err != nil {
		return fmt.Errorf("write temp config: %w", err)
	}
	defer os.Remove(tmpPath)

	if err := svc.validateFile(tmpPath); err != nil {
		return fmt.Errorf("config validation failed: %w", err)
	}
	if _, err := os.Stat(svc.paths.ConfigPath); err == nil {
		if _, _, err := ensureDailyConfigBackup(svc.paths, svc.store, svc.paths.ConfigPath, time.Now()); err != nil {
			return fmt.Errorf("backup current config: %w", err)
		}
	} else if !os.IsNotExist(err) {
		return fmt.Errorf("check current config: %w", err)
	}

	if err := atomicReplaceFile(tmpPath, svc.paths.ConfigPath); err != nil {
		return fmt.Errorf("rename config: %w", err)
	}
	if err := writeActiveConfigMarker(svc.paths, svc.paths.ConfigPath); err != nil {
		return fmt.Errorf("config generated but activation failed: %w", err)
	}

	logging.Info("config.generate", "config generated successfully")

	svc.realtime.Broadcast("config.status", model.ConfigStatusResponse{
		HasConfig: true,
		Validated: true,
		Valid:     true,
		FileName:  filepath.Base(svc.paths.ConfigPath),
		UpdatedAt: time.Now().UnixMilli(),
	})
	svc.realtime.Broadcast("runtime.status", model.RuntimeResponse{
		Status: model.RuntimeStopped, Version: linkedCoreVersion(), CoreMode: "embedded",
	})
	return nil
}

func (svc *ConfigService) initialVPNConfig(base MinimalConfig) map[string]any {
	inboundMode := "tun"
	proxyMode := "rule"
	if svc.store != nil {
		if m := svc.store.GetInboundMode(); m == "tun" || m == "tun_mixed" {
			inboundMode = m
		}
		switch m := svc.store.GetProxyMode(); m {
		case "rule", "global", "direct":
			proxyMode = m
		}
	}
	inbounds := []map[string]any{
		generatedTUNInbound(runtime.GOOS, defaultTUNIPv4Address, defaultTUNIPv6Address, nil, nil),
	}
	if inboundMode == "tun_mixed" {
		mixedInbound := map[string]any{
			"type":        "mixed",
			"tag":         "mixed-in",
			"listen":      defaultMixedListenAddress(),
			"listen_port": model.DefaultMixedInboundPort,
		}
		if svc.store != nil {
			if auth, err := svc.store.GetMixedInboundSettings(); err == nil && auth != nil && auth.Username != "" && auth.Password != "" {
				mixedInbound["users"] = []map[string]string{{
					"username": auth.Username,
					"password": auth.Password,
				}}
			}
		}
		inbounds = append(inbounds, mixedInbound)
	}
	finalOutbound := "proxy"
	if proxyMode == "direct" {
		finalOutbound = "direct"
	}
	cfg := map[string]any{
		"log":       base.Log,
		"inbounds":  inbounds,
		"outbounds": base.Outbounds,
		"dns": map[string]any{
			"servers": []map[string]any{{"type": "udp", "tag": "bootstrap", "server": "1.1.1.1"}},
			"final":   "bootstrap",
		},
		"route": map[string]any{
			"auto_detect_interface":   true,
			"default_domain_resolver": "bootstrap",
			"rules": []map[string]any{
				{"port": 53, "action": "hijack-dns"},
			},
			"final": finalOutbound,
		},
	}
	if svc.store != nil {
		cfg["experimental"] = map[string]any{
			"clash_api": map[string]any{
				"default_mode": proxyMode,
			},
		}
	}
	return cfg
}

func defaultMixedListenAddress() string {
	if runtime.GOOS == "android" || runtime.GOOS == "ios" {
		return "127.0.0.1"
	}
	return "0.0.0.0"
}

func (svc *ConfigService) UpdateRules() (*model.ActionResponse, error) {
	logging.Info("config.rules_update", "rule update requested")
	status, err := svc.GetConfigStatus()
	if err != nil {
		return nil, err
	}
	if !status.HasConfig {
		return nil, fmt.Errorf("no config file found")
	}
	return &model.ActionResponse{Success: true, Message: "no rule sets configured"}, nil
}

func (svc *ConfigService) Backup() (*model.ActionResponse, error) {
	configFileMu.Lock()
	defer configFileMu.Unlock()

	logging.Info("config.backup", "backing up config")
	configPath, ok, err := svc.paths.ActiveConfigPath()
	if err != nil {
		return nil, err
	}
	if !ok {
		return nil, fmt.Errorf("no config file found")
	}

	backup, created, err := ensureDailyConfigBackup(svc.paths, svc.store, configPath, time.Now())
	if err != nil {
		return nil, fmt.Errorf("backup config: %w", err)
	}
	message := "today's config backup already exists"
	if created {
		message = "config backed up: " + backup.FileName
	}
	return &model.ActionResponse{Success: true, Message: message}, nil
}

func (svc *ConfigService) ListBackups() ([]model.ConfigBackup, error) {
	configFileMu.Lock()
	defer configFileMu.Unlock()
	logging.Info("config.backup_list", "listing config backups")
	return syncConfigBackups(svc.paths, svc.store)
}

func (svc *ConfigService) RestoreLatestBackup() (*model.ActionResponse, error) {
	configFileMu.Lock()
	defer configFileMu.Unlock()

	logging.Info("config.restore", "restoring latest config backup")
	backups, err := syncConfigBackups(svc.paths, svc.store)
	if err != nil {
		return nil, err
	}
	if len(backups) == 0 {
		return nil, fmt.Errorf("no config backup found")
	}
	backup := backups[0]

	data, err := os.ReadFile(backup.Path)
	if err != nil {
		return nil, fmt.Errorf("read backup: %w", err)
	}
	version := linkedCoreVersion()
	data, migrated, err := migrateInlineACMEConfig(data, version)
	if err != nil {
		return nil, fmt.Errorf("migrate backup config: %w", err)
	}
	if migrated > 0 {
		logging.Info("config.migrate", "Moved when Backup Restored %d Inline ACME configuration, core version: %s", migrated, version)
	}
	if err := os.MkdirAll(svc.paths.ConfigDir, 0755); err != nil {
		return nil, fmt.Errorf("create config dir: %w", err)
	}
	targetPath := filepath.Join(svc.paths.ConfigDir, backup.ConfigName)
	stagedFile, err := os.CreateTemp(svc.paths.ConfigDir, ".ackwrap-restore-*.tmp")
	if err != nil {
		return nil, fmt.Errorf("create restore temp config: %w", err)
	}
	tmpPath := stagedFile.Name()
	if _, err := stagedFile.Write(data); err != nil {
		stagedFile.Close()
		os.Remove(tmpPath)
		return nil, fmt.Errorf("write temp config: %w", err)
	}
	if err := stagedFile.Close(); err != nil {
		os.Remove(tmpPath)
		return nil, fmt.Errorf("close temp config: %w", err)
	}
	defer os.Remove(tmpPath)
	if err := svc.validateFile(tmpPath); err != nil {
		return nil, fmt.Errorf("backup config invalid: %w", err)
	}
	if _, err := os.Stat(targetPath); err == nil {
		if _, _, err := ensureDailyConfigBackup(svc.paths, svc.store, targetPath, time.Now()); err != nil {
			return nil, fmt.Errorf("backup current config before restore: %w", err)
		}
	} else if !os.IsNotExist(err) {
		return nil, fmt.Errorf("check restore target: %w", err)
	}
	if err := atomicReplaceFile(tmpPath, targetPath); err != nil {
		return nil, fmt.Errorf("restore config: %w", err)
	}
	if err := writeActiveConfigMarker(svc.paths, targetPath); err != nil {
		return nil, fmt.Errorf("config restored but activation failed: %w", err)
	}

	status, _ := svc.GetConfigStatus()
	if status != nil && svc.realtime != nil {
		svc.realtime.Broadcast("config.status", status)
	}
	return &model.ActionResponse{Success: true, Message: "config restored"}, nil
}

func (svc *ConfigService) validateFile(path string) error {
	validate := svc.configValidator
	if validate == nil {
		validate = checkLinkedCoreFile
	}
	if err := validate(path); err != nil {
		return err
	}

	logging.Info("config.validate", "config validated: %s", path)
	return nil
}

func (svc *ConfigService) validateFileCached(path string, info os.FileInfo) error {
	svc.validationMu.Lock()
	defer svc.validationMu.Unlock()

	key := filepath.Clean(path)
	if cached, ok := svc.validationCache[key]; ok && cached.modTimeNS == info.ModTime().UnixNano() && cached.size == info.Size() {
		return cached.err
	}
	err := svc.validateFile(path)
	if svc.validationCache == nil {
		svc.validationCache = make(map[string]configValidationCacheEntry)
	}
	svc.validationCache[key] = configValidationCacheEntry{
		modTimeNS: info.ModTime().UnixNano(),
		size:      info.Size(),
		err:       err,
	}
	return err
}

func getConfigDir(p *paths.Paths) string {
	return p.ConfigDir
}
