package service

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"runtime"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"
	"unicode"

	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/parser"
	"github.com/ackwrap/ackrun/internal/paths"
	"github.com/ackwrap/ackrun/internal/protocol/tsubasa"
	"github.com/ackwrap/ackrun/internal/store"
)

var outboundTagUnsafePattern = regexp.MustCompile(`[^A-Za-z0-9_.\-\p{Han}]+`)

var ErrInvalidConfigFileName = errors.New("Invalid configuration file name")

const (
	defaultRuleSetHTTPClientTag = "ackwrap-rule-set-direct"
	managedDNSHostsServerTag    = "ackwrap-hosts"
	defaultTUNIPv4Address       = "172.31.255.1/30"
	defaultTUNIPv6Address       = "fdfe:dcba:9875::1/126"
	defaultAutoRedirectMark     = 0x2024
	defaultTUNIPv4LinkLocal     = "169.254.0.0/16"
	defaultTUNIPv6LinkLocal     = "fe80::/10"
	legacyDefaultTUNIPv4Address = "172.19.0.1/30"
	previousDefaultTUNIPv4      = "172.254.0.1/30"
	previousDefaultTUNIPv6      = "fdfe:dcba:9876::1/126"
)

// ConfigGeneratorService 配置生成服务
type ConfigGeneratorService struct {
	previewMode           string // only on a private rendering worker
	store                 *store.Store
	paths                 *paths.Paths
	singbox               configGeneratorCore
	readCoreVersion       func() string
	checkCoreConfig       func(string) error
	dnsmasqSupported      func() bool
	nodeBypassLookup      func(context.Context, string) ([]net.IP, error)
	runtimeAPISecret      string
	routingPolicy         *coreRoutingPolicy
	generatedManifest     *coreConfigManifest // configMu, paired with the validated temp file
	configMu              sync.Mutex
	coreRestartGeneration atomic.Uint64
}

func (s *ConfigGeneratorService) proxyMode() string {
	if s.previewMode != "" {
		return s.previewMode
	}
	return s.store.GetProxyMode()
}

func (s *ConfigGeneratorService) SetRuntimeAPISecret(secret string) {
	s.runtimeAPISecret = strings.TrimSpace(secret)
}

func runtimeAPIServiceMatches(rawServices interface{}, secret string) bool {
	services, ok := rawServices.([]interface{})
	if !ok {
		return false
	}
	for _, rawService := range services {
		serviceConfig, ok := rawService.(map[string]interface{})
		if !ok || serviceConfig["type"] != "api" || serviceConfig["listen"] != singboxRuntimeAPIHost || serviceConfig["secret"] != secret {
			continue
		}
		port, ok := serviceConfig["listen_port"].(float64)
		if ok && port == singboxRuntimeAPIPort {
			return true
		}
	}
	return false
}

type configGeneratorCore interface {
	ScheduledRestart() (*model.ActionResponse, error)
}

// NewConfigGeneratorService 创建配置生成服务
func NewConfigGeneratorService(store *store.Store, paths *paths.Paths, singbox ...*SingboxService) *ConfigGeneratorService {
	var sb *SingboxService
	if len(singbox) > 0 {
		sb = singbox[0]
	}
	service := &ConfigGeneratorService{
		store:   store,
		paths:   paths,
		singbox: sb,
	}
	if sb != nil {
		service.readCoreVersion = sb.getVersion
		service.checkCoreConfig = sb.checkConfig
	}
	return service
}

// Generate 生成完整配置
func (s *ConfigGeneratorService) Generate(req *model.ConfigGenerateRequest) (*model.ConfigGenerateResponse, error) {
	releaseConfigSnapshot := s.store.HoldConfigSnapshot()
	defer releaseConfigSnapshot()
	s.configMu.Lock()
	defer s.configMu.Unlock()
	result, err := s.generateCandidateLocked(req)
	if err != nil {
		return nil, err
	}
	if result.Valid {
		if err := s.store.SetConfigGenerateRequest(req); err != nil {
			return nil, fmt.Errorf("Failed to save configuration generation parameters: %w", err)
		}
		logSettings, err := s.store.GetLogSettings()
		if err != nil {
			return nil, fmt.Errorf("Reading log settings failed: %w", err)
		}
		if err := s.store.SetLogSettings(&model.LogSettings{Level: req.LogLevel, Timestamp: logSettings.Timestamp}); err != nil {
			return nil, fmt.Errorf("Saving log settings failed: %w", err)
		}
	}
	return result, nil
}

// GenerateCurrent 使用最近一次校验通过的参数生成配置。
func (s *ConfigGeneratorService) GenerateCurrent() (*model.ConfigGenerateResponse, error) {
	releaseConfigSnapshot := s.store.HoldConfigSnapshot()
	defer releaseConfigSnapshot()
	s.configMu.Lock()
	defer s.configMu.Unlock()
	req, err := s.currentGenerateRequest()
	if err != nil {
		return nil, err
	}
	return s.generateCandidateLocked(req)
}

var ErrNoEnabledNodes = errors.New("没有可用节点，请先添加订阅或手动添加节点，并确保节点已启用")

// EnsureInitialConfig uses the full managed profile and preserves an existing selection.
func (s *ConfigGeneratorService) EnsureInitialConfig() error {
	if core, ok := s.singbox.(*SingboxService); ok && core != nil && s.store != nil {
		if applied, err := readAppliedCoreConfig(s.paths); err != nil || applied != nil {
			return err
		}
		devices, err := s.deviceRules()
		if err != nil {
			return err
		}
		if len(devices) > 0 {
			return ErrConfigConfirmation
		}
	}
	if _, exists, err := s.paths.ActiveConfigPath(); err != nil || exists {
		return err
	}
	releaseConfigSnapshot := s.store.HoldConfigSnapshot()
	defer releaseConfigSnapshot()
	s.configMu.Lock()
	defer s.configMu.Unlock()
	if _, exists, err := s.paths.ActiveConfigPath(); err != nil || exists {
		return err
	}
	nodes, err := s.store.ListEnabledNodes()
	if err != nil {
		return err
	}
	if len(nodes) == 0 {
		return ErrNoEnabledNodes
	}
	req, err := s.currentGenerateRequest()
	if err != nil {
		return err
	}
	defer s.discardGeneratedConfig()
	result, err := s.generateCandidateLocked(req)
	if err != nil {
		return err
	}
	if !result.Valid {
		return errors.New(strings.TrimSpace(result.Error))
	}
	if err := s.store.SetConfigGenerateRequest(req); err != nil {
		return err
	}
	return s.applyLocked("")
}

// GetGenerateRequest 返回最近一次校验通过的生成参数。
func (s *ConfigGeneratorService) GetGenerateRequest() (*model.ConfigGenerateRequest, error) {
	s.configMu.Lock()
	defer s.configMu.Unlock()
	return s.previewRequest("")
}

// ReconcileCurrent 在同一临界区内生成并应用配置，避免临时文件被并发请求替换。
func (s *ConfigGeneratorService) ReconcileCurrent() (*model.ConfigGenerateResponse, error) {
	return s.ReconcileCurrentWithCallback(nil)
}

// ReconcileCurrentWithCallback keeps configuration-visible updates blocked until
// the caller has loaded the applied configuration into the running core.
func (s *ConfigGeneratorService) ReconcileCurrentWithCallback(afterApply func() error) (*model.ConfigGenerateResponse, error) {
	if core, ok := s.singbox.(*SingboxService); ok && core != nil {
		result, err := s.reconcileAppliedCoreConfig()
		if err == nil && result.Valid && afterApply != nil {
			err = afterApply()
		}
		return result, err
	}
	releaseConfigSnapshot := s.store.HoldConfigSnapshot()
	defer releaseConfigSnapshot()
	s.configMu.Lock()
	defer s.configMu.Unlock()
	defer s.discardGeneratedConfig()
	result, err := s.generateCurrentLocked()
	if err != nil {
		return result, err
	}
	if !result.Valid {
		return result, err
	}
	unchanged, err := s.generatedConfigMatchesActive()
	if err != nil {
		return result, err
	}
	if unchanged {
		logging.Info("config_generator.reconcile", "Generate configuration consistent with activity configuration, skip application")
		if afterApply != nil {
			if err := afterApply(); err != nil {
				return result, fmt.Errorf("Configure applied, but running failed to load: %w", err)
			}
		}
		return result, nil
	}
	if err := s.applyLocked(""); err != nil {
		return result, err
	}
	if afterApply != nil {
		if err := afterApply(); err != nil {
			return result, fmt.Errorf("Configure applied, but running failed to load: %w", err)
		}
	}
	return result, nil
}

// Scheduled restarts retain the approved routing policy. They cannot accept
// changes awaiting review in the management panel.
func (s *ConfigGeneratorService) ReconcileCurrentForScheduledRestart(observedRestartGeneration uint64) (*model.ConfigGenerateResponse, error) {
	if core, ok := s.singbox.(*SingboxService); ok && core != nil {
		result, err := s.reconcileAppliedCoreConfig()
		if err != nil || !result.Valid {
			return result, err
		}
		if _, err := core.ScheduledRestart(); err != nil {
			return result, fmt.Errorf("Time to restart the core failed: %w", err)
		}
		s.coreRestartGeneration.Add(1)
		return result, nil
	}
	releaseConfigSnapshot := s.store.HoldConfigSnapshot()
	defer releaseConfigSnapshot()
	s.configMu.Lock()
	defer s.configMu.Unlock()
	defer s.discardGeneratedConfig()
	result, err := s.generateCurrentLocked()
	if err != nil {
		return result, err
	}
	if !result.Valid {
		return result, err
	}
	unchanged, err := s.generatedConfigMatchesActive()
	if err != nil {
		return result, err
	}
	if unchanged {
		if s.CoreRestartGeneration() > observedRestartGeneration {
			logging.Info("config_generator.reconcile", "Configure Coordinate completed core reload required for this scheduled restart, skip repeat restart")
			return result, nil
		}
	}
	if !unchanged {
		if err := s.applyLocked(""); err != nil {
			return result, err
		}
	}
	if s.singbox == nil {
		return result, fmt.Errorf("Configure applied, but not available to restart service on time")
	}
	if _, err := s.singbox.ScheduledRestart(); err != nil {
		return result, fmt.Errorf("Configure applied, but timed to restart core failed: %w", err)
	}
	s.coreRestartGeneration.Add(1)
	return result, nil
}

func (s *ConfigGeneratorService) CoreRestartGeneration() uint64 {
	return s.coreRestartGeneration.Load()
}

func (s *ConfigGeneratorService) discardGeneratedConfig() {
	s.generatedManifest = nil
	tmpPath := filepath.Join(s.paths.DataDir, "config.tmp.json")
	if err := os.Remove(tmpPath); err != nil && !os.IsNotExist(err) {
		logging.Info("config_generator.reconcile", "Failed to delete unchanged generation configuration: %v", err)
	}
}

func (s *ConfigGeneratorService) generatedConfigMatchesActive() (bool, error) {
	configPath, exists, err := s.paths.ActiveConfigPath()
	if err != nil {
		return false, fmt.Errorf("Could not access the active configuration: %w", err)
	}
	if !exists {
		return false, nil
	}
	generated, err := os.ReadFile(filepath.Join(s.paths.DataDir, "config.tmp.json"))
	if err != nil {
		return false, fmt.Errorf("Reading generation configuration failed: %w", err)
	}
	active, err := os.ReadFile(configPath)
	if err != nil {
		return false, fmt.Errorf("Reading activity configuration failed: %w", err)
	}
	return bytes.Equal(generated, active), nil
}

func (s *ConfigGeneratorService) generateCurrentLocked() (*model.ConfigGenerateResponse, error) {
	req, err := s.currentGenerateRequest()
	if err != nil {
		return nil, err
	}
	return s.generateLocked(req)
}

func (s *ConfigGeneratorService) currentGenerateRequest() (*model.ConfigGenerateRequest, error) {
	req, err := s.loadConfigGenerateRequest()
	if err != nil {
		return nil, err
	}
	if req == nil {
		req = &model.ConfigGenerateRequest{
			DefaultOutbound: "direct",
			InboundListen:   defaultMixedListenAddress(),
			InboundPort:     model.DefaultMixedInboundPort,
			TUNIPv4Address:  defaultTUNIPv4Address,
			TUNIPv6Address:  defaultTUNIPv6Address,
			LogLevel:        s.store.GetLogLevel(),
		}
	}
	return req, nil
}

func (s *ConfigGeneratorService) loadConfigGenerateRequest() (*model.ConfigGenerateRequest, error) {
	req, migrated, err := s.store.MigrateConfigGenerateRequestTUNAddresses(
		previousDefaultTUNIPv4,
		defaultTUNIPv4Address,
		previousDefaultTUNIPv6,
		defaultTUNIPv6Address,
	)
	if err != nil {
		return nil, fmt.Errorf("Failed to read configuration generation parameters: %w", err)
	}
	if migrated {
		logging.Info("config_generator.migrate", "Moved old TUN address")
	}
	return req, nil
}

func (s *ConfigGeneratorService) generateLocked(req *model.ConfigGenerateRequest) (*model.ConfigGenerateResponse, error) {
	return s.generateLockedTo(req, filepath.Join(s.paths.DataDir, "config.tmp.json"))
}

func (s *ConfigGeneratorService) generateLockedTo(req *model.ConfigGenerateRequest, tmpPath string) (*model.ConfigGenerateResponse, error) {
	req.LogLevel = strings.ToLower(strings.TrimSpace(req.LogLevel))
	if req.LogLevel == "" {
		req.LogLevel = s.store.GetLogLevel()
	}
	var err error
	req.TUNIPv4Address, req.TUNIPv6Address, err = normalizeTUNAddresses(req.TUNIPv4Address, req.TUNIPv6Address)
	if err != nil {
		return nil, err
	}

	logging.Info("config_generator.generate", "Start generating configuration, default exit station: %s", req.DefaultOutbound)
	if err := s.validateDevicePolicies(); err != nil {
		return nil, err
	}
	// Resolve once per generation so routing and TUN use the same address snapshot.
	nodeBypass, err := s.resolveNodeServerBypass(context.Background())
	if err != nil {
		return nil, fmt.Errorf("Could not generate excluded addresses for node servers: %w", err)
	}

	// 1. 生成 inbounds
	inbounds, err := s.generateInbounds(req.InboundListen, req.InboundPort, req.TUNIPv4Address, req.TUNIPv6Address, nodeBypass)
	if err != nil {
		return nil, fmt.Errorf("Could not generate inbounds: %w", err)
	}

	// 2. 生成 outbounds / endpoints
	requireUsableProxy, err := s.dnsRequiresUsableProxy(req.DefaultOutbound)
	if err != nil {
		return nil, fmt.Errorf("Could not validate the DNS proxy outbound: %w", err)
	}
	outbounds, endpoints, err := s.generateOutbounds(requireUsableProxy)
	if err != nil {
		return nil, fmt.Errorf("Could not generate outbounds: %w", err)
	}
	// 3. 生成 route
	route, err := s.generateRoute(req.DefaultOutbound, nodeBypass)
	if err != nil {
		return nil, fmt.Errorf("Could not generate routing configuration: %w", err)
	}
	logLevel := req.LogLevel

	// 4. 获取实验性功能设置
	expSettings, _ := s.store.GetExperimentalSettings()
	if expSettings == nil {
		expSettings = &model.ExperimentalSettingsResponse{
			ClashAPIEnabled:  true,
			ClashAPIPort:     "9090",
			CacheFileEnabled: true,
		}
	}

	// 5. 合并完整配置
	config := map[string]interface{}{
		"log": map[string]interface{}{
			"level":     logLevel,
			"timestamp": s.store.GetLogTimestamp(),
		},
		"http_clients": []map[string]interface{}{
			{"tag": defaultRuleSetHTTPClientTag},
		},
		"inbounds":  inbounds,
		"outbounds": outbounds,
		"route":     route,
	}
	if len(endpoints) > 0 {
		config["endpoints"] = endpoints
	}
	if s.runtimeAPISecret != "" {
		if req.InboundPort == singboxRuntimeAPIPort {
			return nil, fmt.Errorf("Mixed Port %d  Conflict with core running API", singboxRuntimeAPIPort)
		}
		config["services"] = []map[string]interface{}{singboxRuntimeAPIServiceConfig(s.runtimeAPISecret)}
	}

	dnsGlobalSettings, err := s.effectiveDNSGlobalSettings()
	if err != nil {
		return nil, fmt.Errorf("Reading DNS global settings failed: %w", err)
	}
	if dnsGlobalSettings != nil && dnsGlobalSettings.Enabled {
		routeFinal, _ := route["final"].(string)
		dns, err := s.generateDNSFromDatabase(routeFinal)
		if err != nil {
			return nil, fmt.Errorf("Failed to generate DNS configuration: %w", err)
		}
		if len(dns) > 0 {
			if err := validateDNSDetourPaths(dns, outbounds, endpoints); err != nil {
				return nil, fmt.Errorf("Could not validate the DNS detour: %w", err)
			}
			config["dns"] = dns
		}
	}

	// 6. 添加实验性功能配置
	experimental := map[string]interface{}{}

	// Clash API - 必须支持，强制启用
	port := expSettings.ClashAPIPort
	if port == "" {
		port = "9090"
	}
	if s.runtimeAPISecret != "" {
		if isSingboxRuntimeAPIPort(port) {
			return nil, fmt.Errorf("Clash API Port %d  Conflict with core running API", singboxRuntimeAPIPort)
		}
	}
	// 使用 proxy.mode 作为 Clash API 的默认模式，与控制面板保持一致
	proxyMode := s.proxyMode()
	controller := net.JoinHostPort("127.0.0.1", port)
	clashAPI := map[string]interface{}{
		"external_controller": controller,
		"default_mode":        proxyMode,
		// 内置界面通过 Ackwrap API 访问核心，不需要开放跨域访问。
		"access_control_allow_origin":          []string{},
		"access_control_allow_private_network": false,
	}
	if expSettings.ClashAPISecret != "" {
		clashAPI["secret"] = expSettings.ClashAPISecret
	}
	experimental["clash_api"] = clashAPI
	logging.Info("config_generator.experimental", "Clash API has been enabled: %s, mode: %s", controller, proxyMode)

	if cacheFile := s.cacheFileConfig(expSettings, retainFakeIPMappings(dnsGlobalSettings)); cacheFile != nil {
		experimental["cache_file"] = cacheFile
	}

	config["experimental"] = experimental

	// 7. 添加 NTP 配置
	ntpSettings, _ := s.store.GetNTPSettings()
	if ntpSettings == nil {
		ntpSettings = &model.NTPSettingsResponse{
			Enabled: true, Server: "time.apple.com", ServerPort: 123,
			Interval: "30m", Detour: "direct",
		}
	}
	if ntpSettings.Enabled {
		ntpConfig := map[string]interface{}{
			"enabled":         true,
			"server":          ntpSettings.Server,
			"server_port":     ntpSettings.ServerPort,
			"interval":        ntpSettings.Interval,
			"write_to_system": false,
		}
		if ntpSettings.Detour != "" && ntpSettings.Detour != "direct" {
			ntpConfig["detour"] = ntpSettings.Detour
		}
		config["ntp"] = ntpConfig
		logging.Info("config_generator.ntp", "NTP enabled: %s:%d, interval: %s", ntpSettings.Server, ntpSettings.ServerPort, ntpSettings.Interval)
	}

	// 5. 生成临时配置文件
	if err := s.writeConfigFile(tmpPath, config); err != nil {
		return nil, fmt.Errorf("Could not write the temporary configuration file: %w", err)
	}

	// 6. 验证配置
	valid, errMsg := s.validateConfig(tmpPath)

	return &model.ConfigGenerateResponse{
		Config:   redactConfigAccessTokens(config).(map[string]interface{}),
		Valid:    valid,
		Error:    redactAccessToken(s.redactConfigSecrets(redactConfigValuesFromMessage(errMsg, config))),
		FilePath: tmpPath,
	}, nil
}

func isSingboxRuntimeAPIPort(port string) bool {
	parsed, err := strconv.Atoi(strings.TrimSpace(port))
	return err == nil && parsed == singboxRuntimeAPIPort
}

func redactConfigAccessTokens(value interface{}) interface{} {
	switch typed := value.(type) {
	case map[string]interface{}:
		redacted := make(map[string]interface{}, len(typed))
		for key, item := range typed {
			if enabled, ok := item.(bool); ok && key == "obfs" && typed["type"] == tsubasa.Type {
				redacted[key] = enabled
				continue
			}
			if isSensitiveConfigField(key) && configSecretPresent(item) {
				redacted[key] = "[REDACTED]"
				continue
			}
			redacted[key] = redactConfigAccessTokens(item)
		}
		return redacted
	case []interface{}:
		redacted := make([]interface{}, len(typed))
		for index, item := range typed {
			redacted[index] = redactConfigAccessTokens(item)
		}
		return redacted
	case []map[string]interface{}:
		redacted := make([]map[string]interface{}, len(typed))
		for index, item := range typed {
			redacted[index] = redactConfigAccessTokens(item).(map[string]interface{})
		}
		return redacted
	case map[string]string:
		redacted := make(map[string]string, len(typed))
		for key, item := range typed {
			if isSensitiveConfigField(key) && item != "" {
				redacted[key] = "[REDACTED]"
			} else {
				redacted[key] = redactAccessToken(item)
			}
		}
		return redacted
	case []map[string]string:
		redacted := make([]map[string]string, len(typed))
		for index, item := range typed {
			redacted[index] = redactConfigAccessTokens(item).(map[string]string)
		}
		return redacted
	case string:
		return redactAccessToken(typed)
	default:
		return value
	}
}

func isSensitiveConfigField(key string) bool {
	normalized := strings.ToLower(strings.ReplaceAll(strings.TrimSpace(key), "-", "_"))
	switch normalized {
	case "password", "secret", "private_key", "private_key_path", "private_key_passphrase",
		"client_key", "client_key_path", "client_key_password", "pre_shared_key", "preshared_key", "psk",
		"auth_key", "cookie", "static_key", "static_key_path", "mca_key", "mca_key_path", "mca_key_password", "pin", "key", "key_path",
		"uuid", "auth", "auth_str", "obfs", "obfs_password", "obfs_param", "protocol_param", "encryption", "plugin_opts",
		"authorization", "proxy_authorization":
		return true
	default:
		return false
	}
}

func configSecretPresent(value interface{}) bool {
	switch typed := value.(type) {
	case nil:
		return false
	case string:
		return typed != ""
	case []string:
		return len(typed) > 0
	case []interface{}:
		return len(typed) > 0
	case map[string]interface{}:
		return len(typed) > 0
	case map[string]string:
		return len(typed) > 0
	default:
		return true
	}
}

func redactConfigValuesFromMessage(message string, value interface{}) string {
	switch typed := value.(type) {
	case map[string]interface{}:
		if message != "" && typed["type"] == tsubasa.Type {
			message = collectCoreSecrets(typed).redact(message)
		}
		for key, item := range typed {
			if isSensitiveConfigField(key) {
				if nested, ok := item.(map[string]interface{}); ok {
					message = redactConfigValuesFromMessage(message, nested)
					continue
				}
				message = redactConfigSecretValue(message, item)
				continue
			}
			message = redactConfigValuesFromMessage(message, item)
		}
	case []interface{}:
		for _, item := range typed {
			message = redactConfigValuesFromMessage(message, item)
		}
	case []map[string]interface{}:
		for _, item := range typed {
			message = redactConfigValuesFromMessage(message, item)
		}
	}
	return message
}

func redactConfigSecretValue(message string, value interface{}) string {
	switch typed := value.(type) {
	case string:
		if typed != "" {
			return strings.ReplaceAll(message, typed, "[REDACTED]")
		}
	case []string:
		for _, item := range typed {
			message = redactConfigSecretValue(message, item)
		}
	case []interface{}:
		for _, item := range typed {
			message = redactConfigSecretValue(message, item)
		}
	}
	return message
}

func redactConfigFileValuesFromMessage(message string, configPath string) string {
	content, err := os.ReadFile(configPath)
	if err != nil {
		return message
	}
	var config map[string]interface{}
	if err := json.Unmarshal(content, &config); err != nil {
		return message
	}
	return redactConfigValuesFromMessage(message, config)
}

func (s *ConfigGeneratorService) redactConfigSecrets(message string) string {
	if s.runtimeAPISecret != "" {
		message = strings.ReplaceAll(message, s.runtimeAPISecret, "[REDACTED]")
	}
	items, err := s.store.ListNodeExposures()
	if err != nil {
		return message
	}
	for _, item := range items {
		if item.Password != "" {
			message = strings.ReplaceAll(message, item.Password, "[REDACTED]")
		}
	}
	return message
}

// generateOutbounds 生成所有 outbounds 和 endpoints。WireGuard 在 sing-box 1.13 起是 endpoint，
// 不再是 outbound，但 endpoint tag 与 outbound 共享引用命名空间。
func (s *ConfigGeneratorService) generateOutbounds(requireUsableProxy ...bool) ([]interface{}, []interface{}, error) {
	outbounds := []interface{}{}
	endpoints := []interface{}{}
	strictProxy := len(requireUsableProxy) > 0 && requireUsableProxy[0]
	connectivitySettings, err := s.store.GetConnectivitySettings()
	if err != nil {
		return nil, nil, fmt.Errorf("Failed to read connectivity speedset: %w", err)
	}

	// 1. 添加基础 direct 出站。sing-box 1.13 已移除 dns/block 特殊 outbound，DNS/拦截必须通过 route action 处理。
	directOutbound := map[string]interface{}{
		"type": "direct",
		"tag":  "direct",
	}
	outbounds = append(outbounds, directOutbound)

	// 2. 获取所有启用的代理集合
	collections, err := s.routeCollections()
	if err != nil {
		return nil, nil, err
	}
	routeRules, err := s.routeRules()
	if err != nil {
		return nil, nil, err
	}
	collections, err = effectiveRouteStrategyCollections(collections, routeRules, s.proxyMode() == "rule")
	if err != nil {
		return nil, nil, err
	}

	// 3. 获取节点组匹配的节点 UID。sing-box group 不支持 Ackwrap 的筛选字段，必须在生成配置前完成匹配。
	nodeGroups, err := s.store.ListNodeGroups()
	if err != nil {
		return nil, nil, err
	}
	groupNodeUIDs := make(map[int64][]string)
	validGroupTags := make(map[string]bool)
	for _, group := range nodeGroups {
		if !group.Enabled {
			continue
		}
		if !isSupportedGroupType(group.Type) {
			return nil, nil, fmt.Errorf("Node Groups %s  Use sing-box unsupported type %s", group.Name, group.Type)
		}

		var matchedNodes []model.Node
		if group.NodeUIDs != "" && group.NodeUIDs != "[]" && group.NodeUIDs != "null" {
			matchedNodes, err = s.store.PreviewNodeGroupManualMatches(group.NodeUIDs)
		} else {
			matchedNodes, err = s.store.PreviewNodeGroupMatches(group.FilterProtocols, group.FilterSubscriptions, group.FilterInclude, group.FilterExclude)
		}
		if err != nil {
			logging.Info("config_generator.outbound", "Node Groups %s  Match node failed: %v", group.Name, err)
			continue
		}

		uids := make([]string, 0, len(matchedNodes))
		for _, node := range matchedNodes {
			uids = append(uids, node.UID)
		}
		if len(uids) == 0 {
			logging.Info("config_generator.outbound", "Node Groups %s No available nodes match, skip generation", group.Name)
			continue
		}

		groupNodeUIDs[group.ID] = uids
	}

	// 4. 获取所有集合和节点组中使用的节点 UID
	usedNodeUIDs := make(map[string]bool)
	for _, col := range collections {
		if !col.Enabled {
			continue
		}
		if !isSupportedGroupType(col.Type) {
			return nil, nil, fmt.Errorf("Proxy Groups %s  Use sing-box unsupported type %s, change to selator or urltest", col.Name, col.Type)
		}
		for _, uid := range col.NodeUIDs {
			usedNodeUIDs[uid] = true
		}
	}
	for _, uids := range groupNodeUIDs {
		for _, uid := range uids {
			usedNodeUIDs[uid] = true
		}
	}
	nodes, err := s.store.ListEnabledNodes()
	if err != nil {
		return nil, nil, err
	}
	// 核心出口检测 API 需要按 tag 直接取得任一启用节点。
	for _, node := range nodes {
		usedNodeUIDs[node.UID] = true
	}
	// 5. 为所有启用节点生成 outbound，供策略组和核心出口检测 API 复用。
	nodeTags := buildNodeOutboundTags(nodes)
	generatedNodeTags := make(map[string]string, len(nodeTags))

	for _, node := range nodes {
		// 只生成集合中使用的节点
		if !usedNodeUIDs[node.UID] {
			continue
		}

		if node.Type == "wireguard" {
			endpoint, err := s.generateWireGuardEndpoint(&node, nodeTags[node.UID], nil)
			if err != nil {
				logging.Error("config_generator.endpoint", "WireGuard Node %s  Generate failed: %v", node.Name, err)
				return nil, nil, fmt.Errorf("WireGuard Node %s  Generate failed: %w", node.Name, err)
			}
			endpoints = append(endpoints, endpoint)
			generatedNodeTags[node.UID] = nodeTags[node.UID]
			continue
		}
		nodeOutbound, err := s.generateNodeOutbound(&node, nodeTags[node.UID], nil)
		if err != nil {
			if node.Type == "hysteria" || node.Type == "hysteria2" {
				logging.Error("config_generator.outbound", "Nodes %s  Generate failed: %v", node.Name, err)
				return nil, nil, fmt.Errorf("Nodes %s  Generate failed: %w", node.Name, err)
			}
			logging.Info("config_generator.outbound", "Nodes %s  Generate failed: %v", node.Name, err)
			continue
		}
		outbounds = append(outbounds, nodeOutbound)
		generatedNodeTags[node.UID] = nodeTags[node.UID]
	}
	outbounds, err = applySubscriptionNodeChains(nodes, generatedNodeTags, outbounds, endpoints)
	if err != nil {
		return nil, nil, err
	}
	// 6. 生成节点组 outbound
	for _, group := range nodeGroups {
		uids := groupNodeUIDs[group.ID]
		if len(uids) == 0 {
			continue
		}
		groupOutbounds := nodeUIDsToOutboundTags(uids, generatedNodeTags)
		if len(groupOutbounds) == 0 {
			logging.Info("config_generator.outbound", "Node Groups %s Not available outside tag, skip generation", group.Name)
			continue
		}

		outbound := map[string]interface{}{
			"tag":       group.Name,
			"type":      group.Type,
			"outbounds": groupOutbounds,
		}

		// urltest 特有字段
		if group.Type == "urltest" {
			outbound["url"] = connectivitySettings.TestURL
			outbound["interval"] = fmt.Sprintf("%ds", connectivitySettings.IntervalSeconds)
			outbound["tolerance"] = group.Tolerance
		}

		outbounds = append(outbounds, outbound)
		validGroupTags[group.Name] = true
	}

	// 7. 为每个集合生成 outbound（放在节点和节点组后面，这样集合可以引用它们）
	collectionTags := make([]string, 0)
	hasProxyCollection := false
	for _, col := range collections {
		if !col.Enabled {
			continue
		}

		effectiveCollection := *col
		effectiveCollection.TestURL = connectivitySettings.TestURL
		effectiveCollection.TestInterval = connectivitySettings.IntervalSeconds
		if IsSystemProxyCollectionName(effectiveCollection.Name) {
			effectiveCollection.Type = "selector"
		}
		outbound, err := s.generateCollectionOutbound(&effectiveCollection, validGroupTags, generatedNodeTags, groupNodeUIDs)
		if err != nil {
			if col.Name != "proxy" {
				return nil, nil, fmt.Errorf("Proxy Groups %s  Generate failed: %w", col.Name, err)
			}
			if strictProxy {
				return nil, nil, fmt.Errorf("The DNS configuration or routing policy requires a proxy path, but this policy group has no available proxy node: %w", err)
			}
			logging.Info("config_generator.outbound", "Proxy policy group has no no nodes available, downgraded to direct: %v", err)
			outbound = map[string]interface{}{
				"tag":       "proxy",
				"type":      "selector",
				"outbounds": []string{"direct"},
			}
		}

		if col.Name == "proxy" {
			hasProxyCollection = true
		} else if col.Name != SystemGlobalDirectRouteRuleName {
			if len(collectionBuiltinOutboundTags(col)) > 0 {
				// proxy also carries remote DNS. Do not let a business selector's
				// manual DIRECT choice change DNS or global proxy traffic to direct.
				for _, tag := range outboundMemberTags(outbound["outbounds"]) {
					if tag != "direct" {
						collectionTags = appendUniqueStrings(collectionTags, tag)
					}
				}
			} else {
				collectionTags = appendUniqueStrings(collectionTags, col.Name)
			}
		}
		outbounds = append(outbounds, outbound)
	}
	if hasProxyCollection && strictProxy && !hasUsableNonDirectOutboundPath(outbounds, endpoints, []string{"proxy"}) {
		return nil, nil, fmt.Errorf("The DNS configuration or routing policy requires a proxy path, but this policy group has no non-direct proxy path")
	}

	// 8. 规则管理中的“策略”动作固定引用 proxy。若用户没有显式创建 proxy 策略组，自动生成一个代理入口承接已启用策略组。
	if !hasProxyCollection {
		// Before a user creates policy groups, the system direct rule is
		// the only collection. Build a proxy-only selector in node order.
		if strictProxy && (len(collections) == 0 || (len(collections) == 1 && collections[0].Name == SystemGlobalDirectRouteRuleName)) {
			for _, node := range nodes {
				if tag := generatedNodeTags[node.UID]; tag != "" {
					collectionTags = append(collectionTags, tag)
				}
			}
			if len(collectionTags) == 0 {
				return nil, nil, fmt.Errorf("The DNS configuration or routing policy requires a proxy path: %w", ErrNoEnabledNodes)
			}
		}
		if strictProxy && !hasUsableNonDirectOutboundPath(outbounds, endpoints, collectionTags) {
			return nil, nil, fmt.Errorf("The DNS configuration or routing policy requires a proxy path, but no proxy policy group is available")
		}
		if len(collectionTags) == 0 {
			collectionTags = []string{"direct"}
		}
		outbounds = append(outbounds, map[string]interface{}{
			"tag":       "proxy",
			"type":      "selector",
			"outbounds": collectionTags,
		})
	}
	if s.proxyMode() == "rule" {
		outbounds, err = s.appendDirectStrategyOutbounds(outbounds, endpoints)
		if err != nil {
			return nil, nil, err
		}
	}

	return outbounds, endpoints, nil
}

func effectiveRouteStrategyCollections(collections []*model.ProxyCollectionWithNodes, rules []model.RouteRule, failOnMissingProxy bool) ([]*model.ProxyCollectionWithNodes, error) {
	rulesByID := make(map[int64]model.RouteRule, len(rules))
	for _, rule := range rules {
		rulesByID[rule.ID] = rule
	}

	effective := make([]*model.ProxyCollectionWithNodes, 0, len(collections))
	boundProxyRules := make(map[int64]bool)
	for _, collection := range collections {
		if !collection.Enabled {
			continue
		}
		name := strings.TrimSpace(collection.Name)
		if collection.RouteRuleID > 0 {
			rule, ok := rulesByID[collection.RouteRuleID]
			if ok && rule.Enabled && name == SystemGlobalDirectRouteRuleName && rule.SystemKey == SystemRuleGlobalDirectKey {
				effective = append(effective, collection)
				continue
			}
			if ok && rule.Enabled && !rule.IsSystem && rule.Outbound == "proxy" && strings.TrimSpace(rule.Name) == name {
				effective = append(effective, collection)
				boundProxyRules[rule.ID] = true
				continue
			}
		}
		logging.Info("config_generator.outbound", "Proxy Groups %s  Unstandardised binding to enable proxy rules, save data but skip generation", collection.Name)
	}

	if failOnMissingProxy {
		for _, rule := range rules {
			if rule.Enabled && !rule.IsSystem && rule.Outbound == "proxy" && !boundProxyRules[rule.ID] {
				return nil, fmt.Errorf("Proxy rules %q  Enabled, but not tied to a valid policy group, complete the policy group configuration or disable the rule", rule.Name)
			}
		}
	}
	return effective, nil
}

func (s *ConfigGeneratorService) appendDirectStrategyOutbounds(outbounds, endpoints []interface{}) ([]interface{}, error) {
	tags := make(map[string]bool, len(outbounds)+len(endpoints))
	for _, entry := range append(append([]interface{}{}, outbounds...), endpoints...) {
		item, ok := entry.(map[string]interface{})
		if !ok {
			continue
		}
		if tag, _ := item["tag"].(string); tag != "" {
			tags[tag] = true
		}
	}
	rules, err := s.routeRules()
	if err != nil {
		return nil, err
	}
	for _, rule := range rules {
		if !rule.Enabled || rule.Outbound != "direct" || rule.RuleType == "fallback" || rule.IsSystem {
			continue
		}
		tag := strings.TrimSpace(rule.Name)
		if tags[tag] {
			return nil, fmt.Errorf("Straight-link strategy %q The exit tag conflicted with the existing terminal.", tag)
		}
		tags[tag] = true
		outbounds = append(outbounds, map[string]interface{}{
			"tag":       tag,
			"type":      "selector",
			"outbounds": []string{"direct"},
		})
	}
	return outbounds, nil
}

func (s *ConfigGeneratorService) dnsRequiresUsableProxy(defaultOutbound string) (bool, error) {
	required, err := s.dnsNeedsProxyFinal(defaultOutbound)
	if err != nil {
		return false, err
	}
	if required {
		return true, nil
	}

	settings, err := s.effectiveDNSGlobalSettings()
	if err != nil || settings == nil || !settings.Enabled {
		return false, err
	}
	servers, err := s.store.ListDNSServers()
	if err != nil {
		return false, err
	}
	for _, server := range servers {
		if server.Enabled && server.Detour == "proxy" {
			return true, nil
		}
	}
	return false, nil
}

func (s *ConfigGeneratorService) dnsNeedsProxyFinal(_ string) (bool, error) {
	switch s.proxyMode() {
	case "global":
		return true, nil
	case "direct":
		return false, nil
	case "rule":
		rules, err := s.routeRules()
		if err != nil {
			return false, fmt.Errorf("Could not read the routing rules associated with DNS leak protection: %w", err)
		}
		overrides, err := s.routeRuleOutboundOverrides()
		if err != nil {
			return false, err
		}
		for _, rule := range rules {
			if !rule.Enabled || rule.Outbound == "block" || rule.Outbound == "reject" || rule.Outbound == "bypass" {
				continue
			}
			outbound := rule.Outbound
			if override, exists := overrides[rule.ID]; exists && rule.Outbound == "proxy" {
				outbound = override
			}
			if outbound != "" && outbound != "direct" {
				return true, nil
			}
		}
	}
	return false, nil
}

func hasUsableNonDirectOutboundPath(outbounds, endpoints []interface{}, rootTags []string) bool {
	byTag := make(map[string]map[string]interface{}, len(outbounds)+len(endpoints))
	all := append(append([]interface{}{}, outbounds...), endpoints...)
	for _, item := range all {
		outbound, ok := item.(map[string]interface{})
		if !ok {
			continue
		}
		if tag, _ := outbound["tag"].(string); tag != "" {
			byTag[tag] = outbound
		}
	}
	visiting := make(map[string]bool)
	var hasPath func(string) bool
	hasPath = func(tag string) bool {
		if tag == "" || tag == "direct" || tag == "block" || tag == "reject" || visiting[tag] {
			return false
		}
		outbound, exists := byTag[tag]
		if !exists {
			return false
		}
		outboundType, _ := outbound["type"].(string)
		if outboundType == "direct" || outboundType == "block" || outboundType == "reject" {
			return false
		}
		members := outboundMemberTags(outbound["outbounds"])
		if len(members) == 0 {
			if outboundType == "selector" || outboundType == "urltest" {
				return false
			}
			return true
		}
		visiting[tag] = true
		defer delete(visiting, tag)
		for _, member := range members {
			if hasPath(member) {
				return true
			}
		}
		return false
	}
	for _, tag := range rootTags {
		if hasPath(tag) {
			return true
		}
	}
	return false
}

// validateDNSDetourPaths rejects DNS resolvers whose effective detour can only reach direct.
// DNS strategy clones and manually configured resolver detours are both present in dns.servers.
func validateDNSDetourPaths(dns map[string]interface{}, outbounds, endpoints []interface{}) error {
	servers, ok := dns["servers"].([]map[string]interface{})
	if !ok {
		return fmt.Errorf("Invalid DNS server format")
	}
	for _, server := range servers {
		detourValue, exists := server["detour"]
		if !exists {
			continue
		}
		detour, ok := detourValue.(string)
		tag, _ := server["tag"].(string)
		if tag == "" {
			tag = "<unknown>"
		}
		if !ok || detour == "" || detour != strings.TrimSpace(detour) {
			return fmt.Errorf("DNS Server %s  Invalid detour", tag)
		}
		switch detour {
		case "direct":
			continue
		case "block", "reject":
			return fmt.Errorf("DNS Server %s The detour %s  Invalid", tag, detour)
		}
		if !hasUsableNonDirectOutboundPath(outbounds, endpoints, []string{detour}) {
			return fmt.Errorf("DNS server %s detour %s has no non-direct proxy path", tag, detour)
		}
		if hasDirectOutboundPath(outbounds, endpoints, detour) {
			return fmt.Errorf("DNS server %s detour %s includes a direct option. Choose a proxy-only outbound", tag, detour)
		}
	}
	return nil
}

func hasDirectOutboundPath(outbounds, endpoints []interface{}, rootTag string) bool {
	byTag := make(map[string]map[string]interface{}, len(outbounds)+len(endpoints))
	for _, raw := range append(append([]interface{}{}, outbounds...), endpoints...) {
		if item, ok := raw.(map[string]interface{}); ok {
			if tag, ok := item["tag"].(string); ok {
				byTag[tag] = item
			}
		}
	}
	visited := make(map[string]bool)
	var reachesDirect func(string) bool
	reachesDirect = func(tag string) bool {
		if tag == "direct" {
			return true
		}
		if visited[tag] {
			return false
		}
		visited[tag] = true
		item := byTag[tag]
		if item["type"] == "direct" {
			return true
		}
		for _, member := range outboundMemberTags(item["outbounds"]) {
			if reachesDirect(member) {
				return true
			}
		}
		return false
	}
	return reachesDirect(rootTag)
}

func outboundMemberTags(value interface{}) []string {
	switch members := value.(type) {
	case []string:
		return members
	case []interface{}:
		result := make([]string, 0, len(members))
		for _, member := range members {
			if tag, ok := member.(string); ok && tag != "" {
				result = append(result, tag)
			}
		}
		return result
	default:
		return nil
	}
}

// generateCollectionOutbound 为代理集合生成 outbound
func (s *ConfigGeneratorService) generateCollectionOutbound(col *model.ProxyCollectionWithNodes, validGroupTags map[string]bool, nodeTags map[string]string, groupNodeUIDs map[int64][]string) (map[string]interface{}, error) {
	builtins := collectionBuiltinOutboundTags(col)
	if col.Type == "urltest" && len(builtins) > 0 {
		return nil, fmt.Errorf("Global Direct supports manual selection only and cannot be used for automatic latency testing")
	}
	outbound := map[string]interface{}{
		"type": col.Type,
		"tag":  col.Name,
	}

	// 判断是引用节点组还是手动选节点
	if isCollectionGroupSource(col.SourceType) && len(col.ReferencedGroups) > 0 {
		// 引用节点组模式。node_uids 兼容存放 direct 这类真实内置出站 tag。
		referencedTags := []string{}
		seen := make(map[string]bool)
		appendUnique := func(tags ...string) {
			for _, tag := range tags {
				if tag == "" || seen[tag] {
					continue
				}
				seen[tag] = true
				referencedTags = append(referencedTags, tag)
			}
		}
		for _, group := range col.ReferencedGroups {
			if !validGroupTags[group.Name] {
				logging.Info("config_generator.outbound", "Proxy Groups %s  Skip empty node group references: %s", col.Name, group.Name)
				continue
			}
			appendUnique(group.Name)
			if col.SourceType == proxyCollectionSourceNodeGroupsAndNodes {
				appendUnique(nodeUIDsToOutboundTags(groupNodeUIDs[group.ID], nodeTags)...)
			}
		}
		if len(referencedTags) == 0 {
			return nil, fmt.Errorf("No node group references available for the policy group")
		}
		// Keep DIRECT last, and never use it to hide lost proxy members.
		appendUnique(builtins...)
		outbound["outbounds"] = referencedTags
	} else {
		// 手动选节点模式（兼容旧数据）
		if len(col.NodeUIDs) == 0 {
			return nil, fmt.Errorf("No nodes available for the policy group")
		}
		outboundTags := nodeUIDsToOutboundTags(col.NodeUIDs, nodeTags)
		if len(outboundTags) == 0 {
			for _, uid := range col.NodeUIDs {
				if uid != "direct" {
					return nil, fmt.Errorf("The policy group has no available nodes outbound, refusing to return automatically to the global direct connection")
				}
			}
		}
		outboundTags = append(outboundTags, builtins...)
		if len(outboundTags) == 0 {
			return nil, fmt.Errorf("No node available for the policy group outside the base")
		}
		outbound["outbounds"] = outboundTags
	}

	// urltest 需要测试配置
	if col.Type == "urltest" {
		outbound["url"] = col.TestURL
		outbound["interval"] = fmt.Sprintf("%ds", col.TestInterval)

		outbound["tolerance"] = col.Tolerance
	}

	return outbound, nil
}

func builtinOutboundTags(values []string) []string {
	tags := make([]string, 0, len(values))
	seen := map[string]bool{}
	for _, value := range values {
		switch value {
		case "direct":
			if seen[value] {
				continue
			}
			seen[value] = true
			tags = append(tags, value)
		}
	}
	return tags
}

func collectionBuiltinOutboundTags(col *model.ProxyCollectionWithNodes) []string {
	defaults := []string{}
	switch col.Name {
	case "全球直连":
		defaults = []string{"direct"}
	}

	seen := make(map[string]bool)
	tags := make([]string, 0, len(defaults)+len(col.NodeUIDs))
	for _, tag := range defaults {
		seen[tag] = true
		tags = append(tags, tag)
	}
	for _, tag := range builtinOutboundTags(col.NodeUIDs) {
		if seen[tag] {
			continue
		}
		seen[tag] = true
		tags = append(tags, tag)
	}
	return tags
}

// generateNodeOutbound 为节点生成 outbound
func (s *ConfigGeneratorService) generateNodeOutbound(node *model.Node, tag string, domainResolver map[string]interface{}) (map[string]interface{}, error) {
	// 过滤 sing-box 不支持的协议
	if isUnsupportedNodeType(node.Type) {
		return nil, fmt.Errorf("unsupported protocol: %s", node.Type)
	}

	// 解析节点的 raw_json
	var nodeData map[string]interface{}
	if err := json.Unmarshal([]byte(node.RawJSON), &nodeData); err != nil {
		return nil, fmt.Errorf("Could not parse node JSON: %w", err)
	}
	delete(nodeData, model.NodeChainMetadataKey)

	// 使用可读且稳定的 tag，便于在生成配置和 Clash API 中识别节点。
	nodeData["tag"] = tag

	// 移除可能存在的非 sing-box 字段
	delete(nodeData, "name")
	mapMihomoUDPFlagToSingboxNetwork(nodeData)
	if err := mapTLSFingerprintFields(nodeData); err != nil {
		return nil, err
	}
	ensureRequiredOutboundTLS(nodeData, node.Type)
	if err := normalizeLegacyOutboundFields(nodeData, node.Type); err != nil {
		return nil, err
	}
	applyDomainResolverBinding(nodeData, domainResolver)

	return nodeData, nil
}

func (s *ConfigGeneratorService) generateWireGuardEndpoint(node *model.Node, tag string, domainResolver map[string]interface{}) (map[string]interface{}, error) {
	var nodeData map[string]interface{}
	if err := json.Unmarshal([]byte(node.RawJSON), &nodeData); err != nil {
		return nil, fmt.Errorf("Could not parse WireGuard node JSON: %w", err)
	}
	delete(nodeData, model.NodeChainMetadataKey)
	if _, exists := nodeData["on_demand"]; exists {
		version := s.coreVersion()
		if version != "" && !singboxSupportsDevelopmentOptions(version) {
			if _, err := removeInactiveCoreOption(nodeData, "on_demand", "WireGuard endpoint", version, false); err != nil {
				return nil, err
			}
		}
	}
	address := stringListValue(firstExistingValue(nodeData, "address", "local_address", "local-address"))
	if len(address) == 0 {
		return nil, fmt.Errorf("Missing WireGuard address")
	}
	privateKey := firstStringValue(nodeData, "private_key", "private-key")
	publicKey := firstStringValue(nodeData, "peer_public_key", "public_key", "public-key")
	if privateKey == "" {
		return nil, fmt.Errorf("Missing WireGuard Private_key")
	}
	if _, hasPeers := nodeData["peers"]; !hasPeers && publicKey == "" {
		return nil, fmt.Errorf("Missing WireGuard public_key")
	}
	server := firstStringValue(nodeData, "server")
	serverPort := intValue(firstExistingValue(nodeData, "server_port", "port"))
	if rawPeers, hasPeers := nodeData["peers"]; hasPeers {
		peers, err := normalizeWireGuardEndpointPeers(rawPeers)
		if err != nil {
			return nil, err
		}
		if server == "" {
			endpoint := make(map[string]interface{}, len(nodeData)+1)
			for key, value := range nodeData {
				endpoint[key] = value
			}
			endpoint["type"] = "wireguard"
			endpoint["tag"] = tag
			endpoint["peers"] = peers
			applyDomainResolverBinding(endpoint, domainResolver)
			return endpoint, nil
		}
		endpoint := map[string]interface{}{
			"type":        "wireguard",
			"tag":         tag,
			"address":     address,
			"private_key": privateKey,
			"peers":       peers,
		}
		copyWireGuardEndpointOptions(endpoint, nodeData)
		applyDomainResolverBinding(endpoint, domainResolver)
		return endpoint, nil
	}
	if server == "" || serverPort < 1 || serverPort > 65535 {
		return nil, fmt.Errorf("Missing WireGuard person address or port")
	}
	peer := map[string]interface{}{
		"address":     server,
		"port":        serverPort,
		"public_key":  publicKey,
		"allowed_ips": []string{"0.0.0.0/0", "::/0"},
	}
	if allowedIPs := stringListValue(firstExistingValue(nodeData, "allowed_ips", "allowed-ips")); len(allowedIPs) > 0 {
		peer["allowed_ips"] = allowedIPs
	}
	if psk := firstStringValue(nodeData, "pre_shared_key", "pre-shared-key", "preshared-key"); psk != "" {
		peer["pre_shared_key"] = psk
	}
	if reserved, ok := firstExistingValue(nodeData, "reserved").([]interface{}); ok && len(reserved) > 0 {
		peer["reserved"] = reserved
	} else if reservedInts := intListValue(firstExistingValue(nodeData, "reserved")); len(reservedInts) > 0 {
		peer["reserved"] = reservedInts
	}
	if keepalive := intValue(firstExistingValue(nodeData, "persistent_keepalive_interval", "persistent-keepalive", "persistent_keepalive")); keepalive > 0 {
		peer["persistent_keepalive_interval"] = keepalive
	}
	endpoint := map[string]interface{}{
		"type":        "wireguard",
		"tag":         tag,
		"address":     address,
		"private_key": privateKey,
		"peers":       []interface{}{peer},
	}
	copyWireGuardEndpointOptions(endpoint, nodeData)
	applyDomainResolverBinding(endpoint, domainResolver)
	return endpoint, nil
}

func normalizeWireGuardEndpointPeers(raw interface{}) ([]interface{}, error) {
	values, ok := raw.([]interface{})
	if !ok || len(values) == 0 {
		return nil, fmt.Errorf("WireGuard Piers cannot be empty.")
	}
	peers := make([]interface{}, 0, len(values))
	hasDialablePeer := false
	for index, value := range values {
		peer, ok := value.(map[string]interface{})
		if !ok {
			return nil, fmt.Errorf("WireGuard peer %d  Format Invalid", index+1)
		}
		normalized := make(map[string]interface{}, len(peer))
		for key, peerValue := range peer {
			normalized[key] = peerValue
		}
		address := firstStringValue(peer, "address", "server")
		port := intValue(firstExistingValue(peer, "port", "server_port"))
		publicKey := firstStringValue(peer, "public_key", "public-key")
		if publicKey == "" {
			return nil, fmt.Errorf("WireGuard peer %d  Missing public_key", index+1)
		}
		if (address == "") != (port == 0) || port < 0 || port > 65535 {
			return nil, fmt.Errorf("WireGuard peer %d  Invalid letter or port", index+1)
		}
		if address != "" {
			normalized["address"] = address
			normalized["port"] = port
			hasDialablePeer = true
		}
		normalized["public_key"] = publicKey
		delete(normalized, "server")
		delete(normalized, "server_port")
		delete(normalized, "public-key")
		peers = append(peers, normalized)
	}
	if !hasDialablePeer {
		return nil, fmt.Errorf("WireGuard endpoint no connectable Peer")
	}
	return peers, nil
}

func copyWireGuardEndpointOptions(endpoint, source map[string]interface{}) {
	for _, key := range []string{"system", "mtu", "listen_port", "udp_timeout", "udp_mapping", "udp_filtering", "udp_nat_max", "workers", "on_demand", "detour", "domain_resolver", "bind_interface", "routing_mark", "reuse_addr", "netns"} {
		if value, exists := source[key]; exists {
			endpoint[key] = value
		}
	}
	if _, exists := endpoint["system"]; !exists {
		if value, legacyExists := source["system_interface"]; legacyExists {
			endpoint["system"] = configBoolValue(value)
		}
	}
	if interfaceName := firstStringValue(source, "interface_name", "interface-name"); interfaceName != "" {
		endpoint["name"] = interfaceName
	}
}

func firstExistingValue(data map[string]interface{}, keys ...string) interface{} {
	for _, key := range keys {
		if value, ok := data[key]; ok {
			return value
		}
	}
	return nil
}

func firstStringValue(data map[string]interface{}, keys ...string) string {
	for _, key := range keys {
		if value := configStringValue(data[key]); value != "" {
			return value
		}
	}
	return ""
}

func configStringValue(value interface{}) string {
	switch v := value.(type) {
	case string:
		return strings.TrimSpace(v)
	case float64:
		return fmt.Sprintf("%g", v)
	case int:
		return fmt.Sprintf("%d", v)
	default:
		return ""
	}
}

func stringListValue(value interface{}) []string {
	switch v := value.(type) {
	case []string:
		return v
	case []interface{}:
		items := make([]string, 0, len(v))
		for _, item := range v {
			if str := configStringValue(item); str != "" {
				items = append(items, str)
			}
		}
		return items
	case string:
		parts := strings.Split(v, ",")
		items := make([]string, 0, len(parts))
		for _, part := range parts {
			if part = strings.TrimSpace(part); part != "" {
				items = append(items, part)
			}
		}
		return items
	default:
		return nil
	}
}

func intListValue(value interface{}) []int {
	switch v := value.(type) {
	case []int:
		return v
	case []interface{}:
		items := make([]int, 0, len(v))
		for _, item := range v {
			if i := intValue(item); i >= 0 {
				items = append(items, i)
			}
		}
		return items
	default:
		return nil
	}
}

func intValue(value interface{}) int {
	switch v := value.(type) {
	case int:
		return v
	case int64:
		return int(v)
	case float64:
		return int(v)
	case string:
		parsed, _ := strconv.Atoi(strings.TrimSpace(v))
		return parsed
	default:
		return 0
	}
}

func mapTLSFingerprintFields(nodeData map[string]interface{}) error {
	tlsMap, ok := nodeData["tls"].(map[string]interface{})
	if !ok {
		return nil
	}
	if insecure, exists := nodeData["skip-cert-verify"]; exists {
		tlsMap["insecure"] = configBoolValue(insecure)
		delete(nodeData, "skip-cert-verify")
	}
	if alpn, exists := nodeData["alpn"]; exists {
		tlsMap["alpn"] = alpn
		delete(nodeData, "alpn")
	}
	if legacyPins, exists := tlsMap["certificate_public_key_sha256"]; exists {
		if normalizedPins, ok := normalizeSHA256HexValues(legacyPins); ok {
			if err := mergeCertificateSHA256Pins(tlsMap, normalizedPins); err != nil {
				return err
			}
			delete(tlsMap, "certificate_public_key_sha256")
		}
	}
	utlsMap, ok := tlsMap["utls"].(map[string]interface{})
	if !ok {
		return nil
	}
	fingerprint, _ := utlsMap["fingerprint"].(string)
	if fingerprint == "" || isSingboxUTLSFingerprint(fingerprint) {
		return nil
	}
	normalizedFingerprint, ok := normalizeSHA256HexString(fingerprint)
	if !ok {
		return fmt.Errorf("Could not recognize old node TLS fingerprint")
	}
	if err := mergeCertificateSHA256Pins(tlsMap, []string{normalizedFingerprint}); err != nil {
		return err
	}
	delete(utlsMap, "fingerprint")
	if len(utlsMap) == 1 && configBoolValue(utlsMap["enabled"]) {
		delete(tlsMap, "utls")
	}
	return nil
}

func ensureRequiredOutboundTLS(nodeData map[string]interface{}, outboundType string) {
	outboundType = strings.ToLower(strings.TrimSpace(outboundType))
	switch outboundType {
	case "anytls", "hysteria", "hysteria2", "naive", "shadowtls", "trojan", "tuic":
	default:
		return
	}
	tlsOptions, ok := nodeData["tls"].(map[string]interface{})
	if !ok {
		tlsOptions = map[string]interface{}{}
		nodeData["tls"] = tlsOptions
	}
	tlsOptions["enabled"] = true
}

func normalizeLegacyOutboundFields(nodeData map[string]interface{}, outboundType string) error {
	outboundType = strings.ToLower(strings.TrimSpace(outboundType))
	if err := normalizeLegacyRealityOptions(nodeData); err != nil {
		return err
	}
	if err := normalizeLegacyV2RayTransport(nodeData, outboundType); err != nil {
		return err
	}
	if cipher, exists := nodeData["cipher"]; exists {
		switch outboundType {
		case "vmess":
			if _, hasSecurity := nodeData["security"]; !hasSecurity {
				nodeData["security"] = cipher
			}
		case "shadowsocks":
			if _, hasMethod := nodeData["method"]; !hasMethod {
				nodeData["method"] = cipher
			}
		case "ssr":
			if _, hasMethod := nodeData["method"]; !hasMethod {
				nodeData["method"] = cipher
			}
		}
		if outboundType != "ssh" {
			delete(nodeData, "cipher")
		}
	}
	if outboundType == "hysteria" || outboundType == "hysteria2" {
		if ports, err := parser.NormalizeHysteriaPortRanges(nodeData["server_ports"]); err != nil {
			return fmt.Errorf("%s has invalid server_ports: %w", outboundType, err)
		} else if ports != nil {
			nodeData["server_ports"] = ports
		}
	}
	switch outboundType {
	case "hysteria":
		// Older Clash imports may contain both password and auth_str. Only the
		// native auth fields are valid for Hysteria v1; preserve their precedence.
		if firstStringValue(nodeData, "auth_str", "auth") == "" {
			if password := firstStringValue(nodeData, "password"); password != "" {
				nodeData["auth_str"] = password
			}
		}
		delete(nodeData, "password")
		moveConfigField(nodeData, "obfs-param", "obfs")
		moveConfigField(nodeData, "obfs_param", "obfs")
		moveConfigField(nodeData, "receive-window", "recv_window")
		moveConfigField(nodeData, "receive_window", "recv_window")
		moveConfigField(nodeData, "receive-window-conn", "recv_window_conn")
		moveConfigField(nodeData, "receive_window_conn", "recv_window_conn")
		moveConfigField(nodeData, "disable-mtu-discovery", "disable_mtu_discovery")
		for _, key := range []string{"recv_window", "recv_window_conn"} {
			if value := intValue(nodeData[key]); value > 0 {
				nodeData[key] = value
			}
		}
	case "tuic":
		moveConfigField(nodeData, "udp-relay-mode", "udp_relay_mode")
		moveConfigField(nodeData, "reduce-rtt", "zero_rtt_handshake")
		moveConfigField(nodeData, "reduce_rtt", "zero_rtt_handshake")
		moveConfigField(nodeData, "zero-rtt-handshake", "zero_rtt_handshake")
		if token := firstStringValue(nodeData, "token"); token != "" {
			delete(nodeData, "token")
			if firstStringValue(nodeData, "uuid") == "" || firstStringValue(nodeData, "password") == "" {
				return fmt.Errorf("The old TUIC token authentication is not supported by the current sing-box version")
			}
		}
	case "shadowsocks":
		moveConfigField(nodeData, "plugin-opts", "plugin_opts")
		if err := normalizeLegacyShadowsocksPlugin(nodeData); err != nil {
			return err
		}
	case "socks":
		if tlsEnabledValue(nodeData["tls"]) {
			return fmt.Errorf("Current sing-box version does not support SOCKS-enclosed node for TLS")
		}
	}
	if outboundType == "ssr" {
		nodeData["type"] = "shadowsocksr"
		moveConfigField(nodeData, "obfs-param", "obfs_param")
		moveConfigField(nodeData, "protocol-param", "protocol_param")
		delete(nodeData, "group")
		return nil
	}
	if outboundType != "vmess" {
		return nil
	}
	value, exists := nodeData["alter_id"]
	if !exists {
		return nil
	}
	delete(nodeData, "alter_id")
	switch typed := value.(type) {
	case nil:
		return nil
	case float64:
		if typed == 0 {
			return nil
		}
	case int:
		if typed == 0 {
			return nil
		}
	case int64:
		if typed == 0 {
			return nil
		}
	case string:
		if strings.TrimSpace(typed) == "" || strings.TrimSpace(typed) == "0" {
			return nil
		}
	}
	return fmt.Errorf("The old VMess alter_id node is not supported by the current sing-box version")
}

func normalizeLegacyV2RayTransport(nodeData map[string]interface{}, outboundType string) error {
	if outboundType != "vmess" && outboundType != "vless" && outboundType != "trojan" {
		return nil
	}
	network := strings.ToLower(firstStringValue(nodeData, "network"))
	legacyKeys := []string{"ws-opts", "grpc-opts", "h2-opts", "http-upgrade-opts", "xhttp-opts"}
	defer func() {
		for _, key := range legacyKeys {
			delete(nodeData, key)
		}
	}()
	if network == "" || network == "tcp" || network == "udp" {
		return nil
	}
	if _, exists := nodeData["transport"]; exists {
		delete(nodeData, "network")
		return nil
	}

	transport := map[string]interface{}{"type": network}
	switch network {
	case "ws":
		if options, ok := nodeData["ws-opts"].(map[string]interface{}); ok {
			if path := firstStringValue(options, "path"); path != "" {
				transport["path"] = path
			}
			if headers, ok := options["headers"].(map[string]interface{}); ok && len(headers) > 0 {
				transport["headers"] = headers
			}
			if maxEarlyData := intValue(options["max-early-data"]); maxEarlyData > 0 {
				transport["max_early_data"] = maxEarlyData
			}
			if headerName := firstStringValue(options, "early-data-header-name"); headerName != "" {
				transport["early_data_header_name"] = headerName
			}
		}
	case "grpc":
		if options, ok := nodeData["grpc-opts"].(map[string]interface{}); ok {
			if serviceName := firstStringValue(options, "grpc-service-name", "service-name", "service_name"); serviceName != "" {
				transport["service_name"] = serviceName
			}
		}
	case "http", "h2":
		transport["type"] = "http"
		if options, ok := nodeData["h2-opts"].(map[string]interface{}); ok {
			if path := firstStringValue(options, "path"); path != "" {
				transport["path"] = path
			}
			if host, exists := options["host"]; exists {
				transport["host"] = host
			}
		}
	case "httpupgrade":
		if options, ok := nodeData["http-upgrade-opts"].(map[string]interface{}); ok {
			for _, key := range []string{"host", "path", "headers"} {
				if value, exists := options[key]; exists {
					transport[key] = value
				}
			}
		}
	default:
		return fmt.Errorf("Old edition %s  Transport is not supported by the current sing-box version", network)
	}
	nodeData["transport"] = transport
	delete(nodeData, "network")
	return nil
}

func normalizeLegacyShadowsocksPlugin(nodeData map[string]interface{}) error {
	plugin := strings.ToLower(firstStringValue(nodeData, "plugin"))
	network := strings.ToLower(firstStringValue(nodeData, "network"))
	existingOptions, _ := nodeData["plugin_opts"].(string)
	pluginOptions, _ := nodeData["plugin_opts"].(map[string]interface{})
	if pluginOptions == nil {
		pluginOptions = map[string]interface{}{}
	}
	legacyTransport := network == "ws" || network == "websocket" || network == "quic"
	if plugin == "" && legacyTransport {
		plugin = "v2ray-plugin"
	}
	if plugin != "v2ray-plugin" && network != "" && network != "tcp" && network != "udp" {
		return fmt.Errorf("Shadowsocks network %q  Lack of compatible SIIP003 plugin", network)
	}
	if plugin != "v2ray-plugin" {
		if field := legacyShadowsocksTLSField(nodeData); field != "" {
			return fmt.Errorf("Shadowsocks TLS Fields %s V2ray-plugin is required to move", field)
		}
		normalizedPlugin, normalizedOptions, err := parser.NormalizeShadowsocksSIP003Plugin(plugin, nodeData["plugin_opts"])
		if err != nil {
			return err
		}
		if normalizedPlugin == "" {
			delete(nodeData, "plugin")
			delete(nodeData, "plugin_opts")
			return nil
		}
		nodeData["plugin"] = normalizedPlugin
		if normalizedOptions == "" {
			delete(nodeData, "plugin_opts")
		} else {
			nodeData["plugin_opts"] = normalizedOptions
		}
		return nil
	}
	if existingOptions != "" {
		if field := legacyShadowsocksTLSField(nodeData); field != "" {
			return fmt.Errorf("Old Shadowsocks TLS Fields %s  Could not securely merge with the existing v2ray-plugin option", field)
		}
		hasLegacyFields := legacyTransport || nodeData["ws-opts"] != nil ||
			firstStringValue(nodeData, "host", "path") != "" ||
			nodeData["skip-cert-verify"] != nil || nodeData["skip_cert_verify"] != nil || nodeData["insecure"] != nil
		if hasLegacyFields {
			return fmt.Errorf("The old Shadowslocks transport cannot be safely merged with the existing v2ray-plugin option")
		}
		normalizedPlugin, normalizedOptions, err := parser.NormalizeShadowsocksSIP003Plugin(plugin, existingOptions)
		if err != nil {
			return err
		}
		nodeData["plugin"] = normalizedPlugin
		if normalizedOptions == "" {
			delete(nodeData, "plugin_opts")
		} else {
			nodeData["plugin_opts"] = normalizedOptions
		}
		return nil
	}

	mode := ""
	if legacyTransport {
		if network == "quic" {
			mode = "quic"
		} else {
			mode = "websocket"
		}
		if configuredMode := firstStringValue(pluginOptions, "mode"); configuredMode != "" && configuredMode != mode {
			return fmt.Errorf("Shadowsocks network clash with v2ray-plugin mode")
		}
		pluginOptions["mode"] = mode
		delete(nodeData, "network")
	}

	wsHost := ""
	wsPath := ""
	if value, exists := nodeData["ws-opts"]; exists {
		options, ok := value.(map[string]interface{})
		if !ok || mode != "websocket" {
			return fmt.Errorf("Could not recognize old version of Shadowsocks ws-opts")
		}
		for key := range options {
			if key != "path" && key != "headers" {
				return fmt.Errorf("Shadowsocks ws-opts.%s  Unable to map v2ray-plugin", key)
			}
		}
		wsPath = firstStringValue(options, "path")
		if headersValue, exists := options["headers"]; exists {
			headers, ok := headersValue.(map[string]interface{})
			if !ok {
				return fmt.Errorf("Shadowsocks WebSocket heads")
			}
			for key := range headers {
				if !strings.EqualFold(key, "host") {
					return fmt.Errorf("Old version of Shadowsocks WebSocket header %s  Unable to map v2ray-plugin", key)
				}
			}
			wsHost = firstStringValue(headers, "Host", "host")
		}
		delete(nodeData, "ws-opts")
	}
	for _, key := range []string{"alpn", "fingerprint", "certificate-sha256", "certificate_sha256", "client-fingerprint", "client_fingerprint", "reality-opts"} {
		if value, exists := nodeData[key]; exists && value != nil {
			return fmt.Errorf("Shadowsocks TLS Fields %s  Unable to map v2ray-plugin", key)
		}
	}

	tlsEnabled := tlsEnabledValue(nodeData["tls"])
	tlsHost := ""
	if tlsValue, exists := nodeData["tls"]; exists {
		switch tlsOptions := tlsValue.(type) {
		case bool:
		case map[string]interface{}:
			for key, value := range tlsOptions {
				switch key {
				case "enabled":
				case "server_name":
					tlsHost = configStringValue(value)
				case "insecure":
					if configBoolValue(value) {
						return fmt.Errorf("v2ray-plugin does not support insure TLS, cannot move Shadowsocks node without damage")
					}
				default:
					return fmt.Errorf("Shadowsocks TLS Fields %s  Unable to map v2ray-plugin", key)
				}
			}
		default:
			return fmt.Errorf("Unable to recognize old Shadowslocks TLS configuration")
		}
	}
	for _, key := range []string{"skip-cert-verify", "skip_cert_verify", "insecure"} {
		if configBoolValue(nodeData[key]) {
			return fmt.Errorf("v2ray-plugin not supported %s, cannot move Shadowsocks node without damage", key)
		}
		delete(nodeData, key)
	}
	topHost := firstStringValue(nodeData, "host", "sni", "servername", "server_name")
	pluginHost := firstStringValue(pluginOptions, "host")
	for _, candidate := range []string{wsHost, tlsHost, topHost} {
		if candidate == "" {
			continue
		}
		if pluginHost != "" && !strings.EqualFold(pluginHost, candidate) {
			return fmt.Errorf("The Shadowsocks WebSocket Host and TLS SNI cannot both map to v2ray-plugin host")
		}
		pluginHost = candidate
	}
	if pluginHost != "" {
		pluginOptions["host"] = pluginHost
	}
	delete(nodeData, "host")
	delete(nodeData, "sni")
	delete(nodeData, "servername")
	delete(nodeData, "server_name")
	pluginPath := firstStringValue(pluginOptions, "path")
	topPath := firstStringValue(nodeData, "path")
	for _, candidate := range []string{wsPath, topPath} {
		if candidate == "" {
			continue
		}
		if pluginPath != "" && pluginPath != candidate {
			return fmt.Errorf("Shadowsocks WebSocket Path in conflict with v2ray-plugin path")
		}
		pluginPath = candidate
	}
	if pluginPath != "" {
		pluginOptions["path"] = pluginPath
	}
	delete(nodeData, "path")
	if tlsEnabled {
		pluginOptions["tls"] = true
	}
	delete(nodeData, "tls")
	if boolValue, exists := pluginOptions["skip-cert-verify"]; exists && configBoolValue(boolValue) {
		return fmt.Errorf("v2ray-plugin does not support sskip-cert-verify")
	}
	delete(pluginOptions, "skip-cert-verify")
	delete(pluginOptions, "skip_cert_verify")

	normalizedPlugin, normalizedOptions, err := parser.NormalizeShadowsocksSIP003Plugin(plugin, pluginOptions)
	if err != nil {
		return err
	}
	nodeData["plugin"] = normalizedPlugin
	if normalizedOptions == "" {
		delete(nodeData, "plugin_opts")
	} else {
		nodeData["plugin_opts"] = normalizedOptions
	}
	return nil
}

func legacyShadowsocksTLSField(nodeData map[string]interface{}) string {
	for _, key := range []string{
		"tls", "sni", "servername", "server_name", "alpn", "fingerprint", "certificate-sha256", "certificate_sha256",
		"client-fingerprint", "client_fingerprint", "skip-cert-verify", "skip_cert_verify", "insecure", "reality-opts",
	} {
		if value, exists := nodeData[key]; exists && value != nil {
			return key
		}
	}
	return ""
}

func tlsEnabledValue(value interface{}) bool {
	if tlsOptions, ok := value.(map[string]interface{}); ok {
		return configBoolValue(tlsOptions["enabled"])
	}
	return configBoolValue(value)
}

func normalizeLegacyRealityOptions(nodeData map[string]interface{}) error {
	value, exists := nodeData["reality-opts"]
	if !exists {
		return nil
	}
	delete(nodeData, "reality-opts")
	realityOpts, ok := value.(map[string]interface{})
	if !ok {
		return fmt.Errorf("Cannot recognize Reality configuration")
	}
	tlsMap, ok := nodeData["tls"].(map[string]interface{})
	if !ok {
		tlsMap = map[string]interface{}{}
		nodeData["tls"] = tlsMap
	}
	tlsMap["enabled"] = true
	realityMap, ok := tlsMap["reality"].(map[string]interface{})
	if !ok {
		realityMap = map[string]interface{}{}
		tlsMap["reality"] = realityMap
	}
	realityMap["enabled"] = true
	if publicKey := firstStringValue(realityOpts, "public_key", "public-key", "pbk"); publicKey != "" {
		realityMap["public_key"] = publicKey
	}
	if shortID := firstStringValue(realityOpts, "short_id", "short-id", "sid"); shortID != "" {
		realityMap["short_id"] = shortID
	}
	return nil
}

func moveConfigField(data map[string]interface{}, source, target string) {
	if value, exists := data[source]; exists {
		if _, targetExists := data[target]; !targetExists {
			data[target] = value
		}
		delete(data, source)
	}
}

func isSingboxUTLSFingerprint(value string) bool {
	switch strings.ToLower(strings.TrimSpace(value)) {
	case "chrome", "firefox", "edge", "safari", "360", "qq", "ios", "android", "random", "randomized", "chrome_psk", "chrome_psk_shuffle", "chrome_padding_psk_shuffle", "chrome_pq", "chrome_pq_psk":
		return true
	default:
		return false
	}
}

func normalizeSHA256HexString(value string) (string, bool) {
	value = strings.ToLower(strings.NewReplacer(":", "", "-", "").Replace(strings.TrimSpace(value)))
	if len(value) != 64 {
		return "", false
	}
	for _, r := range value {
		if (r < '0' || r > '9') && (r < 'a' || r > 'f') && (r < 'A' || r > 'F') {
			return "", false
		}
	}
	return value, true
}

func normalizeSHA256HexValues(value interface{}) ([]string, bool) {
	var values []string
	switch typed := value.(type) {
	case string:
		values = []string{typed}
	case []string:
		values = typed
	case []interface{}:
		values = make([]string, 0, len(typed))
		for _, item := range typed {
			stringValue, ok := item.(string)
			if !ok {
				return nil, false
			}
			values = append(values, stringValue)
		}
	default:
		return nil, false
	}
	if len(values) == 0 {
		return nil, false
	}
	normalized := make([]string, 0, len(values))
	for _, item := range values {
		normalizedItem, ok := normalizeSHA256HexString(item)
		if !ok {
			return nil, false
		}
		normalized = append(normalized, normalizedItem)
	}
	return normalized, true
}

func mergeCertificateSHA256Pins(tlsMap map[string]interface{}, migratedPins []string) error {
	combined := make([]string, 0, len(migratedPins))
	if existingValue, exists := tlsMap["certificate_sha256"]; exists {
		existingPins, ok := normalizeSHA256HexValues(existingValue)
		if !ok {
			return fmt.Errorf("Could not identify the existing node's certificate_sha256")
		}
		combined = append(combined, existingPins...)
	}
	seen := make(map[string]struct{}, len(combined)+len(migratedPins))
	for _, pin := range combined {
		seen[pin] = struct{}{}
	}
	for _, pin := range migratedPins {
		if _, exists := seen[pin]; exists {
			continue
		}
		seen[pin] = struct{}{}
		combined = append(combined, pin)
	}
	tlsMap["certificate_sha256"] = combined
	return nil
}

func mapMihomoUDPFlagToSingboxNetwork(nodeData map[string]interface{}) {
	// Mihomo's top-level udp flag is an adapter capability switch: false means the
	// proxy must not handle UDP. sing-box has no equivalent udp outbound field;
	// the closest schema mapping is network="tcp" for UDP-disabled nodes. true is
	// sing-box's default TCP+UDP behavior, so the flag is intentionally omitted.
	// For V2Ray-family URIs, network="tcp" describes the server transport rather
	// than outbound capability and must not disable XUDP.
	if udp, ok := nodeData["udp"]; ok {
		if !configBoolValue(udp) {
			nodeData["network"] = "tcp"
		} else if strings.EqualFold(firstStringValue(nodeData, "network"), "tcp") {
			switch strings.ToLower(firstStringValue(nodeData, "type")) {
			case "vmess", "vless", "trojan":
				delete(nodeData, "network")
			}
		}
		delete(nodeData, "udp")
	}
}

func (s *ConfigGeneratorService) cacheFileConfig(settings *model.ExperimentalSettingsResponse, fakeIPEnabled bool) map[string]interface{} {
	cacheFileEnabled := settings.CacheFileEnabled || fakeIPEnabled
	if !cacheFileEnabled {
		return nil
	}
	storeFakeIP := settings.CacheFileStoreFakeIP || fakeIPEnabled
	if fakeIPEnabled && (!settings.CacheFileEnabled || !settings.CacheFileStoreFakeIP) {
		logging.Info("config_generator.experimental", "Keep FakeIP map lasting, supporting old caches after DNS mode switching")
	}
	cachePath := "cache.db"
	if s.paths != nil && s.paths.DataDir != "" {
		cachePath = s.paths.CacheFilePath()
	}
	cacheFile := map[string]interface{}{
		"enabled":      true,
		"path":         cachePath,
		"cache_id":     "default",
		"store_fakeip": storeFakeIP,
		"store_dns":    settings.CacheFileStoreDNS,
	}
	logging.Info("config_generator.experimental", "Enable cache file: store_fakeip=%t, store_dns=%t", storeFakeIP, settings.CacheFileStoreDNS)
	return cacheFile
}

func enabledDNSServerTags(servers []model.DNSServer, fakeIPEnabled bool) map[string]bool {
	tags := make(map[string]bool)
	for _, server := range servers {
		if server.Enabled && server.Tag != "" && server.ServerType != "fakeip" {
			tags[server.Tag] = true
		}
	}
	if fakeIPEnabled {
		tags["fakeip"] = true
	}
	return tags
}

func (s *ConfigGeneratorService) effectiveDNSGlobalSettings() (*model.DNSGlobalSettings, error) {
	settings, err := s.store.GetDNSGlobalSettings()
	if err != nil {
		return nil, err
	}
	applyDNSMode(settings)
	return settings, nil
}

func applyDomainResolverBinding(outbound map[string]interface{}, resolver map[string]interface{}) {
	if len(resolver) == 0 {
		return
	}
	outbound["domain_resolver"] = resolver
}

func configBoolValue(value interface{}) bool {
	switch v := value.(type) {
	case bool:
		return v
	case string:
		return v == "1" || strings.EqualFold(v, "true")
	case int:
		return v != 0
	case int64:
		return v != 0
	case float64:
		return v != 0
	default:
		return false
	}
}

func buildNodeOutboundTags(nodes []model.Node) map[string]string {
	result := make(map[string]string, len(nodes))
	for _, node := range nodes {
		base := sanitizeOutboundTag(node.Name)
		if base == "" {
			base = sanitizeOutboundTag(node.Type)
		}
		if base == "" {
			base = "node"
		}
		result[node.UID] = fmt.Sprintf("%s-%s", base, node.UID)
	}
	return result
}

func sanitizeOutboundTag(value string) string {
	value = strings.TrimSpace(value)
	value = outboundTagUnsafePattern.ReplaceAllString(value, "-")
	value = strings.Trim(value, "-_. ")
	if len([]rune(value)) > 48 {
		runes := []rune(value)
		value = string(runes[:48])
	}
	return value
}

func nodeUIDsToOutboundTags(uids []string, nodeTags map[string]string) []string {
	tags := make([]string, 0, len(uids))
	seen := make(map[string]bool)
	for _, uid := range uids {
		tag := nodeTags[uid]
		if tag == "" || seen[tag] {
			continue
		}
		seen[tag] = true
		tags = append(tags, tag)
	}
	return tags
}

// generateRoute 生成路由配置
// 根据代理模式（全局/规则/直连）决定路由策略
func (s *ConfigGeneratorService) generateRoute(defaultOutbound string, nodeTargets ...*nodeServerBypass) (map[string]interface{}, error) {
	route := map[string]interface{}{
		"rules":               []map[string]interface{}{},
		"rule_set":            []map[string]interface{}{},
		"default_http_client": defaultRuleSetHTTPClientTag,
	}
	inboundMode := s.store.GetInboundMode()
	if inboundMode == "tun" || inboundMode == "tun_mixed" {
		route["auto_detect_interface"] = true
	}
	dnsSettings, err := s.effectiveDNSGlobalSettings()
	if err != nil {
		return nil, fmt.Errorf("Reading DNS global settings failed: %w", err)
	}
	dnsEnabled := dnsSettings != nil && dnsSettings.Enabled
	generalSettings, err := s.store.GetGeneralSettings()
	if err != nil {
		return nil, fmt.Errorf("Reading common settings failed: %w", err)
	}
	devices, err := s.deviceRules()
	if err != nil {
		return nil, err
	}

	// 根据代理模式决定是否加载规则
	var routeRules []map[string]interface{}
	var ruleSets []map[string]interface{}
	ruleSetTags := make(map[string]bool)
	ruleModeFinalOutbound := SystemGlobalDirectRouteRuleName
	deviceCIDRs, deviceMACs := splitDeviceSources(deviceRuleCIDRs(devices))
	if len(deviceMACs) > 0 {
		// The kernel has already selected a protected MAC. If the core has not
		// learned its neighbor yet, fail here before DNS or any ordinary rule.
		known := deviceSourceRule(deviceRuleCIDRs(devices), map[string]interface{}{})
		known["invert"] = true
		routeRules = append(routeRules, map[string]interface{}{
			"type": "logical", "mode": "and", "rules": []map[string]interface{}{
				{"inbound": deviceMACInbounds()}, known,
			}, "action": "reject",
		})
		routeRules = append(routeRules, map[string]interface{}{"inbound": deviceMACDNSInboundTag, "action": "hijack-dns"})
	}

	// 标准 TCP/UDP DNS 必须在进程和节点直连白名单之前劫持，避免 DNS
	// 目标与白名单地址重合时被 bypass 终止匹配。
	if dnsEnabled {
		if generalSettings.DNSMasqTakeoverEnabled && s.supportsDNSMasqTakeover() && (inboundMode == "tun" || inboundMode == "tun_mixed") {
			routeRules = append([]map[string]interface{}{{
				"inbound": dnsInboundTag,
				"action":  "hijack-dns",
			}}, routeRules...)
		}
		routeRules = append(routeRules, map[string]interface{}{
			"port":   53,
			"action": "hijack-dns",
		})
	}

	// 内核级绕过必须先于 sniff；TCP 预匹配遇到 sniff 后不会继续匹配后续规则。
	if len(deviceCIDRs) > 0 {
		// Only selected source addresses can use the LAN DNS listener. Unknown
		// clients must never fall through to the general DNS hijack or routing.
		routeRules = append(routeRules,
			map[string]interface{}{"inbound": deviceDNSInboundTag, "source_ip_cidr": deviceCIDRs, "action": "hijack-dns"},
			map[string]interface{}{"inbound": deviceDNSInboundTag, "action": "reject"},
		)
	}
	route["find_process"] = true
	if len(devices) > 0 {
		fakeIPs, err := s.deviceFakeIPCIDRs()
		if err != nil {
			return nil, err
		}
		local, err := excludeDeviceFakeIPCIDRs(deviceLocalDestinationCIDRs(), fakeIPs)
		if err != nil {
			return nil, err
		}
		overrides, err := s.routeRuleOutboundOverrides()
		if err != nil {
			return nil, err
		}
		for _, device := range devices {
			outbound := overrides[device.ID]
			if outbound == "" {
				return nil, fmt.Errorf("Equipment rules %d Not bound to enable proxy policy", device.ID)
			}
			// Also resolve previously cached FakeIP domains through this device's
			// resolver, before selecting its fixed outbound.
			if len(local) > 0 {
				routeRules = append(routeRules, deviceLocalRouteRule(device.Values, local))
			}
			routeRules = append(routeRules, deviceDirectRouteRules(device, fakeIPs)...)
			routeRules = append(routeRules, deviceSourceRule(device.Values, map[string]interface{}{"action": "resolve", "server": deviceDNSServerTag(device.ID)}))
			// A domain (including an old FakeIP mapping) may resolve to LAN.
			if len(local) > 0 {
				routeRules = append(routeRules, deviceLocalRouteRule(device.Values, local))
			}
			routeRules = append(routeRules,
				deviceSourceRule(device.Values, map[string]interface{}{"ip_cidr": fakeIPs, "action": "reject"}),
				deviceSourceRule(device.Values, map[string]interface{}{"action": "route", "outbound": outbound}),
			)
		}
	}
	if len(deviceMACs) > 0 {
		routeRules = append(routeRules, map[string]interface{}{"inbound": deviceMACInboundTag, "action": "reject"})
	}
	// Device policies (including ICMP) terminate before node/process exemptions.
	// All bypass rules must still precede sniff for Linux TCP pre-matching.
	if generalSettings.RealIPPingBypassEnabled && (inboundMode == "tun" || inboundMode == "tun_mixed") {
		pingRule, err := s.realIPPingBypassRule()
		if err != nil {
			return nil, err
		}
		if pingRule != nil {
			routeRules = append(routeRules, pingRule)
		}
	}
	bypassRules, err := s.defaultBypassRules(runtime.GOOS == "linux" && inboundMode != "mixed", nodeTargets...)
	if err != nil {
		return nil, err
	}
	routeRules = append(routeRules, bypassRules...)
	preSniffRuleCount := len(routeRules)

	// sing-box 1.13 已移除 inbound sniff 字段，嗅探和 DNS 劫持必须使用 rule action。
	routeRules = append(routeRules, map[string]interface{}{
		"action": "sniff",
	})
	if (inboundMode == "tun" || inboundMode == "tun_mixed") && retainFakeIPMappings(dnsSettings) {
		// FakeIP turns the original ICMP destination into a domain during pre-match.
		// Resolve it before any route action so direct/bridge outbounds receive a real address.
		routeRules = append(routeRules, map[string]interface{}{
			"inbound": []string{"tun-in"},
			"network": []string{"icmp"},
			"action":  "resolve",
		})
	}

	// DNS 查询交给 DNS rule action 处理，放在所有路由规则之前。
	if dnsEnabled {
		routeRules = append(routeRules, map[string]interface{}{
			"protocol": "dns",
			"action":   "hijack-dns",
		})
		if resolver := s.defaultDomainResolver(); len(resolver) > 0 {
			route["default_domain_resolver"] = resolver
		}
	}

	// 获取代理模式
	proxyMode := s.proxyMode()

	if proxyMode == "rule" {
		// 规则模式：加载所有启用的规则
		rules, err := s.routeRules()
		if err != nil {
			return nil, err
		}
		subscriptions, err := s.routeSubscriptions()
		if err != nil {
			return nil, err
		}
		for _, sub := range subscriptions {
			if sub.Enabled {
				ruleSetTags[sub.Tag] = true
			}
		}

		ruleOutboundOverrides, err := s.routeRuleOutboundOverrides()
		if err != nil {
			return nil, err
		}

		var userBypassRules []map[string]interface{}
		for _, rule := range rules {
			if !rule.Enabled || rule.RuleType == "source_ip_cidr" {
				continue
			}
			if rule.RuleType == "fallback" || rule.SystemKey == SystemRuleGlobalDirectKey {
				switch rule.Outbound {
				case "direct":
					ruleModeFinalOutbound = SystemGlobalDirectRouteRuleName
				case "proxy":
					ruleModeFinalOutbound = "proxy"
				default:
					return nil, fmt.Errorf("The final strategy contains unsupported stations %q", rule.Outbound)
				}
				continue
			}
			if rule.Outbound == "proxy" {
				outbound, ok := ruleOutboundOverrides[rule.ID]
				if !ok {
					return nil, fmt.Errorf("Proxy rules %q  Enabled, but not tied to a valid policy group, complete the policy group configuration or disable the rule", rule.Name)
				}
				rule.Outbound = outbound
			} else if rule.Outbound == "direct" {
				rule.Outbound = rule.Name
			}

			ruleMaps, err := s.generateRouteRules(&rule)
			if err != nil {
				logging.Info("config_generator.route", "Rules %s  Generate failed: %v", rule.Name, err)
				continue
			}
			for _, ruleMap := range ruleMaps {
				if rule.Outbound == "bypass" {
					userBypassRules = append(userBypassRules, ruleMap)
				} else {
					routeRules = append(routeRules, ruleMap)
				}
			}
			if rule.RuleType == "geoip" || rule.RuleType == "geosite" {
				ruleSets = appendGeneratedGeoRuleSets(ruleSets, ruleSetTags, rule.RuleType, rule.Values, embeddedRuleSetBaseURL)
			}
			if rule.RuleType == "mixed" {
				ruleSets = addMixedGeneratedRuleSets(ruleSets, ruleSetTags, rule.Values, embeddedRuleSetBaseURL)
			}
		}
		if len(userBypassRules) > 0 {
			if dnsEnabled && !dnsSettings.FakeIPEnabled {
				logging.Info("config_generator.route", "The redir-host mode retains the kernel bypassing priority; real IPs bypassed in a hit do not enter subsequent sniffing and domain name rules")
			}
			orderedRules := make([]map[string]interface{}, 0, len(routeRules)+len(userBypassRules))
			orderedRules = append(orderedRules, routeRules[:preSniffRuleCount]...)
			orderedRules = append(orderedRules, userBypassRules...)
			orderedRules = append(orderedRules, routeRules[preSniffRuleCount:]...)
			routeRules = orderedRules
		}

		for _, sub := range subscriptions {
			if !sub.Enabled {
				continue
			}

			format := sub.Format
			if sub.Format == "clash" {
				format = "source"
			}

			ruleSet := map[string]interface{}{
				"type":   "remote",
				"tag":    sub.Tag,
				"format": format,
				"url":    routeRuleSubscriptionContentURL(embeddedRuleSetBaseURL, sub.ID),
			}
			if s.routingPolicy != nil {
				if revision := s.routingPolicy.SubscriptionVersions[sub.ID]; revision != "" {
					ruleSet["url"] = ruleSet["url"].(string) + "?content=" + revision
				}
			}
			ruleSets = append(ruleSets, ruleSet)
		}
	}
	// 全局模式和直连模式不加载规则
	// DNS 的 GeoSite 匹配也依赖 route.rule_set；即使不是规则模式也要注入。
	if dnsEnabled {
		dnsRules, err := s.store.ListDNSRules()
		if err != nil {
			return nil, err
		}
		if err := validateEnabledDNSRuleConditions(dnsRules); err != nil {
			return nil, err
		}
		for _, rule := range dnsRules {
			if !rule.Enabled {
				continue
			}
			conditions := decodeDNSRuleConditions(rule.ConditionsJSON)
			geositeValues := dnsRuleStringConditions(conditions, "geosite")
			ruleSets = appendGeneratedGeoRuleSets(ruleSets, ruleSetTags, "geosite", geositeValues, embeddedRuleSetBaseURL)
		}
	}

	if err := applyGeneratedGeoSource(s.store, s.paths, ruleSets); err != nil {
		return nil, err
	}
	route["rules"] = routeRules
	route["rule_set"] = ruleSets

	// 设置默认出站（final）
	var finalOutbound string
	switch proxyMode {
	case "global":
		// 全局模式：所有流量走代理
		finalOutbound = "proxy"
	case "direct":
		// 直连模式：所有流量直连
		finalOutbound = "direct"
	case "rule":
		// 规则模式的最终策略由受保护、可编辑的系统规则决定。
		finalOutbound = ruleModeFinalOutbound
	default:
		finalOutbound = "direct"
	}

	route["final"] = finalOutbound
	logging.Info("config_generator.route", "Proxy mode: %s, final outbound: %s, Rules: %d", proxyMode, finalOutbound, len(routeRules))

	return route, nil
}

func (s *ConfigGeneratorService) defaultBypassRules(autoRedirect bool, nodeTargets ...*nodeServerBypass) ([]map[string]interface{}, error) {
	currentExecutable, _ := os.Executable()
	processNames := defaultBypassProcessNames(currentExecutable)
	bypassSettings, err := s.store.GetTrafficBypassSettings()
	if err != nil {
		return nil, fmt.Errorf("Load flow exclusion settings failed: %w", err)
	}
	customProcesses, _, targetCIDRs, sourceCIDRs, domainSuffixes := trafficBypassValues(bypassSettings)
	targetCIDRs, err = s.deviceBypassTargets(targetCIDRs)
	if err != nil {
		return nil, err
	}
	processNames = appendUniqueStrings(processNames, customProcesses...)

	var rules []map[string]interface{}
	if autoRedirect {
		rules = append(rules, map[string]interface{}{
			"process_name": processNames,
			"inbound":      []string{"tun-in"},
			"action":       "bypass",
		})
	}
	rules = append(rules, map[string]interface{}{
		"process_name": processNames,
		"inbound":      []string{"tun-in"},
		"action":       "bypass",
		"outbound":     "direct",
	})

	if len(targetCIDRs) > 0 {
		rules = append(rules, map[string]interface{}{
			"ip_cidr":  targetCIDRs,
			"action":   "bypass",
			"outbound": "direct",
		})
	}
	if len(sourceCIDRs) > 0 {
		rules = append(rules, map[string]interface{}{
			"source_ip_cidr": sourceCIDRs,
			"action":         "bypass",
			"outbound":       "direct",
		})
	}
	if len(domainSuffixes) > 0 {
		rules = append(rules, map[string]interface{}{
			"domain_suffix": domainSuffixes,
			"action":        "bypass",
			"outbound":      "direct",
		})
	}

	targets, err := s.nodeServerBypassTargets(nodeTargets...)
	if err != nil {
		return nil, fmt.Errorf("Could not load the direct-routing allowlist for node servers: %w", err)
	}
	domains, ipCIDRs := targets.domains, targets.ipCIDRs
	ipCIDRs, err = s.deviceBypassTargets(ipCIDRs)
	if err != nil {
		return nil, err
	}
	if len(domains) > 0 {
		if len(s.defaultDomainResolver()) > 0 {
			// A client may still have a cached FakeIP from before this whitelist.
			// Resolve it before bypass; a FakeIP cannot be sent to the physical network.
			rules = append(rules, map[string]interface{}{
				"inbound": []string{"tun-in"}, "domain": domains, "network": []string{"icmp"},
				"action": "resolve",
			})
		}
		rules = append(rules, map[string]interface{}{
			"domain":   domains,
			"action":   "bypass",
			"outbound": "direct",
		})
	}
	if len(ipCIDRs) > 0 {
		rules = append(rules, map[string]interface{}{
			"ip_cidr":  ipCIDRs,
			"action":   "bypass",
			"outbound": "direct",
		})
	}
	return rules, nil
}

func trafficBypassValues(settings *model.TrafficBypassSettings) (processes, interfaces, targetCIDRs, sourceCIDRs, domainSuffixes []string) {
	if settings == nil {
		return
	}
	for _, rule := range settings.Rules {
		switch rule.Type {
		case "process_name":
			processes = appendUniqueStrings(processes, rule.Value)
		case "interface":
			interfaces = appendUniqueStrings(interfaces, rule.Value)
		case "ip_cidr":
			targetCIDRs = appendUniqueStrings(targetCIDRs, rule.Value)
		case "source_ip_cidr":
			sourceCIDRs = appendUniqueStrings(sourceCIDRs, rule.Value)
		case "domain_suffix":
			domainSuffixes = appendUniqueStrings(domainSuffixes, rule.Value)
		}
	}
	return
}

func appendUniqueStrings(values []string, additions ...string) []string {
	seen := make(map[string]bool, len(values)+len(additions))
	for _, value := range values {
		seen[value] = true
	}
	for _, value := range additions {
		if value != "" && !seen[value] {
			seen[value] = true
			values = append(values, value)
		}
	}
	return values
}

func defaultBypassProcessNames(currentExecutable string) []string {
	names := []string{"ackwrap", "ackwrap.exe"}
	if currentExecutable = strings.TrimSpace(currentExecutable); currentExecutable != "" {
		names = appendUniqueStrings(names, filepath.Base(currentExecutable))
	}
	return names
}

func nodeServerBypassTargets(nodes []model.Node) ([]string, []string) {
	domains := make([]string, 0)
	ipCIDRs := make([]string, 0)
	seenDomains := make(map[string]bool)
	seenIPs := make(map[string]bool)
	addServer := func(host string) {
		server := strings.TrimSpace(strings.Trim(host, "[]"))
		if server == "" {
			return
		}
		if address := net.ParseIP(server); address != nil {
			cidr := server + "/128"
			if address.To4() != nil {
				cidr = address.String() + "/32"
			} else {
				cidr = address.String() + "/128"
			}
			if !seenIPs[cidr] {
				seenIPs[cidr] = true
				ipCIDRs = append(ipCIDRs, cidr)
			}
			return
		}
		domain := strings.ToLower(strings.TrimSuffix(server, "."))
		if domain != "" && !seenDomains[domain] {
			seenDomains[domain] = true
			domains = append(domains, domain)
		}
	}
	for _, node := range nodes {
		addServer(node.Server)
		if node.Type == tsubasa.Type {
			var options tsubasa.Options
			if json.Unmarshal([]byte(node.RawJSON), &options) == nil {
				for _, host := range options.AlternateHosts() {
					addServer(host)
				}
			}
		}
	}
	return domains, ipCIDRs
}

// generateDNSFromDatabase 从数据库读取 DNS servers 和 rules 生成完整 DNS 配置
func (s *ConfigGeneratorService) generateDNSFromDatabase(routeFinal ...string) (map[string]interface{}, error) {
	// 1. 获取全局设置
	globalSettings, err := s.effectiveDNSGlobalSettings()
	if err != nil {
		return nil, fmt.Errorf("Reading DNS global settings failed: %w", err)
	}
	if globalSettings == nil {
		globalSettings = &model.DNSGlobalSettings{
			Enabled:          true,
			Final:            "dns_proxy",
			ProxyFinal:       "",
			Strategy:         "prefer_ipv4",
			DisableCache:     false,
			DisableExpire:    false,
			IndependentCache: false,
			ReverseMapping:   false,
			CacheCapacity:    4096,
			ClientSubnet:     "",
			FakeIPEnabled:    false,
			FakeIPInet4Range: "198.18.0.1/16",
			FakeIPInet6Range: "fc00::/18",
		}
	}

	// 2. 读取所有启用的 DNS servers
	dnsServers, err := s.store.ListDNSServers()
	if err != nil {
		return nil, fmt.Errorf("Reading DNS Server failed: %w", err)
	}
	dnsHosts, err := s.store.ListDNSHosts()
	if err != nil {
		return nil, fmt.Errorf("Could not read DNS Hosts mappings: %w", err)
	}
	hostDomains := make([]string, 0, len(dnsHosts))
	hostPredefined := make(map[string]interface{}, len(dnsHosts))
	for _, host := range dnsHosts {
		if !host.Enabled {
			continue
		}
		req := &model.DNSHostRequest{Domain: host.Domain, Addresses: host.Addresses, Enabled: true, Comment: host.Comment}
		if err := normalizeDNSHostRequest(req); err != nil {
			return nil, fmt.Errorf("DNS Hosts mapping %d has an invalid configuration: %w", host.ID, err)
		}
		hostDomains = append(hostDomains, req.Domain)
		if len(req.Addresses) == 1 {
			hostPredefined[req.Domain] = req.Addresses[0]
		} else {
			hostPredefined[req.Domain] = req.Addresses
		}
	}
	servers := []map[string]interface{}{}
	keepFakeIPMappings := retainFakeIPMappings(globalSettings)
	serverTags := enabledDNSServerTags(dnsServers, keepFakeIPMappings)
	fakeIPServerTags := map[string]bool{"fakeip": true}
	for _, server := range dnsServers {
		if server.ServerType == "fakeip" {
			fakeIPServerTags[server.Tag] = true
		}
	}
	bootstrapTag := selectDNSBootstrapTag(dnsServers)
	generatedBootstrapTag := ""
	if bootstrapTag == "" {
		generatedBootstrapTag = uniqueDNSServerTag("ackwrap-bootstrap-local", serverTags)
		bootstrapTag = generatedBootstrapTag
		serverTags[bootstrapTag] = true
	}
	hostsServerTag := ""
	if len(hostDomains) > 0 {
		hostsServerTag = uniqueDNSServerTag(managedDNSHostsServerTag, serverTags)
		serverTags[hostsServerTag] = true
	}
	for _, srv := range dnsServers {
		if !srv.Enabled || srv.ServerType == "fakeip" {
			continue
		}
		server, err := generateDNSServerConfig(srv, bootstrapTag, dnsServers)
		if err != nil {
			return nil, err
		}
		servers = append(servers, server)
	}
	if generatedBootstrapTag != "" {
		servers = append(servers, map[string]interface{}{
			"tag":  generatedBootstrapTag,
			"type": "local",
		})
	}
	if hostsServerTag != "" {
		servers = append(servers, map[string]interface{}{
			"tag":        hostsServerTag,
			"type":       "hosts",
			"predefined": hostPredefined,
		})
	}
	// 3. 读取显式 DNS 规则。旧版纯 outbound 策略绑定保留在数据库中，
	// 但不再参与配置生成，避免每个业务策略复制一套本地 DNS。
	dnsRules, err := s.store.ListDNSRules()
	if err != nil {
		return nil, fmt.Errorf("Failed to read DNS rule: %w", err)
	}
	if err := validateEnabledDNSRuleConditions(dnsRules); err != nil {
		return nil, err
	}
	finalOutbound := ""
	if len(routeFinal) > 0 {
		finalOutbound = routeFinal[0]
	}
	proxyFinalRequired, err := s.dnsNeedsProxyFinal(finalOutbound)
	if err != nil {
		return nil, err
	}
	proxyFinalServer := ""
	if proxyFinalRequired {
		proxyFinalPreference := strings.TrimSpace(globalSettings.ProxyFinal)
		if proxyFinalPreference == "" {
			proxyFinalPreference = strategyDNSFallbackServerTag(globalSettings.Final, servers)
			if proxyFinalPreference != "" {
				logging.Info("config_generator.dns", "No proxy DNS final server was configured; falling back to %s", proxyFinalPreference)
			}
		}
		generatedServer, finalServer, err := generateProxyDNSFinal(proxyFinalPreference, servers, serverTags)
		if err != nil {
			return nil, err
		}
		if generatedServer != nil {
			servers = append(servers, generatedServer)
		}
		proxyFinalServer = finalServer
	}

	if keepFakeIPMappings {
		fakeIP := map[string]interface{}{
			"tag":  "fakeip",
			"type": "fakeip",
		}
		if globalSettings.FakeIPInet4Range != "" {
			fakeIP["inet4_range"] = globalSettings.FakeIPInet4Range
		}
		if globalSettings.FakeIPInet6Range != "" {
			fakeIP["inet6_range"] = globalSettings.FakeIPInet6Range
		}
		servers = append(servers, fakeIP)
	}
	servers, deviceDNSRules, err := s.appendDeviceDNS(servers, serverTags, proxyFinalServer, globalSettings.Final)
	if err != nil {
		return nil, err
	}
	if len(servers) == 0 {
		logging.Info("config_generator.dns", "Unable to enable DNS server, Skip DNS Configuration")
		return nil, nil
	}

	// 4. 显式规则用于国内、局域网等真实 IP 例外。TUN 客户端未命中的
	// A/AAAA 查询仅在 fake-ip 模式下使用 FakeIP；redir-host 使用真实 DNS final。
	nodeTargets, err := s.nodeServerBypassTargets()
	if err != nil {
		return nil, fmt.Errorf("Failed to load node server DNS white list: %w", err)
	}
	// Protected devices retain their DNS policy even for node server domains.
	// Other clients use real bootstrap DNS before ordinary rules and FakeIP.
	rules := append([]map[string]interface{}{}, deviceDNSRules...)
	rules = append(rules, nodeServerDNSRules(nodeTargets.domains, hostDomains, hostsServerTag, bootstrapTag)...)
	if hostsServerTag != "" {
		rules = append(rules, map[string]interface{}{
			"domain":     hostDomains,
			"query_type": []string{"A", "AAAA"},
			"server":     hostsServerTag,
		})
	}
	for _, rule := range dnsRules {
		if !rule.Enabled {
			continue
		}
		if fakeIPServerTags[rule.Server] {
			logging.Info("config_generator.dns", "Ignore the old FakeIP DNS rule: %d", rule.ID)
			continue
		}
		if !serverTags[rule.Server] {
			logging.Info("config_generator.dns", "Skip the rules that refer to invalid DNS server: %s", rule.Server)
			continue
		}
		conditions := normalizeDNSRuleConditions(decodeDNSRuleConditions(rule.ConditionsJSON))
		if _, hasOutbound := conditions["outbound"]; hasOutbound {
			logging.Info("config_generator.dns", "Ignore the old version of the DNS binding rule: %d", rule.ID)
			continue
		}
		if len(conditions) == 0 {
			continue
		}
		rules = append(rules, dnsRuleMap(conditions, &rule))
	}
	if globalSettings.FakeIPEnabled {
		rules = append(rules, map[string]interface{}{
			"query_type": []string{"A", "AAAA"},
			"server":     "fakeip",
		})
	}

	// 5. 代理模式存在非直连路由时，所有未命中显式例外的真实查询统一经
	// proxy 出站，代理不可用时由出站与 detour 校验 fail closed。
	finalServer := globalSettings.Final
	if proxyFinalRequired {
		finalServer = proxyFinalServer
	}
	if fakeIPServerTags[finalServer] || !serverTags[finalServer] {
		finalServer = servers[0]["tag"].(string)
		logging.Info("config_generator.dns", "DNS final references are invalid. Back to: %s", finalServer)
	}
	dns := map[string]interface{}{
		"servers":         servers,
		"rules":           rules,
		"final":           finalServer,
		"strategy":        globalSettings.Strategy,
		"disable_cache":   globalSettings.DisableCache,
		"disable_expire":  globalSettings.DisableExpire,
		"reverse_mapping": globalSettings.ReverseMapping,
	}
	if len(nodeTargets.domains) > 0 {
		// DNS answers can rotate after generation. Reverse mappings let pre-match
		// bypass those real IPs by domain instead of forwarding ping into TUN.
		dns["reverse_mapping"] = true
	}
	// Device whitelist matching also needs domains for connections without HTTP/TLS sniff data.
	for _, rule := range deviceDNSRules {
		if _, ok := rule["domain_suffix"]; ok || rule["type"] == "logical" {
			dns["reverse_mapping"] = true
			break
		}
	}
	setDNSIndependentCache(dns, globalSettings.IndependentCache, s.coreVersion())
	if len(deviceDNSRules) > 0 {
		setDNSIndependentCache(dns, true, s.coreVersion())
	}
	if globalSettings.CacheCapacity > 0 {
		dns["cache_capacity"] = globalSettings.CacheCapacity
	}
	if globalSettings.ClientSubnet != "" {
		dns["client_subnet"] = globalSettings.ClientSubnet
	}

	logging.Info("config_generator.dns", "Generated DNS configuration: mode=%s, %d servers, %d rules", dnsModeName(globalSettings.FakeIPEnabled), len(servers), len(rules))
	return dns, nil
}

func setDNSIndependentCache(dns map[string]interface{}, enabled bool, version string) {
	if singboxSupportsDNSIndependentCache(version) {
		dns["independent_cache"] = enabled
	}
}

func (s *ConfigGeneratorService) coreVersion() string {
	if s.readCoreVersion != nil {
		return s.readCoreVersion()
	}
	return linkedCoreVersion()
}

func dnsRuleMap(conditions map[string]interface{}, settings *model.DNSRule) map[string]interface{} {
	ruleMap := map[string]interface{}{"server": settings.Server}
	for key, value := range conditions {
		ruleMap[key] = value
	}
	if settings.DisableCache {
		ruleMap["disable_cache"] = true
	}
	if settings.RewriteTTL > 0 {
		ruleMap["rewrite_ttl"] = settings.RewriteTTL
	}
	if settings.ClientSubnet != "" {
		ruleMap["client_subnet"] = settings.ClientSubnet
	}
	return ruleMap
}

func generateProxyDNSFinal(preferred string, servers []map[string]interface{}, serverTags map[string]bool) (map[string]interface{}, string, error) {
	if preferred == "" {
		return nil, "", fmt.Errorf("DNS leak protection requires an available remote DNS server. Enable a UDP, TCP, TLS, HTTPS, QUIC, or HTTP/3 DNS server")
	}
	for _, server := range servers {
		if server["tag"] != preferred {
			continue
		}
		serverType, _ := server["type"].(string)
		if !isStrategyDNSRemoteType(serverType) {
			break
		}
		if server["detour"] == "proxy" {
			return nil, preferred, nil
		}
		tag := uniqueDNSServerTag("ackwrap-proxy-dns", serverTags)
		serverTags[tag] = true
		clone := make(map[string]interface{}, len(server))
		for key, value := range server {
			clone[key] = value
		}
		clone["tag"] = tag
		clone["detour"] = "proxy"
		logging.Info("config_generator.dns", "Use %s  Generate Unified Proxy DNS final", preferred)
		return clone, tag, nil
	}
	return nil, "", fmt.Errorf("Proxy DNS final server %s does not exist, is disabled, or does not support remote queries", preferred)
}

func isStrategyDNSRemoteType(serverType string) bool {
	switch serverType {
	case "udp", "tcp", "tls", "https", "quic", "h3":
		return true
	default:
		return false
	}
}

func strategyDNSFallbackServerTag(preferred string, servers []map[string]interface{}) string {
	for _, server := range servers {
		if server["tag"] != preferred {
			continue
		}
		serverType, _ := server["type"].(string)
		if isStrategyDNSRemoteType(serverType) {
			return preferred
		}
		break
	}
	for _, server := range servers {
		serverType, _ := server["type"].(string)
		if tag, _ := server["tag"].(string); tag != "" && isStrategyDNSRemoteType(serverType) {
			return tag
		}
	}
	return ""
}

func generateDNSServerConfig(srv model.DNSServer, bootstrapTag string, dnsServers []model.DNSServer) (map[string]interface{}, error) {
	server := map[string]interface{}{"tag": srv.Tag, "type": srv.ServerType}
	if applyDNSServerAddress(server, srv.ServerType, srv.Address) {
		resolver := srv.AddressResolver
		if resolver == srv.Tag || !isSafeDNSBootstrapTag(resolver, dnsServers) {
			if resolver != "" {
				logging.Info("config_generator.dns", "DNS server %s skipped an unsafe address_resolver: %s", srv.Tag, resolver)
			}
			resolver = bootstrapTag
		}
		if resolver != "" && resolver != srv.Tag {
			server["domain_resolver"] = resolver
		}
		if srv.AddressStrategy != "" {
			server["domain_strategy"] = srv.AddressStrategy
		}
	}
	if srv.Strategy != "" {
		server["strategy"] = srv.Strategy
	}
	if err := validateDNSServerDetour(srv.Detour); err != nil {
		return nil, fmt.Errorf("DNS server %s has an invalid configuration: %w", srv.Tag, err)
	}
	if srv.Detour != "" && srv.Detour != "direct" {
		server["detour"] = srv.Detour
	}
	if srv.ClientSubnet != "" {
		server["client_subnet"] = srv.ClientSubnet
	}
	if srv.OptionsJSON != "" && srv.OptionsJSON != "{}" {
		var options map[string]interface{}
		if err := json.Unmarshal([]byte(srv.OptionsJSON), &options); err != nil {
			return nil, fmt.Errorf("DNS Server %s  Options_json Invalid", srv.Tag)
		}
		if err := validateDNSServerOptions(options); err != nil {
			return nil, fmt.Errorf("DNS server %s has an invalid configuration: %w", srv.Tag, err)
		}
		for key, value := range options {
			server[key] = value
		}
	}
	return server, nil
}

func applyDNSServerAddress(server map[string]interface{}, serverType, address string) bool {
	address = strings.TrimSpace(address)
	if address == "" || !isRemoteDNSServerType(serverType) {
		return false
	}
	host := address
	if parsed, err := url.Parse(address); err == nil && parsed.Scheme != "" && parsed.Hostname() != "" {
		host = parsed.Hostname()
		if portValue := parsed.Port(); portValue != "" {
			if port, err := strconv.ParseUint(portValue, 10, 16); err == nil {
				server["server_port"] = uint16(port)
			}
		}
		if (serverType == "https" || serverType == "h3") && parsed.EscapedPath() != "" && parsed.EscapedPath() != "/" {
			server["path"] = parsed.EscapedPath()
		}
	} else if splitHost, portValue, err := net.SplitHostPort(address); err == nil {
		host = splitHost
		if port, err := strconv.ParseUint(portValue, 10, 16); err == nil {
			server["server_port"] = uint16(port)
		}
	}
	host = strings.Trim(host, "[]")
	server["server"] = host
	return net.ParseIP(host) == nil
}

func isRemoteDNSServerType(serverType string) bool {
	switch serverType {
	case "udp", "tcp", "tls", "https", "quic", "h3":
		return true
	default:
		return false
	}
}

func selectDNSBootstrapTag(servers []model.DNSServer) string {
	for _, server := range servers {
		if isSafeDNSBootstrapTag(server.Tag, servers) {
			return server.Tag
		}
	}
	return ""
}

func isSafeDNSBootstrapTag(tag string, servers []model.DNSServer) bool {
	if tag == "" {
		return false
	}
	for _, server := range servers {
		if !server.Enabled || server.Tag != tag || (server.Detour != "" && server.Detour != "direct") {
			continue
		}
		if server.ServerType == "local" {
			return true
		}
		config := make(map[string]interface{})
		if isRemoteDNSServerType(server.ServerType) && !applyDNSServerAddress(config, server.ServerType, server.Address) {
			_, exists := config["server"]
			return exists
		}
	}
	return false
}

func needsGeneratedDNSBootstrap(servers []model.DNSServer, tags map[string]bool) bool {
	for _, server := range servers {
		if !server.Enabled {
			continue
		}
		config := make(map[string]interface{})
		if !applyDNSServerAddress(config, server.ServerType, server.Address) {
			continue
		}
		if !tags[server.AddressResolver] || server.AddressResolver == server.Tag {
			return true
		}
	}
	return false
}

func hasProxyDetouredDNSServer(servers []model.DNSServer) bool {
	for _, server := range servers {
		if server.Enabled && server.Tag != "" && server.Detour != "" && server.Detour != "direct" {
			return true
		}
	}
	return false
}

func uniqueDNSServerTag(base string, tags map[string]bool) string {
	if !tags[base] {
		return base
	}
	for index := 2; ; index++ {
		candidate := fmt.Sprintf("%s-%d", base, index)
		if !tags[candidate] {
			return candidate
		}
	}
}

func decodeDNSRuleConditions(raw string) map[string]interface{} {
	conditions, err := parseDNSRuleConditions(raw)
	if err != nil {
		return map[string]interface{}{}
	}
	return conditions
}

func parseDNSRuleConditions(raw string) (map[string]interface{}, error) {
	if strings.TrimSpace(raw) == "" || strings.TrimSpace(raw) == "{}" {
		return make(map[string]interface{}), nil
	}
	conditions := make(map[string]interface{})
	if err := json.Unmarshal([]byte(raw), &conditions); err != nil {
		return nil, err
	}
	if conditions == nil {
		return nil, fmt.Errorf("Must be a JSON object")
	}
	return conditions, nil
}

func validateEnabledDNSRuleConditions(rules []model.DNSRule) error {
	for _, rule := range rules {
		if !rule.Enabled {
			continue
		}
		if _, err := parseDNSRuleConditions(rule.ConditionsJSON); err != nil {
			return fmt.Errorf("DNS rule %d has invalid conditions_json: %w", rule.ID, err)
		}
	}
	return nil
}

func dnsRuleHasOutboundCondition(conditions map[string]interface{}) bool {
	_, exists := conditions["outbound"]
	return exists
}

func dnsRuleStringConditions(conditions map[string]interface{}, key string) []string {
	value, ok := conditions[key]
	if !ok {
		return nil
	}
	switch v := value.(type) {
	case string:
		if v == "" {
			return nil
		}
		return []string{v}
	case []interface{}:
		outbounds := make([]string, 0, len(v))
		for _, item := range v {
			if outbound, ok := item.(string); ok && outbound != "" {
				outbounds = append(outbounds, outbound)
			}
		}
		return outbounds
	case []string:
		return v
	default:
		return nil
	}
}

func normalizeDNSRuleConditions(conditions map[string]interface{}) map[string]interface{} {
	geositeValues := dnsRuleStringConditions(conditions, "geosite")
	if _, exists := conditions["geosite"]; !exists {
		return conditions
	}
	delete(conditions, "geosite")
	if len(geositeValues) == 0 {
		return conditions
	}

	ruleSets := dnsRuleStringConditions(conditions, "rule_set")
	seen := make(map[string]bool, len(ruleSets)+len(geositeValues))
	combined := make([]string, 0, len(ruleSets)+len(geositeValues))
	for _, tag := range append(ruleSets, generatedGeoRuleSetTags("geosite", geositeValues)...) {
		if tag == "" || seen[tag] {
			continue
		}
		seen[tag] = true
		combined = append(combined, tag)
	}
	if len(combined) > 0 {
		conditions["rule_set"] = combined
	}
	return conditions
}

func (s *ConfigGeneratorService) defaultDomainResolver() map[string]interface{} {
	settings, err := s.effectiveDNSGlobalSettings()
	if err != nil || settings == nil || !settings.Enabled || settings.Final == "" {
		return nil
	}
	servers, err := s.store.ListDNSServers()
	if err != nil {
		return nil
	}
	server := selectDefaultDomainResolver(settings, servers)
	if server == "" {
		return nil
	}
	resolver := map[string]interface{}{"server": server}
	if settings.ClientSubnet != "" {
		resolver["client_subnet"] = settings.ClientSubnet
	}
	return resolver
}

func selectDefaultDomainResolver(settings *model.DNSGlobalSettings, servers []model.DNSServer) string {
	if settings == nil || !settings.Enabled {
		return ""
	}
	if bootstrapTag := selectDNSBootstrapTag(servers); bootstrapTag != "" {
		return bootstrapTag
	}
	tags := enabledDNSServerTags(servers, settings.FakeIPEnabled)
	return uniqueDNSServerTag("ackwrap-bootstrap-local", tags)
}

func (s *ConfigGeneratorService) enabledRouteRuleSubscriptionTags() map[string]bool {
	tags := map[string]bool{}
	subscriptions, err := s.routeSubscriptions()
	if err != nil {
		return tags
	}
	for _, sub := range subscriptions {
		if sub.Enabled {
			tags[sub.Tag] = true
		}
	}
	return tags
}

func (s *ConfigGeneratorService) routeRuleOutboundOverrides() (map[int64]string, error) {
	overrides := make(map[int64]string)
	collections, err := s.routeCollections()
	if err != nil {
		return nil, fmt.Errorf("Reading the policy group rule binding failed: %w", err)
	}
	rules, err := s.routeRules()
	if err != nil {
		return nil, fmt.Errorf("Reading the policy group linkage rule failed: %w", err)
	}
	collections, err = effectiveRouteStrategyCollections(collections, rules, false)
	if err != nil {
		return nil, err
	}
	for _, collection := range collections {
		if collection.RouteRuleID > 0 {
			overrides[collection.RouteRuleID] = collection.Name
		}
	}
	return overrides, nil
}

// generateRouteRule 生成单条路由规则
func (s *ConfigGeneratorService) generateRouteRules(rule *model.RouteRule) ([]map[string]interface{}, error) {
	if rule.RuleType != "mixed" {
		return []map[string]interface{}{singboxRouteRule(rule.RuleType, rule.Values, rule.Outbound, rule.Invert)}, nil
	}
	return mixedSingboxRouteRules(rule.Values, rule.Outbound, rule.Invert)
}

// validateConfig 验证配置文件
func (s *ConfigGeneratorService) validateConfig(configPath string) (bool, string) {
	validate := s.checkCoreConfig
	if validate == nil {
		validate = checkLinkedCoreFile
	}
	logging.Info("config_generator.validate", "With embedded core verification configuration: %s", configPath)
	if err := validate(configPath); err != nil {
		return false, err.Error()
	}
	return true, ""
}

// Apply 将最近生成并校验通过的配置保存为命名文件并设为当前配置。
func (s *ConfigGeneratorService) Apply(fileName string) error {
	fileName, err := normalizeConfigFileName(fileName)
	if err != nil {
		return err
	}
	s.configMu.Lock()
	defer s.configMu.Unlock()
	return s.applyLocked(fileName)
}

func (s *ConfigGeneratorService) applyLocked(fileName string) error {
	configFileMu.Lock()
	err := s.applyConfigFileLocked(fileName)
	configFileMu.Unlock()
	if err != nil {
		return err
	}

	return nil
}

func (s *ConfigGeneratorService) applyConfigFileLocked(fileName string) error {

	logging.Info("config_generator.apply", "Apply configuration, filename: %s", fileName)

	tmpPath := filepath.Join(s.paths.DataDir, "config.tmp.json")
	if err := os.MkdirAll(s.paths.ConfigDir, 0755); err != nil {
		return fmt.Errorf("Failed to create configuration directory: %w", err)
	}
	targetPath := ""
	if fileName != "" {
		targetPath = filepath.Join(s.paths.ConfigDir, fileName)
	} else {
		var exists bool
		var err error
		targetPath, exists, err = s.paths.ActiveConfigPath()
		if err != nil {
			return fmt.Errorf("Could not resolve the configuration path: %w", err)
		}
		if !exists {
			targetPath = s.paths.ConfigPath
		}
	}

	// 1. 检查临时配置是否存在
	if _, err := os.Stat(tmpPath); os.IsNotExist(err) {
		return fmt.Errorf("The temporary profile does not exist. Please configure it, sir.")
	}

	// 2. 在目标目录创建暂存文件，并再次使用实际 sing-box 校验。
	stagedFile, err := os.CreateTemp(filepath.Dir(targetPath), ".ackwrap-config-*.tmp")
	if err != nil {
		return fmt.Errorf("Could not create a temporary configuration file: %w", err)
	}
	stagedPath := stagedFile.Name()
	if err := stagedFile.Close(); err != nil {
		os.Remove(stagedPath)
		return fmt.Errorf("Could not close the temporary configuration file: %w", err)
	}
	defer os.Remove(stagedPath)
	if err := copyFile(tmpPath, stagedPath); err != nil {
		return fmt.Errorf("Could not stage the configuration: %w", err)
	}
	if valid, validationError := s.validateConfig(stagedPath); !valid {
		validationError = redactConfigFileValuesFromMessage(validationError, stagedPath)
		return fmt.Errorf("Pre-apply configuration validation failed: %s", redactAccessToken(s.redactConfigSecrets(validationError)))
	}
	if manifest := s.generatedManifest; manifest != nil {
		data, err := os.ReadFile(stagedPath)
		if err != nil {
			return fmt.Errorf("Read verified candidate configuration: %w", err)
		}
		if coreConfigDigest(data) != manifest.Digest {
			return errors.New("Candidate configuration changed, please recreate")
		}
		// An explicit save can intentionally select the same bytes again
		// after a newer automatic publication. Keep its identity distinct.
		// This metadata only contributes to BaseDigest. Do not include it
		// in the approved policy or in the revision of an unchanged refresh.
		record, err := json.Marshal(struct {
			*coreConfigManifest
			SavedAt int64 `json:"saved_at"`
		}{manifest, time.Now().UnixNano()})
		if err != nil {
			return err
		}
		if err := s.store.SetSavedCoreConfigManifest(filepath.Base(targetPath), record); err != nil {
			return fmt.Errorf("Save candidate configuration policy: %w", err)
		}
	}

	// 3. 先复制旧配置作为备份，再原子替换正式配置。
	// 替换失败时原配置仍位于正式路径，不需要二次回滚。
	if _, err := os.Stat(targetPath); err == nil {
		backup, created, err := ensureDailyConfigBackup(s.paths, s.store, targetPath, time.Now())
		if err != nil {
			return fmt.Errorf("Backup current configuration failed: %w", err)
		}
		if created {
			logging.Info("config_generator.apply", "Synchronising folder %s", backup.FileName)
		}
	} else if !os.IsNotExist(err) {
		return fmt.Errorf("Could not validate the current configuration: %w", err)
	}

	if err := atomicReplaceFile(stagedPath, targetPath); err != nil {
		return fmt.Errorf("Application configuration failed and the old configuration remained unchanged: %w", err)
	}
	if err := writeActiveConfigMarker(s.paths, targetPath); err != nil {
		return fmt.Errorf("Configure saved, but set to current configuration failed: %w", err)
	}

	logging.Info("config_generator.apply", "Configuration applied to: %s", targetPath)

	// 4. 删除生成阶段的临时配置
	if err := os.Remove(tmpPath); err != nil && !os.IsNotExist(err) {
		logging.Info("config_generator.apply", "Could not remove the temporary configuration: %v", err)
	}
	s.generatedManifest = nil

	return nil
}

func normalizeConfigFileName(fileName string) (string, error) {
	fileName = strings.TrimSpace(fileName)
	if fileName == "" {
		return "", fmt.Errorf("%w: Filename cannot be empty", ErrInvalidConfigFileName)
	}
	if filepath.Ext(fileName) == "" {
		fileName += ".json"
	}
	if len([]rune(fileName)) > 128 || filepath.Base(fileName) != fileName || strings.IndexFunc(fileName, unicode.IsControl) >= 0 ||
		strings.ContainsAny(fileName, `<>:"/\|?*`) || !strings.EqualFold(filepath.Ext(fileName), ".json") {
		return "", fmt.Errorf("%w: Only support the .json files in the configuration directory", ErrInvalidConfigFileName)
	}
	extension := filepath.Ext(fileName)
	stem := strings.TrimSuffix(fileName, extension)
	if stem == "" || strings.HasSuffix(stem, ".") || strings.HasSuffix(stem, " ") {
		return "", fmt.Errorf("%w: Filename format incorrect", ErrInvalidConfigFileName)
	}
	reservedStem := strings.ToUpper(strings.SplitN(stem, ".", 2)[0])
	if reservedStem == "CON" || reservedStem == "PRN" || reservedStem == "AUX" || reservedStem == "NUL" ||
		(len(reservedStem) == 4 && (strings.HasPrefix(reservedStem, "COM") || strings.HasPrefix(reservedStem, "LPT")) && reservedStem[3] >= '1' && reservedStem[3] <= '9') {
		return "", fmt.Errorf("%w: Filename retained system name", ErrInvalidConfigFileName)
	}
	fileName = stem + ".json"
	if paths.IsConfigBackupName(fileName) {
		return "", fmt.Errorf("%w: Filenames cannot be in backup format", ErrInvalidConfigFileName)
	}
	return fileName, nil
}

func writeActiveConfigMarker(p *paths.Paths, targetPath string) error {
	markerFile, err := os.CreateTemp(p.ConfigDir, ".active-config-*.tmp")
	if err != nil {
		return err
	}
	markerPath := markerFile.Name()
	defer os.Remove(markerPath)
	if _, err := markerFile.WriteString(filepath.Base(targetPath)); err != nil {
		markerFile.Close()
		return err
	}
	if err := markerFile.Close(); err != nil {
		return err
	}
	return atomicReplaceFile(markerPath, p.ActiveConfigMarkerPath())
}

// generateInbounds 生成入站配置
func (s *ConfigGeneratorService) generateInbounds(listen string, port int, tunIPv4Address, tunIPv6Address string, nodeTargets ...*nodeServerBypass) ([]interface{}, error) {
	if listen == "" {
		listen = defaultMixedListenAddress()
	}
	if port == 0 {
		port = model.DefaultMixedInboundPort
	}

	// 获取运行模式设置
	mode := s.store.GetInboundMode()
	bypassSettings, err := s.store.GetTrafficBypassSettings()
	if err != nil {
		return nil, fmt.Errorf("Load flow exclusion settings failed: %w", err)
	}
	_, excludedInterfaces, excludedCIDRs, _, _ := trafficBypassValues(bypassSettings)
	if mode != "mixed" {
		targets, err := s.nodeServerBypassTargets(nodeTargets...)
		if err != nil {
			return nil, fmt.Errorf("Failed to load node server route exclusion address: %w", err)
		}
		devices, err := s.deviceRules()
		if err != nil {
			return nil, err
		}
		// Destination-only TUN exclusions would also exempt protected sources.
		// With device rules, ordinary clients instead use the pre-match bypass,
		// which returns their real-IP ICMP to the kernel before TUN interception.
		// Android protects outbound sockets and keeps the node bypass rules.
		// Splitting default routes around every node can exhaust Binder buffers.
		if len(devices) == 0 && runtime.GOOS != "android" {
			excludedCIDRs = appendUniqueStrings(excludedCIDRs, targets.ipCIDRs...)
		}
	}
	var mixedInbound map[string]interface{}
	if mode != "tun" {
		authSettings, err := s.store.GetMixedInboundSettings()
		if err != nil {
			return nil, fmt.Errorf("Loading Mixed proxy authentication settings failed: %w", err)
		}
		mixedInbound = map[string]interface{}{
			"type":        "mixed",
			"tag":         "mixed-in",
			"listen":      listen,
			"listen_port": port,
		}
		if authSettings.Username != "" && authSettings.Password != "" {
			mixedInbound["users"] = []map[string]string{{
				"username": authSettings.Username,
				"password": authSettings.Password,
			}}
		}
	}

	var inbounds []interface{}

	switch mode {
	case "tun":
		// 纯 TUN 模式
		inbounds = []interface{}{
			generatedTUNInbound(runtime.GOOS, tunIPv4Address, tunIPv6Address, excludedInterfaces, excludedCIDRs),
		}
	case "mixed":
		// 纯 Mixed 模式
		inbounds = []interface{}{
			mixedInbound,
		}
	case "tun_mixed":
		fallthrough
	default:
		// TUN + Mixed 双模式（默认）
		inbounds = []interface{}{
			generatedTUNInbound(runtime.GOOS, tunIPv4Address, tunIPv6Address, excludedInterfaces, excludedCIDRs),
			mixedInbound,
		}
	}
	for _, inbound := range inbounds {
		item := inbound.(map[string]interface{})
		if item["type"] == "tun" {
			// Include built-in link-local and node exclusions in the subtraction;
			// a custom FakeIP pool may overlap any of them.
			item["route_exclude_address"], err = s.deviceBypassTargets(item["route_exclude_address"].([]string))
			if err != nil {
				return nil, err
			}
		}
	}
	if runtime.GOOS == "linux" && (mode == "tun" || mode == "tun_mixed") {
		logging.Info("config_generator.inbound", "Enabled auto_redirect for Linux TUN. sing-box manages the nftables rules compatible with OpenWrt fw4")
	}
	generalSettings, err := s.store.GetGeneralSettings()
	if err != nil {
		return nil, fmt.Errorf("Failed to load universal settings: %w", err)
	}
	dnsSettings, err := s.store.GetDNSGlobalSettings()
	if err != nil {
		return nil, fmt.Errorf("Loading DNS global settings failed: %w", err)
	}
	if (mode == "tun" || mode == "tun_mixed") && generalSettings.DNSMasqTakeoverEnabled && dnsSettings.Enabled && s.supportsDNSMasqTakeover() {
		if mode != "tun" && port == defaultDNSInboundPort {
			return nil, fmt.Errorf("Mixed entry port cannot connect to Ackwrap DNS port %d  Conflict", defaultDNSInboundPort)
		}
		inbounds = append(inbounds, generatedDNSInbound())
	}
	devices, err := s.deviceRules()
	if err != nil {
		return nil, err
	}
	cidrs, macs := splitDeviceSources(deviceRuleCIDRs(devices))
	if len(cidrs) > 0 {
		if mode != "tun" && port == deviceDNSPort {
			return nil, fmt.Errorf("Mixed entry port cannot be linked to the device DNS port %d  Conflict", deviceDNSPort)
		}
		inbounds = append(inbounds, map[string]interface{}{
			"type": "direct", "tag": deviceDNSInboundTag, "listen": "::", "listen_port": deviceDNSPort,
		})
	}
	if len(macs) > 0 {
		for _, raw := range inbounds {
			if inbound, ok := raw.(map[string]interface{}); ok && inbound["type"] == "tun" {
				inbound["exclude_mac_address"] = macs
			}
		}
		if mode != "tun" && (port == deviceMACPort || port == deviceMACDNSPort) {
			return nil, fmt.Errorf("Mixed entry port is not allowed with device MAC port %d  Conflict", deviceMACPort)
		}
		inbounds = append(inbounds, map[string]interface{}{
			"type": "tproxy", "tag": deviceMACInboundTag, "listen": "::", "listen_port": deviceMACPort,
		})
		inbounds = append(inbounds, map[string]interface{}{
			"type": "direct", "tag": deviceMACDNSInboundTag, "listen": "::", "listen_port": deviceMACDNSPort,
		})
	}

	return inbounds, nil
}

func (s *ConfigGeneratorService) supportsDNSMasqTakeover() bool {
	if s.dnsmasqSupported != nil {
		return s.dnsmasqSupported()
	}
	return platformSupportsDNSMasqTakeover()
}

func generatedDNSInbound() map[string]interface{} {
	return map[string]interface{}{
		"type":        "direct",
		"tag":         dnsInboundTag,
		"listen":      "127.0.0.1",
		"listen_port": defaultDNSInboundPort,
	}
}

func generatedTUNInbound(platform string, tunIPv4Address, tunIPv6Address string, excludedInterfaces, excludedCIDRs []string) map[string]interface{} {
	routeExcludeAddresses := appendUniqueStrings([]string{defaultTUNIPv4LinkLocal, defaultTUNIPv6LinkLocal}, excludedCIDRs...)
	inbound := map[string]interface{}{
		"type":                  "tun",
		"tag":                   "tun-in",
		"address":               []string{tunIPv4Address, tunIPv6Address},
		"auto_route":            true,
		"stack":                 "system",
		"route_exclude_address": routeExcludeAddresses,
	}
	if platform != "darwin" {
		inbound["interface_name"] = "tun0"
	}
	if platform == "linux" || platform == "windows" {
		inbound["strict_route"] = true
	}
	if platform == "linux" {
		if len(excludedInterfaces) > 0 {
			inbound["exclude_interface"] = excludedInterfaces
		}
		inbound["auto_redirect"] = true
		inbound["iproute2_table_index"] = defaultIPRoute2TableIndex
		inbound["iproute2_rule_index"] = defaultIPRoute2RuleIndex
		inbound["auto_redirect_iproute2_fallback_rule_index"] = defaultFallbackRuleIndex
		inbound["auto_redirect_output_mark"] = fmt.Sprintf("0x%x", defaultAutoRedirectMark)
	}
	return inbound
}

func normalizeTUNAddresses(ipv4Address, ipv6Address string) (string, string, error) {
	if strings.TrimSpace(ipv4Address) == previousDefaultTUNIPv4 {
		ipv4Address = defaultTUNIPv4Address
	}
	if strings.TrimSpace(ipv6Address) == previousDefaultTUNIPv6 {
		ipv6Address = defaultTUNIPv6Address
	}
	normalizedIPv4, err := normalizeTUNAddress(ipv4Address, defaultTUNIPv4Address, false)
	if err != nil {
		return "", "", fmt.Errorf("TUN IPv4 address invalid: %w", err)
	}
	normalizedIPv6, err := normalizeTUNAddress(ipv6Address, defaultTUNIPv6Address, true)
	if err != nil {
		return "", "", fmt.Errorf("TUN IPv6 address invalid: %w", err)
	}
	return normalizedIPv4, normalizedIPv6, nil
}

func normalizeTUNAddress(value, fallback string, ipv6 bool) (string, error) {
	value = strings.TrimSpace(value)
	if value == "" {
		value = fallback
	}
	ip, network, err := net.ParseCIDR(value)
	if err != nil {
		return "", fmt.Errorf("Must use CIDR format")
	}
	ones, bits := network.Mask.Size()
	if ipv6 {
		if bits != net.IPv6len*8 || ip.To4() != nil {
			return "", fmt.Errorf("Must be an IPv6 address")
		}
	} else {
		if bits != net.IPv4len*8 {
			return "", fmt.Errorf("Must be an IPv4 address")
		}
		ip = ip.To4()
		if ip == nil {
			return "", fmt.Errorf("Must be an IPv4 address")
		}
	}
	if ip.IsUnspecified() || ip.IsLoopback() || ip.IsMulticast() {
		return "", fmt.Errorf("Could not use unspecified, return ring or group address")
	}
	if ones < bits && ip.Equal(network.IP) {
		return "", fmt.Errorf("Host address must be filled in, not available")
	}
	if !ipv6 && ones < 31 {
		broadcast := append(net.IP(nil), network.IP...)
		for i := range broadcast {
			broadcast[i] |= ^network.Mask[i]
		}
		if ip.Equal(broadcast) {
			return "", fmt.Errorf("Host address must be filled in on the web section, not available on broadcast address")
		}
	}
	return fmt.Sprintf("%s/%d", ip.String(), ones), nil
}

// Preview 预览生成的配置
func (s *ConfigGeneratorService) Preview(defaultOutbound string) (map[string]interface{}, error) {
	releaseConfigSnapshot := s.store.HoldConfigSnapshot()
	defer releaseConfigSnapshot()
	s.configMu.Lock()
	defer s.configMu.Unlock()

	req, err := s.previewRequest(defaultOutbound)
	if err != nil {
		return nil, err
	}
	previewFile, err := os.CreateTemp(s.paths.DataDir, "config-preview-*.json")
	if err != nil {
		return nil, fmt.Errorf("Failed to create configuration preview file: %w", err)
	}
	previewPath := previewFile.Name()
	if err := previewFile.Close(); err != nil {
		os.Remove(previewPath)
		return nil, fmt.Errorf("Could not close the configuration preview file: %w", err)
	}
	defer os.Remove(previewPath)

	resp, err := s.generateLockedTo(req, previewPath)
	if err != nil {
		return nil, err
	}
	if !resp.Valid {
		message := strings.TrimSpace(resp.Error)
		if message == "" {
			message = "Unknown verification error"
		}
		return nil, fmt.Errorf("Configure preview not verified through sing-box: %s", message)
	}
	return resp.Config, nil
}

func (s *ConfigGeneratorService) previewRequest(defaultOutbound string) (*model.ConfigGenerateRequest, error) {
	stored, err := s.currentGenerateRequest()
	if err != nil {
		return nil, err
	}
	req := *stored
	if defaultOutbound != "" {
		req.DefaultOutbound = defaultOutbound
	}
	return &req, nil
}

// writeConfigFile 写入配置文件
func (s *ConfigGeneratorService) writeConfigFile(path string, config map[string]interface{}) error {
	data, err := json.MarshalIndent(config, "", "  ")
	if err != nil {
		return err
	}
	return os.WriteFile(path, data, 0600)
}

func copyFile(src, dst string) error {
	data, err := os.ReadFile(src)
	if err != nil {
		return err
	}
	return os.WriteFile(dst, data, 0600)
}
