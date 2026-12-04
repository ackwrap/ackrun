package service

import (
	"database/sql"
	"errors"
	"fmt"
	"net/netip"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"unicode/utf8"

	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/store"
)

type SettingsService struct {
	store                    *store.Store
	singbox                  *SingboxService
	configGenerator          modeConfigGenerator
	connectivitySettingsHook func()
	dashboardsDir            string
	mixedInboundMu           sync.Mutex
	generalSettingsMu        sync.Mutex
	geoSourcePreparer        geoSourcePreparer
}

type geoSourcePreparer interface {
	PrepareGeoSource(string) ([]model.GeoAsset, error)
}

type modeConfigGenerator interface {
	ReconcileCurrent() (*model.ConfigGenerateResponse, error)
}

var ErrModeChangeWhileRunning = errors.New("Stop the core before changing the mode")
var ErrConnectivitySettingsInvalid = errors.New("Connectivity speed setup is invalid")
var ErrTrafficBypassSettingsInvalid = errors.New("Invalid traffic bypass settings")
var ErrMixedInboundSettingsInvalid = errors.New("Misted proxy authentication settings are invalid")
var ErrGeoSourceSettingsInvalid = errors.New("Geo Source Settings Invalid")

func NewSettingsService(s *store.Store) *SettingsService {
	return &SettingsService{store: s}
}

func (svc *SettingsService) SetModeDependencies(singbox *SingboxService, generator modeConfigGenerator) {
	svc.singbox = singbox
	svc.configGenerator = generator
}

func (svc *SettingsService) SetConnectivitySettingsHook(hook func()) {
	svc.connectivitySettingsHook = hook
}

func (svc *SettingsService) SetGeoSourcePreparer(preparer geoSourcePreparer) {
	svc.geoSourcePreparer = preparer
}

func (svc *SettingsService) SetDashboardsDir(dir string) {
	svc.dashboardsDir = dir
}

func (svc *SettingsService) GetUpdateSettings() (*model.UpdateSettingsResponse, error) {
	return svc.store.GetUpdateSettings()
}

func (svc *SettingsService) SetUpdateSettings(req *model.UpdateSettings) error {
	req.Acceleration = strings.TrimSpace(req.Acceleration)
	req.CustomMirrorURL = strings.TrimSpace(req.CustomMirrorURL)
	switch req.Acceleration {
	case "", "ghproxy", "ghproxy_vip", "ghfast", "custom":
	default:
		return fmt.Errorf("The update acceleration method is invalid")
	}
	if req.Acceleration == "custom" {
		if req.CustomMirrorURL == "" {
			return fmt.Errorf("Custom Mirror URL cannot be empty")
		}
		if err := validateUpdateURL(req.CustomMirrorURL, "Custom Mirror URL"); err != nil {
			return err
		}
	}
	return svc.store.SetUpdateSettings(req)
}

func (svc *SettingsService) GetTrafficBypassSettings() (*model.TrafficBypassSettings, error) {
	return svc.store.GetTrafficBypassSettings()
}

func (svc *SettingsService) SetTrafficBypassSettings(settings *model.TrafficBypassSettings) error {
	if settings == nil {
		return fmt.Errorf("%w: Settings cannot be empty", ErrTrafficBypassSettingsInvalid)
	}
	normalized := make([]model.TrafficBypassRule, 0, len(settings.Rules))
	seen := make(map[string]bool)
	for _, rule := range settings.Rules {
		rule.Type = strings.TrimSpace(rule.Type)
		rule.Value = strings.TrimSpace(rule.Value)
		rule.Remark = strings.TrimSpace(rule.Remark)
		if utf8.RuneCountInString(rule.Remark) > 200 || strings.ContainsAny(rule.Remark, "\r\n\x00") {
			return fmt.Errorf("%w: The comment must be a single line text within 200 words", ErrTrafficBypassSettingsInvalid)
		}
		if rule.Value == "" {
			continue
		}
		switch rule.Type {
		case "process_name":
			if len(rule.Value) > 255 || strings.ContainsAny(rule.Value, "\r\n\x00") {
				return fmt.Errorf("%w: Process name invalid", ErrTrafficBypassSettingsInvalid)
			}
		case "interface":
			if _, err := normalizeExcludedInterfaces([]string{rule.Value}); err != nil {
				return fmt.Errorf("%w: %v", ErrTrafficBypassSettingsInvalid, err)
			}
		case "ip_cidr", "source_ip_cidr":
			prefix, err := netip.ParsePrefix(rule.Value)
			if err != nil {
				return fmt.Errorf("%w: %s Not valid CIDR", ErrTrafficBypassSettingsInvalid, rule.Value)
			}
			rule.Value = prefix.Masked().String()
		case "domain_suffix":
			rule.Value = strings.ToLower(strings.TrimSuffix(rule.Value, "."))
			if len(rule.Value) > 253 || !regexp.MustCompile(`^[a-z0-9_*.-]+$`).MatchString(rule.Value) {
				return fmt.Errorf("%w: Domain name suffix invalid", ErrTrafficBypassSettingsInvalid)
			}
		default:
			return fmt.Errorf("%w: Unsupported type %s", ErrTrafficBypassSettingsInvalid, rule.Type)
		}
		key := rule.Type + "\x00" + strings.ToLower(rule.Value)
		if !seen[key] {
			seen[key] = true
			normalized = append(normalized, rule)
		}
	}
	settings.Rules = normalized
	if err := svc.saveTrafficBypassSettings(settings); err != nil {
		return err
	}
	logging.Info("settings.traffic_bypass", "Flow exclusion settings updated, rules: %d", len(normalized))
	return nil
}

func validateUpdateURL(value, field string) error {
	parsed, err := url.ParseRequestURI(value)
	if err != nil || (parsed.Scheme != "http" && parsed.Scheme != "https") || parsed.Host == "" {
		return fmt.Errorf("%s  Must be valid http/https URL", field)
	}
	return nil
}

func (svc *SettingsService) GetLogSettings() (*model.LogSettingsResponse, error) {
	return svc.store.GetLogSettings()
}

func (svc *SettingsService) SetLogSettings(req *model.LogSettings) error {
	req.Level = strings.ToLower(strings.TrimSpace(req.Level))
	switch req.Level {
	case "trace", "debug", "info", "warn", "error", "fatal", "panic":
	default:
		return fmt.Errorf("Log Level Invalid")
	}
	if err := svc.store.SetLogSettings(req); err != nil {
		return err
	}
	return nil
}

func (svc *SettingsService) GetConnectivitySettings() (*model.ConnectivitySettings, error) {
	return svc.store.GetConnectivitySettings()
}

func (svc *SettingsService) SetConnectivitySettings(req *model.ConnectivitySettings) error {
	req.TestURL = strings.TrimSpace(req.TestURL)
	if err := validateUpdateURL(req.TestURL, "Connectivity Address"); err != nil {
		return fmt.Errorf("%w: %v", ErrConnectivitySettingsInvalid, err)
	}
	target, err := svc.store.GetConnectivityTargetByURL(req.TestURL)
	if errors.Is(err, sql.ErrNoRows) {
		return fmt.Errorf("%w: Add the URL to the connectivity list first", ErrConnectivitySettingsInvalid)
	}
	if err != nil {
		return err
	}
	if !target.Enabled {
		return fmt.Errorf("%w: Selected connectivity address disabled", ErrConnectivitySettingsInvalid)
	}
	if req.IntervalSeconds < 60 || req.IntervalSeconds > 3600 {
		return fmt.Errorf("%w: Connection interval must be between 60 and 3600 seconds", ErrConnectivitySettingsInvalid)
	}
	if err := svc.store.SetConnectivitySettings(req); err != nil {
		return err
	}
	logging.Info("settings.update", "Connectivity speed measurement settings updated at: %d s", req.IntervalSeconds)
	if svc.connectivitySettingsHook != nil {
		svc.connectivitySettingsHook()
	}
	return nil
}

func (svc *SettingsService) GetNTPSettings() (*model.NTPSettingsResponse, error) {
	return svc.store.GetNTPSettings()
}

func (svc *SettingsService) SetNTPSettings(req *model.NTPSettings) error {
	return svc.store.SetNTPSettings(req)
}

func (svc *SettingsService) GetGeneralSettings() (*model.GeneralSettings, error) {
	settings, err := svc.store.GetGeneralSettings()
	if err != nil {
		return nil, err
	}
	settings.DNSMasqTakeoverSupported = platformSupportsDNSMasqTakeover()
	svc.deviceProtectionStatus(settings)
	return settings, nil
}

func (svc *SettingsService) SetGeneralSettings(req *model.GeneralSettingsRequest) error {
	svc.generalSettingsMu.Lock()
	defer svc.generalSettingsMu.Unlock()
	if req == nil {
		return errors.New("Universal Settings cannot be empty")
	}
	if svc.singbox != nil {
		svc.singbox.networkLifecycleMu.Lock()
		defer svc.singbox.networkLifecycleMu.Unlock()
	}
	previous, err := svc.store.GetGeneralSettings()
	if err != nil {
		return err
	}
	if req.DeviceProtectionEnabled != nil {
		if req.GeoSource != nil || req.AutoStartCore != nil || req.DNSMasqTakeoverEnabled != nil || req.RealIPPingBypassEnabled != nil {
			return errors.New("Save the device protection setting separately")
		}
		return svc.setDeviceProtection(*req.DeviceProtectionEnabled, previous)
	}
	next := *previous
	if req.AutoStartCore != nil {
		next.AutoStartCore = *req.AutoStartCore
	}
	if req.DNSMasqTakeoverEnabled != nil {
		next.DNSMasqTakeoverEnabled = *req.DNSMasqTakeoverEnabled
	}
	if req.RealIPPingBypassEnabled != nil {
		next.RealIPPingBypassEnabled = *req.RealIPPingBypassEnabled
	}
	if req.GeoSource != nil {
		next.GeoSource, err = model.NormalizeGeoSource(*req.GeoSource)
		if err != nil {
			return fmt.Errorf("%w: %v", ErrGeoSourceSettingsInvalid, err)
		}
	}
	geoSourceChanged := previous.GeoSource != next.GeoSource
	takeoverChanged := previous.DNSMasqTakeoverEnabled != next.DNSMasqTakeoverEnabled
	if takeoverChanged && svc.singbox != nil && svc.singbox.IsRunning() {
		return errors.New("Stop the core before changing dnsmasq takeover settings")
	}
	pingBypassChanged := previous.RealIPPingBypassEnabled != next.RealIPPingBypassEnabled
	if pingBypassChanged && svc.singbox != nil && svc.singbox.IsRunning() {
		return errors.New("The Ping direct connection cannot be switched while the core is running, please stop the core")
	}
	var previousAssets, preparedAssets []model.GeoAsset
	if geoSourceChanged {
		if svc.geoSourcePreparer == nil {
			return errors.New("Geo Source Preparation Services Not Available")
		}
		previousAssets, err = svc.store.ListGeoAssets()
		if err != nil {
			return err
		}
		logging.Info("settings.geo_source", "Preparing Geo source: %s", next.GeoSource)
		preparedAssets, err = svc.geoSourcePreparer.PrepareGeoSource(next.GeoSource)
		if err != nil {
			logging.Error("settings.geo_source", "Ready Geo Source %s  Failed: %v", next.GeoSource, err)
			return fmt.Errorf("Toggle Geo source failed, original settings and databases were maintained: %w", err)
		}
		// A successful preparer must supply both databases; nil must not fall
		// through to the ordinary partial-settings path.
		if len(preparedAssets) != 2 {
			return errors.New("Toggle Geo source failed, GeoIP and GeoSite were not ready to complete at the same time")
		}
	}
	if err := svc.store.SetGeneralSettingsWithGeoAssets(&next, preparedAssets); err != nil {
		return err
	}
	logging.Info("settings.update", "Generic settings updated, core automatically activated: %t, dnsmasq takes over: %t, real IP Ping straight-on: %t, Geo Source: %s", next.AutoStartCore, next.DNSMasqTakeoverEnabled, next.RealIPPingBypassEnabled, next.GeoSource)
	if (!takeoverChanged && !pingBypassChanged) || svc.configGenerator == nil || svc.singbox == nil || !svc.singbox.IsInstalledAndConfigured() {
		return nil
	}
	result, err := svc.configGenerator.ReconcileCurrent()
	if err == nil && result != nil && !result.Valid {
		err = fmt.Errorf("Configuration verification failed: %s", result.Error)
	}
	if err == nil {
		return nil
	}
	var rollbackErr error
	if geoSourceChanged {
		rollbackErr = svc.store.RestoreGeneralSettingsWithGeoAssets(previous, previousAssets)
	} else {
		rollbackErr = svc.store.SetGeneralSettings(previous)
	}
	if rollbackErr != nil {
		return fmt.Errorf("Application of network settings failed: %v;rolling settings also failed: %w", err, rollbackErr)
	}
	return fmt.Errorf("Could not apply network settings. Changes were rolled back: %w", err)
}

func (svc *SettingsService) GetMixedInboundSettings() (*model.MixedInboundSettings, error) {
	svc.mixedInboundMu.Lock()
	defer svc.mixedInboundMu.Unlock()
	return svc.store.GetMixedInboundSettings()
}

func (svc *SettingsService) SetMixedInboundSettings(req *model.MixedInboundSettings) error {
	svc.mixedInboundMu.Lock()
	defer svc.mixedInboundMu.Unlock()
	if req == nil {
		return fmt.Errorf("%w: Settings cannot be empty", ErrMixedInboundSettingsInvalid)
	}
	req.Username = strings.TrimSpace(req.Username)
	usernameEmpty := req.Username == ""
	passwordEmpty := req.Password == ""
	if usernameEmpty != passwordEmpty {
		return fmt.Errorf("%w: Username and password must be filled in or emptied at the same time", ErrMixedInboundSettingsInvalid)
	}
	if utf8.RuneCountInString(req.Username) > 64 || strings.ContainsAny(req.Username, "\r\n\x00") {
		return fmt.Errorf("%w: The user name must be a single line text within 64 characters", ErrMixedInboundSettingsInvalid)
	}
	if utf8.RuneCountInString(req.Password) > 128 || strings.ContainsAny(req.Password, "\r\n\x00") {
		return fmt.Errorf("%w: The password must be a single line text within 128 characters", ErrMixedInboundSettingsInvalid)
	}
	previous, err := svc.store.GetMixedInboundSettings()
	if err != nil {
		return err
	}
	if previous.Username == req.Username && previous.Password == req.Password {
		return nil
	}
	if err := svc.store.SetMixedInboundSettings(req); err != nil {
		return err
	}
	logging.Info("settings.mixed_inbound", "Mixed proxy authentication settings updated, authentication enabled: %t", !usernameEmpty)
	if svc.configGenerator == nil {
		return nil
	}
	result, err := svc.configGenerator.ReconcileCurrent()
	if err == nil && result != nil && !result.Valid {
		err = fmt.Errorf("Configuration verification failed: %s", result.Error)
	}
	if err == nil {
		return nil
	}
	if rollbackErr := svc.store.SetMixedInboundSettings(previous); rollbackErr != nil {
		return fmt.Errorf("Could not apply Mixed proxy authentication: %v. Settings rollback also failed: %w", err, rollbackErr)
	}
	if result != nil && result.Valid {
		rollbackResult, rollbackErr := svc.configGenerator.ReconcileCurrent()
		if rollbackErr == nil && rollbackResult != nil && !rollbackResult.Valid {
			rollbackErr = fmt.Errorf("Configuration verification failed: %s", rollbackResult.Error)
		}
		if rollbackErr != nil {
			return fmt.Errorf("Could not apply Mixed proxy authentication: %v. Settings were rolled back, and configuration restoration failed: %w", err, rollbackErr)
		}
	}
	return fmt.Errorf("Could not apply Mixed proxy authentication. Changes were rolled back: %w", err)
}

func (svc *SettingsService) GetDNSSettings() (*model.DNSSettingsResponse, error) {
	return svc.store.GetDNSSettings()
}

func (svc *SettingsService) SetDNSSettings(req *model.DNSSettings) error {
	return svc.store.SetDNSSettings(req)
}

func (svc *SettingsService) GetInboundMode() string {
	return svc.store.GetInboundMode()
}

func (svc *SettingsService) SetInboundMode(mode string) error {
	svc.generalSettingsMu.Lock()
	defer svc.generalSettingsMu.Unlock()
	if svc.singbox != nil {
		svc.singbox.networkLifecycleMu.Lock()
		defer svc.singbox.networkLifecycleMu.Unlock()
	}
	if err := svc.checkDeviceProtectionMode(mode != "mixed"); err != nil {
		return err
	}
	switch mode {
	case "tun", "mixed", "tun_mixed":
	default:
		return fmt.Errorf("Run mode invalid")
	}
	if mode != "mixed" && mobileOS() && (svc.singbox == nil || svc.singbox.mobileVPN == nil) {
		return errNativeMobileVPNRequired
	}
	if mode == "mixed" && mobileOS() && svc.singbox != nil && svc.singbox.mobileVPN != nil {
		return errors.New("Select TUN or TUN + Mixed for the system VPN")
	}
	logging.Info("settings.update", "Toggle running mode: %s,FakeIP: %t", mode, mode != "mixed")
	return svc.setMode(svc.store.GetInboundMode(), mode, svc.store.SetInboundMode)
}

func (svc *SettingsService) GetProxyMode() string {
	return svc.store.GetProxyMode()
}

func (svc *SettingsService) SetProxyMode(mode string) error {
	svc.generalSettingsMu.Lock()
	defer svc.generalSettingsMu.Unlock()
	if svc.singbox != nil {
		svc.singbox.networkLifecycleMu.Lock()
		defer svc.singbox.networkLifecycleMu.Unlock()
	}
	if err := svc.checkDeviceProtectionMode(mode == "rule"); err != nil {
		return err
	}
	switch mode {
	case "rule", "global", "direct":
	default:
		return fmt.Errorf("Proxy Mode Invalid")
	}
	logging.Info("settings.update", "Toggle proxy mode: %s", mode)
	return svc.setMode(svc.store.GetProxyMode(), mode, svc.store.SetProxyMode)
}

func (svc *SettingsService) setMode(previous, next string, persist func(string) error) error {
	if svc.singbox != nil && svc.singbox.IsRunning() {
		return ErrModeChangeWhileRunning
	}
	if previous == next {
		return nil
	}
	if err := persist(next); err != nil {
		return err
	}
	if svc.configGenerator == nil {
		return nil
	}
	result, err := svc.configGenerator.ReconcileCurrent()
	if err == nil && result != nil && !result.Valid {
		err = fmt.Errorf("Configuration verification failed: %s", result.Error)
	}
	if err == nil {
		return nil
	}
	if rollbackErr := persist(previous); rollbackErr != nil {
		return fmt.Errorf("Toggle mode failed: %v;rolling mode failed: %w", err, rollbackErr)
	}
	return fmt.Errorf("Could not change the mode. Changes were rolled back: %w", err)
}

func (svc *SettingsService) GetExperimentalSettings() (*model.ExperimentalSettingsResponse, error) {
	settings, err := svc.store.GetExperimentalSettings()
	if err != nil || settings == nil {
		return settings, err
	}
	if settings.ClashAPIDashboard == "" && settings.ClashAPIExternalUI != "" && svc.dashboardsDir != "" {
		for _, item := range dashboardCatalog {
			if sameDashboardPath(settings.ClashAPIExternalUI, filepath.Join(svc.dashboardsDir, item.ID)) {
				settings.ClashAPIDashboard = item.ID
				break
			}
		}
		if settings.ClashAPIDashboard == "" {
			settings.ClashAPIDashboard = "custom"
		}
	}
	return settings, nil
}

func (svc *SettingsService) SetExperimentalSettings(req *model.ExperimentalSettings) error {
	req.ClashAPIPort = strings.TrimSpace(req.ClashAPIPort)
	if req.ClashAPIPort == "" {
		req.ClashAPIPort = "9090"
	}
	port, err := strconv.Atoi(req.ClashAPIPort)
	if err != nil || port < 1 || port > 65535 {
		return fmt.Errorf("Clash API port must have an integer number between 1-65535")
	}
	existing, err := svc.store.GetExperimentalSettings()
	if err != nil {
		return err
	}
	previous := model.ExperimentalSettings{}
	if existing != nil {
		previous = model.ExperimentalSettings(*existing)
	}
	req.ClashAPIEnabled = true
	req.ClashAPIDashboard = strings.TrimSpace(strings.ToLower(req.ClashAPIDashboard))
	if req.ClashAPIDashboard == "custom" {
		if existing == nil || strings.TrimSpace(existing.ClashAPIExternalUI) == "" {
			return fmt.Errorf("Existing custom control panel configuration does not exist")
		}
		req.ClashAPIExternalUI = existing.ClashAPIExternalUI
		req.ClashAPIExternalUIDownloadURL = existing.ClashAPIExternalUIDownloadURL
	} else if req.ClashAPIDashboard != "" {
		if svc.dashboardsDir == "" || findDashboardCatalogItem(req.ClashAPIDashboard) == nil {
			return fmt.Errorf("Control Panel Selection Invalid")
		}
		if strings.TrimSpace(req.ClashAPISecret) == "" {
			return fmt.Errorf("The external control panel must set the Clash API key")
		}
		dashboardPath := filepath.Join(svc.dashboardsDir, req.ClashAPIDashboard)
		if info, err := os.Stat(filepath.Join(dashboardPath, "index.html")); err != nil || info.IsDir() {
			return fmt.Errorf("The selected control panel has not been installed")
		}
		req.ClashAPIExternalUI = dashboardPath
		req.ClashAPIExternalUIDownloadURL = ""
	} else if strings.TrimSpace(req.ClashAPIExternalUI) != "" {
		req.ClashAPIDashboard = "custom"
	} else if svc.dashboardsDir != "" {
		req.ClashAPIExternalUI = ""
		req.ClashAPIExternalUIDownloadURL = ""
	}
	if err := svc.store.SetExperimentalSettings(req); err != nil {
		return err
	}
	logging.Info("settings.experimental", "Experimental functional settings updated, control panel: %s", req.ClashAPIDashboard)
	if svc.configGenerator == nil {
		return nil
	}
	result, err := svc.configGenerator.ReconcileCurrent()
	if err == nil && result != nil && !result.Valid {
		err = fmt.Errorf("Configuration verification failed: %s", result.Error)
	}
	if err == nil {
		return nil
	}
	if rollbackErr := svc.store.SetExperimentalSettings(&previous); rollbackErr != nil {
		return fmt.Errorf("Failed to apply experimental functionality settings: %v;rolling settings also failed: %w", err, rollbackErr)
	}
	if result != nil && result.Valid {
		rollbackResult, rollbackErr := svc.configGenerator.ReconcileCurrent()
		if rollbackErr == nil && rollbackResult != nil && !rollbackResult.Valid {
			rollbackErr = fmt.Errorf("Configuration verification failed: %s", rollbackResult.Error)
		}
		if rollbackErr != nil {
			return fmt.Errorf("Failed to apply experimental functionality settings: %v; settings rolled back but configuration failed: %w", err, rollbackErr)
		}
	}
	return fmt.Errorf("Could not apply experimental settings. Changes were rolled back: %w", err)
}

func (svc *SettingsService) ListNodeFilters() ([]model.NodeFilter, error) {
	return svc.store.ListNodeFilters()
}

func (svc *SettingsService) CreateNodeFilter(req *model.NodeFilterRequest) (*model.NodeFilter, error) {
	if err := validateNodeFilter(req); err != nil {
		return nil, err
	}
	return svc.store.CreateNodeFilter(req)
}

func (svc *SettingsService) UpdateNodeFilter(id int64, req *model.NodeFilterRequest) (*model.NodeFilter, error) {
	if err := validateNodeFilter(req); err != nil {
		return nil, err
	}
	item, err := svc.store.UpdateNodeFilter(id, req)
	if err != nil {
		return nil, err
	}
	if item == nil {
		return nil, fmt.Errorf("node filter not found")
	}
	return item, nil
}

func (svc *SettingsService) DeleteNodeFilter(id int64) (*model.ActionResponse, error) {
	if err := svc.store.DeleteNodeFilter(id); err != nil {
		return nil, err
	}
	return &model.ActionResponse{Success: true, Message: "node filter deleted"}, nil
}

func validateNodeFilter(req *model.NodeFilterRequest) error {
	req.Name = strings.TrimSpace(req.Name)
	req.Target = strings.TrimSpace(req.Target)
	req.Pattern = strings.TrimSpace(req.Pattern)
	if req.Name == "" {
		return fmt.Errorf("filter name is required")
	}
	switch req.Target {
	case "all", "name", "type", "server", "raw", "raw_json":
	default:
		return fmt.Errorf("filter target must be all, name, type, server, raw, or raw_json")
	}
	if req.Pattern == "" {
		return fmt.Errorf("filter pattern is required")
	}
	if _, err := regexp.Compile(req.Pattern); err != nil {
		return fmt.Errorf("invalid regex pattern: %w", err)
	}
	return nil
}
