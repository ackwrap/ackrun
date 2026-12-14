package service

import (
	"encoding/json"
	"errors"
	"fmt"
	"maps"
	"net/netip"
	"os"
	"path/filepath"
	"reflect"
	"slices"
	"strings"

	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/sagernet/sing-box/option"
)

var protectedConfigKeys = []string{"route", "dns", "outbounds", "endpoints"}

// Used only to prove that a legacy file already contains the managed policy.
// A mismatch is never repaired from the mutable rule editor at startup.
func (g *ConfigGeneratorService) protectedConfigSections(defaultOutbound string) (map[string]interface{}, error) {
	if err := g.validateDevicePolicies(); err != nil {
		return nil, err
	}
	route, err := g.generateRoute(defaultOutbound)
	if err != nil {
		return nil, err
	}
	final, _ := route["final"].(string)
	dns, err := g.generateDNSFromDatabase(final)
	if err != nil {
		return nil, err
	}
	required, err := g.dnsRequiresUsableProxy(final)
	if err != nil {
		return nil, err
	}
	outbounds, endpoints, err := g.generateOutbounds(required)
	if err != nil {
		return nil, err
	}
	expected := map[string]interface{}{"route": route, "dns": dns, "outbounds": outbounds}
	if len(endpoints) > 0 {
		expected["endpoints"] = endpoints
	}
	// Normalize typed slices and numbers to the representation of decoded JSON.
	data, err := json.Marshal(expected)
	if err != nil {
		return nil, err
	}
	var normalized map[string]interface{}
	if err := json.Unmarshal(data, &normalized); err != nil {
		return nil, err
	}
	return normalized, nil
}

// Old versions saved the last valid preview even when it was never
// applied. Recover the actual listener and TUN addresses from active bytes.
func recoverLegacyInbounds(data []byte, req *model.ConfigGenerateRequest) error {
	var config struct {
		Inbounds []struct {
			Type    string          `json:"type"`
			Tag     string          `json:"tag"`
			Listen  string          `json:"listen"`
			Port    int             `json:"listen_port"`
			Address json.RawMessage `json:"address"`
		} `json:"inbounds"`
	}
	invalid := errors.New("cannot verify legacy inbound settings, review and reload the selected configuration")
	if err := json.Unmarshal(data, &config); err != nil {
		return invalid
	}
	var tun, mixed bool
	req.InboundListen, req.InboundPort = defaultMixedListenAddress(), model.DefaultMixedInboundPort
	for _, in := range config.Inbounds {
		switch in.Type {
		case "mixed":
			if mixed || in.Tag != "mixed-in" || in.Listen == "" || in.Port < 1 || in.Port > 65535 {
				return invalid
			}
			req.InboundListen, req.InboundPort = in.Listen, in.Port
			mixed = true
		case "tun":
			if tun || in.Tag != "tun-in" {
				return invalid
			}
			var addresses []string
			if err := json.Unmarshal(in.Address, &addresses); err != nil || len(addresses) != 2 {
				return invalid
			}
			req.TUNIPv4Address, req.TUNIPv6Address = "", ""
			for _, value := range addresses {
				prefix, err := netip.ParsePrefix(value)
				if err != nil {
					return invalid
				}
				if prefix.Addr().Is4() {
					req.TUNIPv4Address = value
				} else {
					req.TUNIPv6Address = value
				}
			}
			if req.TUNIPv4Address == "" || req.TUNIPv6Address == "" {
				return invalid
			}
			tun = true
		}
	}
	if !tun {
		return invalid
	}
	return nil
}

func (svc *SingboxService) adoptLegacyProtectedConfig(snapshot *coreConfigSnapshot) error {
	if snapshot.Manifest != nil || svc.store == nil || svc.deviceProtection == nil {
		return nil
	}
	settings, err := svc.store.GetGeneralSettings()
	if err != nil {
		return err
	}
	if !settings.DeviceProtectionEnabled {
		return nil
	}
	release := svc.store.HoldConfigSnapshot()
	defer release()
	policy, err := captureCoreRoutingPolicy(svc.store)
	if err != nil {
		return err
	}
	g := NewConfigGeneratorService(svc.store, svc.paths, svc).withRoutingPolicy(policy)
	request, err := g.currentGenerateRequest()
	if err != nil {
		return err
	}
	if err := recoverLegacyInbounds(snapshot.Data, request); err != nil {
		return err
	}
	expected, err := g.protectedConfigSections(request.DefaultOutbound)
	if err != nil {
		return fmt.Errorf("The old configuration cannot verify the device policy. Please recreate and reload: %w", err)
	}
	var actual map[string]interface{}
	if err := json.Unmarshal(snapshot.Data, &actual); err != nil {
		return err
	}
	for _, key := range protectedConfigKeys {
		if reflect.DeepEqual(actual[key], expected[key]) {
			continue
		}
		if key == "route" {
			match, err := g.matchesLegacyProtectedRoute(actual[key], expected[key])
			if err != nil {
				return err
			}
			if match {
				continue
			}
		}
		return fmt.Errorf("The existing configuration's %s differs from the managed policy. The original configuration and protection were retained. Regenerate and reload the configuration", key)
	}
	devices, err := g.deviceRules()
	if err != nil {
		return err
	}
	sources, err := protectedDeviceSources(devices)
	if err != nil {
		return err
	}
	persisted, err := svc.deviceProtection.Sources()
	if err != nil {
		return err
	}
	if !reflect.DeepEqual(persisted, sources) {
		return fmt.Errorf("The old configuration is not consistent with the persistent leak range, please recreate and reload")
	}
	if _, macs := splitDeviceSources(sources); len(macs) > 0 {
		inbounds, err := g.generateInbounds(request.InboundListen, request.InboundPort, request.TUNIPv4Address, request.TUNIPv6Address)
		if err != nil {
			return err
		}
		want, _ := json.Marshal(inbounds)
		got, _ := json.Marshal(actual["inbounds"])
		var expected, actual interface{}
		if json.Unmarshal(want, &expected) != nil || json.Unmarshal(got, &actual) != nil || !reflect.DeepEqual(actual, expected) {
			return fmt.Errorf("The access to the old MAC device configuration cannot be verified, please recreate and reload")
		}
	}
	snapshot.Manifest = &coreConfigManifest{
		Digest: coreConfigDigest(snapshot.Data), Policy: policy, Request: *request, Sources: sources,
		Legacy: true,
	}
	logging.Info("device_protection.config", "Checked for old configurations to contain existing %d  Scope of controlled equipment", len(sources))
	return nil
}

// Compare against the former generator without rewriting the file or the
// snapshot. Only the default process names and equivalent managed URLs can
// differ; rule order, device/DNS actions, custom rules and outbounds still
// need to match exactly. Never infer a policy from a different draft.
func (g *ConfigGeneratorService) matchesLegacyProtectedRoute(actual, expected any) (bool, error) {
	old, ok := actual.(map[string]any)
	want, wantOK := expected.(map[string]any)
	if !ok || !wantOK || old["default_http_client"] != defaultRuleSetHTTPClientTag {
		return false, nil
	}
	settings, err := g.store.GetTrafficBypassSettings()
	if err != nil {
		return false, fmt.Errorf("Read the flow exclusion settings of the old configuration: %w", err)
	}
	custom, _, _, _, _ := trafficBypassValues(settings)
	executable, _ := os.Executable()
	defaults := defaultBypassProcessNames(executable)
	currentNames := appendUniqueStrings(slices.Clone(defaults), custom...)
	oldNames := slices.Clone(defaults)
	if binary := strings.TrimSpace(g.paths.BinaryPath); binary != "" {
		oldNames = appendUniqueStrings(oldNames, filepath.Base(binary))
	}
	oldNames = appendUniqueStrings(oldNames, custom...)

	normalized := maps.Clone(old)
	normalized["rules"] = normalizeLegacyManagedRules(old["rules"], want["rules"], oldNames, currentNames)
	normalized["rule_set"] = normalizeLegacyManagedRuleSets(old["rule_set"], want["rule_set"])
	return reflect.DeepEqual(normalized, want), nil
}

func normalizeLegacyManagedRules(actual, expected any, oldNames, currentNames []string) any {
	old, ok := actual.([]any)
	want, wantOK := expected.([]any)
	if !ok || !wantOK || len(old) != len(want) {
		return actual
	}
	matchesNames := func(value any, names []string) bool {
		list, ok := value.([]any)
		return ok && slices.EqualFunc(list, names, func(a any, b string) bool { return a == b })
	}
	normalized := slices.Clone(old)
	for i, raw := range want {
		rule, _ := raw.(map[string]any)
		if isGlobalSniff(rule) {
			break // Only the generator's pre-sniff self-bypass pair.
		}
		if rule["action"] != "bypass" || !isPlainProcessBypass(rule) || !stringListEquals(rule["inbound"], "tun-in") ||
			!matchesNames(rule["process_name"], currentNames) {
			continue
		}
		if observed, ok := old[i].(map[string]any); ok && matchesNames(observed["process_name"], oldNames) {
			withNames := maps.Clone(observed)
			withNames["process_name"] = rule["process_name"]
			normalized[i] = withNames
		}
	}
	return normalized
}

func normalizeLegacyManagedRuleSets(actual, expected any) any {
	old, ok := actual.([]any)
	want, wantOK := expected.([]any)
	if !ok || !wantOK || len(old) != len(want) {
		return actual
	}
	normalized := slices.Clone(old)
	for i, raw := range want {
		next, _ := raw.(map[string]any)
		prev, _ := old[i].(map[string]any)
		tag, _ := next["tag"].(string)
		newURL, newOK := next["url"].(string)
		oldURL, oldOK := prev["url"].(string)
		if !oldOK || !newOK || oldURL == newURL || next["type"] != "remote" {
			continue
		}
		newRef, newManaged, newErr := parseEmbeddedRuleSetRef(tag, newURL, option.RemoteRuleSet{}, false)
		oldRef, oldManaged, oldErr := parseEmbeddedRuleSetRef(tag, oldURL, option.RemoteRuleSet{}, true)
		// Older managed subscription URLs predate cache versioning.
		if oldRef.subscriptionID > 0 && oldRef.contentDigest == "" {
			newRef.contentDigest = ""
		}
		if newErr == nil && oldErr == nil && newManaged && oldManaged && oldRef == newRef {
			// All non-URL fields (including any detour/client options) still
			// have to match. Keep the original URL for the core's cache key.
			withURL := maps.Clone(prev)
			withURL["url"] = newURL
			normalized[i] = withURL
		}
	}
	return normalized
}
