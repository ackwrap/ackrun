package service

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"time"

	"github.com/ackwrap/ackrun/internal/logging"
)

const legacyUpdateProxyInboundTag = "ackwrap-update-in"

func singboxSupportsCertificateProvider(version string) bool {
	parsed, _ := parseSingboxVersion(version)
	return parsed[0] > 1 || parsed[0] == 1 && parsed[1] >= 14
}

func migrateInlineACMEConfig(data []byte, version string) ([]byte, int, error) {
	if !singboxSupportsCertificateProvider(version) {
		return data, 0, nil
	}

	var config map[string]interface{}
	if err := json.Unmarshal(data, &config); err != nil {
		return nil, 0, fmt.Errorf("Parsing configuration failed: %w", err)
	}
	migrated := migrateInlineACME(config)
	if migrated == 0 {
		return data, 0, nil
	}

	result, err := json.MarshalIndent(config, "", "  ")
	if err != nil {
		return nil, 0, fmt.Errorf("Sequenced migration configuration failed: %w", err)
	}
	return result, migrated, nil
}

func migrateManagedConfigData(data []byte) ([]byte, int, error) {
	var config map[string]interface{}
	if err := json.Unmarshal(data, &config); err != nil {
		return nil, 0, fmt.Errorf("Parsing configuration failed: %w", err)
	}
	if config == nil {
		return nil, 0, fmt.Errorf("The active configuration must be a JSON object, not a nuld")
	}
	migrated, err := migrateManagedConfig(config)
	if err != nil {
		return nil, 0, err
	}
	if migrated == 0 {
		return data, 0, nil
	}
	result, err := json.MarshalIndent(config, "", "  ")
	if err != nil {
		return nil, 0, fmt.Errorf("Sequencing Ackwrap configuration migration failed: %w", err)
	}
	return result, migrated, nil
}

func migrateManagedConfig(config map[string]interface{}) (int, error) {
	migrated := 0
	var inbounds []interface{}
	if rawInbounds, exists := config["inbounds"]; exists {
		var ok bool
		inbounds, ok = rawInbounds.([]interface{})
		if !ok {
			return 0, fmt.Errorf("Activity configuration is invalid inbounds format, cannot execute Ackwrap configuration migration")
		}
	}
	var outbounds []interface{}
	if rawOutbounds, exists := config["outbounds"]; exists {
		var ok bool
		outbounds, ok = rawOutbounds.([]interface{})
		if !ok {
			return 0, fmt.Errorf("Active configuration outbounds format invalid, unable to execute Ackwrap configuration migration")
		}
	}
	if !hasTaggedConfigItem(outbounds, "direct") {
		outbounds = append(outbounds, map[string]interface{}{"type": "direct", "tag": "direct"})
		migrated++
	}
	if !hasTaggedConfigItem(outbounds, "proxy") {
		outbounds = append(outbounds, map[string]interface{}{
			"type": "selector", "tag": "proxy", "outbounds": []interface{}{"direct"},
		})
		migrated++
	} else if proxyOutbound := taggedConfigItem(outbounds, "proxy"); proxyOutbound["type"] == "selector" || proxyOutbound["type"] == "urltest" {
		members, exists := proxyOutbound["outbounds"]
		memberCount, valid := configStringListLength(members)
		if exists && !valid {
			return 0, fmt.Errorf("The active configuration program outbound member format is invalid and cannot execute the Ackwrap configuration migration")
		}
		if !exists || memberCount == 0 {
			outbounds = replaceTaggedConfigItem(outbounds, "proxy", map[string]interface{}{
				"type": "selector", "tag": "proxy", "outbounds": []interface{}{"direct"},
			})
			migrated++
		}
	}
	config["outbounds"] = outbounds

	var route map[string]interface{}
	if rawRoute, exists := config["route"]; exists {
		var ok bool
		route, ok = rawRoute.(map[string]interface{})
		if !ok {
			return 0, fmt.Errorf("Active configuration route format is invalid, cannot execute the Ackwrap configuration migration")
		}
	} else {
		route = make(map[string]interface{})
		config["route"] = route
		migrated++
	}
	managedTUNConfig := hasTUNInbound(inbounds) && isAckwrapManagedConfig(config, inbounds, route)
	if managedTUNConfig {
		if _, exists := route["auto_detect_interface"]; !exists {
			route["auto_detect_interface"] = true
			migrated++
		}
		migrated += migrateAckwrapTUNInbounds(inbounds, runtime.GOOS)
	}

	filteredInbounds := make([]interface{}, 0, len(inbounds))
	inboundsChanged := false
	for _, rawInbound := range inbounds {
		inbound, ok := rawInbound.(map[string]interface{})
		if ok && inbound["tag"] == legacyUpdateProxyInboundTag {
			inboundsChanged = true
			migrated++
			continue
		}
		filteredInbounds = append(filteredInbounds, rawInbound)
	}
	if inboundsChanged {
		inbounds = filteredInbounds
		config["inbounds"] = inbounds
	}
	var rules []interface{}
	if rawRules, exists := route["rules"]; exists {
		var ok bool
		rules, ok = rawRules.([]interface{})
		if !ok {
			return 0, fmt.Errorf("The active configuration route.rules format is not valid and the Ackwrap configuration migration cannot be executed")
		}
	}
	filteredRules := make([]interface{}, 0, len(rules))
	for _, rawRule := range rules {
		rule, ok := rawRule.(map[string]interface{})
		if ok && stringListContains(rule["inbound"], legacyUpdateProxyInboundTag) {
			migrated++
			continue
		}
		filteredRules = append(filteredRules, rawRule)
	}
	if len(filteredRules) != len(rules) {
		rules = filteredRules
		route["rules"] = rules
	}
	scopedRules := make([]interface{}, 0, len(rules)+1)
	processRulesChanged := false
	for _, rawRule := range rules {
		rule, ok := rawRule.(map[string]interface{})
		if !ok || !isPlainProcessBypass(rule) || rule["outbound"] != "direct" || rule["inbound"] != nil {
			scopedRules = append(scopedRules, rawRule)
			continue
		}
		ackwrapNames, otherNames := splitAckwrapProcessNames(rule["process_name"])
		if len(ackwrapNames) == 0 {
			scopedRules = append(scopedRules, rawRule)
			continue
		}
		if len(otherNames) == 0 {
			rule["process_name"] = ackwrapNames
			rule["inbound"] = []interface{}{"tun-in"}
			scopedRules = append(scopedRules, rule)
		} else {
			scopedRule := make(map[string]interface{}, len(rule)+1)
			for key, value := range rule {
				scopedRule[key] = value
			}
			scopedRule["process_name"] = ackwrapNames
			scopedRule["inbound"] = []interface{}{"tun-in"}
			rule["process_name"] = otherNames
			scopedRules = append(scopedRules, scopedRule, rule)
		}
		processRulesChanged = true
		migrated++
	}
	if processRulesChanged {
		rules = scopedRules
		route["rules"] = rules
	}
	if managedTUNConfig {
		var bypassMigrated int
		rules, bypassMigrated = migrateAckwrapProcessBypassRules(rules)
		if bypassMigrated > 0 {
			route["rules"] = rules
			migrated += bypassMigrated
		}
		if hasFakeIPDNSServer(config) {
			var resolveMigrated int
			rules, resolveMigrated = migrateFakeIPICMPResolveRule(rules)
			if resolveMigrated > 0 {
				route["rules"] = rules
				migrated += resolveMigrated
			}
		}
	}
	return migrated, nil
}

func hasFakeIPDNSServer(config map[string]interface{}) bool {
	dnsConfig, ok := config["dns"].(map[string]interface{})
	if !ok {
		return false
	}
	servers, ok := dnsConfig["servers"].([]interface{})
	if !ok {
		return false
	}
	for _, rawServer := range servers {
		server, ok := rawServer.(map[string]interface{})
		if ok && server["type"] == "fakeip" {
			return true
		}
	}
	return false
}

// A device whitelist can sniff its own traffic before the device's fixed
// route. Only the unscoped sniff separates global bypass and ICMP rules.
func isGlobalSniff(rule map[string]any) bool {
	return len(rule) == 1 && rule["action"] == "sniff"
}

func migrateFakeIPICMPResolveRule(rules []interface{}) ([]interface{}, int) {
	sniffIndex := -1
	managedResolveIndexes := make([]int, 0, 1)
	for index, rawRule := range rules {
		rule, ok := rawRule.(map[string]interface{})
		if !ok {
			continue
		}
		if sniffIndex == -1 && isGlobalSniff(rule) {
			sniffIndex = index
		}
		if rule["action"] == "resolve" && stringListEquals(rule["network"], "icmp") && stringListEquals(rule["inbound"], "tun-in") {
			if len(rule) != 3 {
				return rules, 0
			}
			managedResolveIndexes = append(managedResolveIndexes, index)
		}
	}
	if sniffIndex < 0 {
		return rules, 0
	}
	targetIndex := sniffIndex + 1
	if len(managedResolveIndexes) == 1 && managedResolveIndexes[0] == targetIndex {
		return rules, 0
	}
	managedResolveSet := make(map[int]bool, len(managedResolveIndexes))
	for _, index := range managedResolveIndexes {
		managedResolveSet[index] = true
	}
	filteredRules := make([]interface{}, 0, len(rules)+1)
	for index, rawRule := range rules {
		if managedResolveSet[index] {
			continue
		}
		filteredRules = append(filteredRules, rawRule)
	}
	targetIndex = 0
	for index, rawRule := range filteredRules {
		rule, ok := rawRule.(map[string]interface{})
		if ok && isGlobalSniff(rule) {
			targetIndex = index + 1
			break
		}
	}
	resolveRule := map[string]interface{}{
		"inbound": []interface{}{"tun-in"},
		"network": []interface{}{"icmp"},
		"action":  "resolve",
	}
	result := make([]interface{}, 0, len(filteredRules)+1)
	result = append(result, filteredRules[:targetIndex]...)
	result = append(result, resolveRule)
	result = append(result, filteredRules[targetIndex:]...)
	return result, 1
}

func migrateAckwrapProcessBypassRules(rules []interface{}) ([]interface{}, int) {
	var lateDNS, lateBypass []interface{}
	ordered := make([]interface{}, 0, len(rules))
	firstSniff, firstInterception := -1, -1
	migrated := 0
	for _, rawRule := range rules {
		rule, _ := rawRule.(map[string]interface{})
		isGlobalDNS := len(rule) == 2 && rule["action"] == "hijack-dns" &&
			(configNumber(rule["port"]) == 53 || rule["inbound"] == dnsInboundTag || stringListEquals(rule["inbound"], dnsInboundTag))
		if isGlobalDNS && firstInterception >= 0 {
			lateDNS = append(lateDNS, rawRule)
			continue
		}
		if isGlobalSniff(rule) && firstSniff < 0 {
			firstSniff = len(ordered)
			if firstInterception < 0 {
				firstInterception = firstSniff
			}
		}
		ackwrapNames, _ := splitAckwrapProcessNames(rule["process_name"])
		if len(ackwrapNames) > 0 && isPlainProcessBypass(rule) && stringListEquals(rule["inbound"], "tun-in") {
			if rule["action"] != "bypass" {
				rule["action"] = "bypass"
				migrated++
			}
			if firstInterception < 0 {
				firstInterception = len(ordered)
			}
			if firstSniff >= 0 {
				lateBypass = append(lateBypass, rawRule)
				continue
			}
		}
		ordered = append(ordered, rawRule)
	}
	if len(lateDNS) == 0 && len(lateBypass) == 0 {
		return rules, migrated
	}
	// Correct legacy bypasses after sniff, not the relative order of valid
	// rules before it (in particular device routing and device DNS).
	if len(lateBypass) > 0 {
		ordered = slices.Insert(ordered, firstSniff, lateBypass...)
	}
	if len(lateDNS) > 0 {
		ordered = slices.Insert(ordered, firstInterception, lateDNS...)
	}
	return ordered, migrated + 1
}

func isPlainProcessBypass(rule map[string]interface{}) bool {
	if rule["process_name"] == nil {
		return false
	}
	for key := range rule {
		switch key {
		case "process_name", "action", "inbound", "outbound":
		default:
			return false
		}
	}
	action, outbound := rule["action"], rule["outbound"]
	switch action {
	case nil, "", "route":
		return outbound == "direct"
	case "bypass":
		return outbound == nil || outbound == "" || outbound == "direct"
	default:
		return false
	}
}

func hasTUNInbound(inbounds []interface{}) bool {
	for _, rawInbound := range inbounds {
		if inbound, ok := rawInbound.(map[string]interface{}); ok && inbound["type"] == "tun" {
			return true
		}
	}
	return false
}

func isAckwrapManagedConfig(config map[string]interface{}, inbounds []interface{}, route map[string]interface{}) bool {
	if route["default_http_client"] == defaultRuleSetHTTPClientTag {
		return true
	}
	if httpClients, ok := config["http_clients"].([]interface{}); ok && hasTaggedConfigItem(httpClients, defaultRuleSetHTTPClientTag) {
		return true
	}
	for _, rawInbound := range inbounds {
		inbound, ok := rawInbound.(map[string]interface{})
		if ok && inbound["type"] == "tun" && inbound["tag"] == "tun-in" && inbound["interface_name"] == "tun0" && hasDefaultTUNIPv4Address(inbound["address"]) {
			return true
		}
	}
	return false
}

func migrateAckwrapTUNInbounds(inbounds []interface{}, platform string) int {
	migrated := 0
	for _, rawInbound := range inbounds {
		inbound, ok := rawInbound.(map[string]interface{})
		if !ok || inbound["type"] != "tun" || inbound["tag"] != "tun-in" {
			continue
		}
		if _, exists := inbound["auto_route"]; !exists {
			inbound["auto_route"] = true
			migrated++
		}
		if inbound["interface_name"] == "tun0" {
			if (platform == "darwin" || platform == "windows") && inbound["stack"] == "system" && inbound["auto_route"] == true {
				if _, exists := inbound["exclude_interface"]; exists {
					delete(inbound, "exclude_interface")
					migrated++
				}
			}
			if platform == "darwin" {
				delete(inbound, "interface_name")
				delete(inbound, "strict_route") // Old generated macOS configs carried an ineffective default.
				migrated++
			}
		}
		if _, exists := inbound["strict_route"]; !exists && (platform == "linux" || platform == "windows") {
			inbound["strict_route"] = true
			migrated++
		}
		if addresses, changed := migrateDefaultTUNAddresses(inbound["address"]); changed {
			inbound["address"] = addresses
			migrated++
		}
		if hasDefaultTUNIPv4Address(inbound["address"]) && !stringListHasIPv6(inbound["address"]) {
			inbound["address"] = appendStringList(inbound["address"], defaultTUNIPv6Address)
			migrated++
		}
		if inbound["auto_route"] == true {
			if deduplicated, changed := deduplicateStringList(inbound["route_exclude_address"]); changed {
				inbound["route_exclude_address"] = deduplicated
				migrated++
			}
			for _, address := range []string{defaultTUNIPv4LinkLocal, defaultTUNIPv6LinkLocal} {
				if !stringListContains(inbound["route_exclude_address"], address) {
					inbound["route_exclude_address"] = appendStringList(inbound["route_exclude_address"], address)
					migrated++
				}
			}
		}
		if platform == "linux" {
			if inbound["auto_route"] == true {
				if _, exists := inbound["auto_redirect"]; !exists {
					inbound["auto_redirect"] = true
					migrated++
				}
			}
			if inbound["auto_redirect"] == true {
				if _, exists := inbound["auto_redirect_output_mark"]; !exists {
					inbound["auto_redirect_output_mark"] = fmt.Sprintf("0x%x", defaultAutoRedirectMark)
					migrated++
				}
			}
		}
	}
	return migrated
}

func hasDefaultTUNIPv4Address(value interface{}) bool {
	return stringListContains(value, defaultTUNIPv4Address) || stringListContains(value, legacyDefaultTUNIPv4Address) || stringListContains(value, previousDefaultTUNIPv4)
}

func migrateDefaultTUNAddresses(value interface{}) (interface{}, bool) {
	changed := false
	replace := func(address string) string {
		switch address {
		case previousDefaultTUNIPv4:
			changed = true
			return defaultTUNIPv4Address
		case previousDefaultTUNIPv6:
			changed = true
			return defaultTUNIPv6Address
		default:
			return address
		}
	}
	switch addresses := value.(type) {
	case []string:
		migrated := append([]string(nil), addresses...)
		for i, address := range migrated {
			migrated[i] = replace(address)
		}
		return migrated, changed
	case []interface{}:
		migrated := append([]interface{}(nil), addresses...)
		for i, rawAddress := range migrated {
			if address, ok := rawAddress.(string); ok {
				migrated[i] = replace(address)
			}
		}
		return migrated, changed
	default:
		return value, false
	}
}

func stringListHasIPv6(value interface{}) bool {
	var values []interface{}
	switch typed := value.(type) {
	case []interface{}:
		values = typed
	case []string:
		values = make([]interface{}, 0, len(typed))
		for _, item := range typed {
			values = append(values, item)
		}
	default:
		return false
	}
	for _, value := range values {
		if address, ok := value.(string); ok && strings.Contains(address, ":") {
			return true
		}
	}
	return false
}

func appendStringList(value interface{}, item string) interface{} {
	switch values := value.(type) {
	case []interface{}:
		return append(values, item)
	case []string:
		return append(values, item)
	default:
		return []interface{}{item}
	}
}

func deduplicateStringList(value interface{}) (interface{}, bool) {
	seen := make(map[string]bool)
	switch items := value.(type) {
	case []string:
		result := make([]string, 0, len(items))
		for _, item := range items {
			if seen[item] {
				continue
			}
			seen[item] = true
			result = append(result, item)
		}
		return result, len(result) != len(items)
	case []interface{}:
		result := make([]interface{}, 0, len(items))
		changed := false
		for _, item := range items {
			text, ok := item.(string)
			if ok && seen[text] {
				changed = true
				continue
			}
			if ok {
				seen[text] = true
			}
			result = append(result, item)
		}
		return result, changed
	default:
		return value, false
	}
}

func splitAckwrapProcessNames(value interface{}) ([]interface{}, []interface{}) {
	var values []interface{}
	switch typed := value.(type) {
	case []interface{}:
		values = typed
	case []string:
		values = make([]interface{}, 0, len(typed))
		for _, item := range typed {
			values = append(values, item)
		}
	default:
		return nil, nil
	}
	ackwrapNames := make([]interface{}, 0, len(values))
	otherNames := make([]interface{}, 0, len(values))
	for _, value := range values {
		name, ok := value.(string)
		if ok && (strings.EqualFold(name, "ackwrap") || strings.EqualFold(name, "ackwrap.exe")) {
			ackwrapNames = append(ackwrapNames, value)
			continue
		}
		otherNames = append(otherNames, value)
	}
	return ackwrapNames, otherNames
}

func hasTaggedConfigItem(items []interface{}, tag string) bool {
	return taggedConfigItem(items, tag) != nil
}

func taggedConfigItem(items []interface{}, tag string) map[string]interface{} {
	for _, rawItem := range items {
		if item, ok := rawItem.(map[string]interface{}); ok && item["tag"] == tag {
			return item
		}
	}
	return nil
}

func replaceTaggedConfigItem(items []interface{}, tag string, replacement map[string]interface{}) []interface{} {
	for index, rawItem := range items {
		if item, ok := rawItem.(map[string]interface{}); ok && item["tag"] == tag {
			items[index] = replacement
			break
		}
	}
	return items
}

func configStringListLength(value interface{}) (int, bool) {
	switch values := value.(type) {
	case []interface{}:
		for _, value := range values {
			if _, ok := value.(string); !ok {
				return 0, false
			}
		}
		return len(values), true
	case []string:
		return len(values), true
	default:
		return 0, false
	}
}

func configNumber(value interface{}) int {
	switch number := value.(type) {
	case float64:
		return int(number)
	case int:
		return number
	default:
		return 0
	}
}

func stringListContains(value interface{}, expected string) bool {
	switch values := value.(type) {
	case []interface{}:
		for _, value := range values {
			if value == expected {
				return true
			}
		}
	case []string:
		for _, value := range values {
			if value == expected {
				return true
			}
		}
	}
	return false
}

func stringListEquals(value interface{}, expected string) bool {
	switch values := value.(type) {
	case []interface{}:
		return len(values) == 1 && values[0] == expected
	case []string:
		return len(values) == 1 && values[0] == expected
	default:
		return false
	}
}

func migrateInlineACME(config map[string]interface{}) int {
	inbounds, ok := config["inbounds"].([]interface{})
	if !ok {
		return 0
	}

	migrated := 0
	for _, rawInbound := range inbounds {
		inbound, ok := rawInbound.(map[string]interface{})
		if !ok {
			continue
		}
		tlsOptions, ok := inbound["tls"].(map[string]interface{})
		if !ok {
			continue
		}
		rawACME, exists := tlsOptions["acme"]
		if !exists {
			continue
		}

		if hasCertificateProvider(tlsOptions["certificate_provider"]) {
			delete(tlsOptions, "acme")
			migrated++
			continue
		}

		acme, ok := rawACME.(map[string]interface{})
		if !ok {
			continue
		}
		if !hasACMEDomain(acme["domain"]) {
			delete(tlsOptions, "acme")
			migrated++
			continue
		}

		provider := make(map[string]interface{}, len(acme)+1)
		for key, value := range acme {
			provider[key] = value
		}
		provider["type"] = "acme"
		tlsOptions["certificate_provider"] = provider
		delete(tlsOptions, "acme")
		migrated++
	}
	return migrated
}

func hasCertificateProvider(value interface{}) bool {
	switch provider := value.(type) {
	case string:
		return strings.TrimSpace(provider) != ""
	case map[string]interface{}:
		return len(provider) > 0
	default:
		return false
	}
}

func hasACMEDomain(value interface{}) bool {
	switch domains := value.(type) {
	case string:
		return strings.TrimSpace(domains) != ""
	case []interface{}:
		for _, domain := range domains {
			if value, ok := domain.(string); ok && strings.TrimSpace(value) != "" {
				return true
			}
		}
	case []string:
		for _, domain := range domains {
			if strings.TrimSpace(domain) != "" {
				return true
			}
		}
	}
	return false
}

// MigrateCompatibility upgrades deprecated fields for the linked core.
func (svc *ConfigService) MigrateCompatibility(version string) (bool, error) {
	configFileMu.Lock()
	defer configFileMu.Unlock()

	if version == "" {
		version = linkedCoreVersion()
	}
	configPath, exists, err := svc.paths.ActiveConfigPath()
	if err != nil {
		return false, fmt.Errorf("Could not access the active configuration: %w", err)
	}
	if !exists {
		return false, nil
	}
	permissionsUpdated := false
	if info, err := os.Stat(configPath); err != nil {
		return false, fmt.Errorf("Could not check permissions on the active configuration: %w", err)
	} else if info.Mode().Perm() != 0600 {
		if err := os.Chmod(configPath, 0600); err != nil {
			return false, fmt.Errorf("Protection activity configuration failed: %w", err)
		}
		permissionsUpdated = true
	}

	data, err := os.ReadFile(configPath)
	if err != nil {
		return false, fmt.Errorf("Reading activity configuration failed: %w", err)
	}
	migratedData, migrated, err := migrateCoreCompatibilityData(data, version)
	if err != nil {
		return false, err
	}
	if migrated == 0 {
		return permissionsUpdated, nil
	}

	stagedFile, err := os.CreateTemp(filepath.Dir(configPath), ".ackwrap-config-migration-*.tmp")
	if err != nil {
		return false, fmt.Errorf("Could not create a temporary configuration migration file: %w", err)
	}
	stagedPath := stagedFile.Name()
	defer os.Remove(stagedPath)
	if _, err := stagedFile.Write(migratedData); err != nil {
		stagedFile.Close()
		return false, fmt.Errorf("Failed to write to configuration migration suspense file: %w", err)
	}
	if err := stagedFile.Close(); err != nil {
		return false, fmt.Errorf("Could not close the configuration migration file: %w", err)
	}
	if err := svc.validateFile(stagedPath); err != nil {
		return false, fmt.Errorf("Organisation %w", err)
	}

	if _, _, err := ensureDailyConfigBackup(svc.paths, svc.store, configPath, time.Now()); err != nil {
		return false, fmt.Errorf("Could not back up the configuration before migration: %w", err)
	}
	if err := atomicReplaceFile(stagedPath, configPath); err != nil {
		return false, fmt.Errorf("Application of configuration migration failed and the old configuration remained unchanged: %w", err)
	}

	logging.Info("config.migrate", "Completed %d  Activity configuration compatible migration, core version: %s", migrated, version)
	return true, nil
}
