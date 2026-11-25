package service

import (
	"encoding/json"
	"fmt"
	"reflect"

	"github.com/ackwrap/ackrun/internal/logging"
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
	expected, err := g.protectedConfigSections(request.DefaultOutbound)
	if err != nil {
		return fmt.Errorf("旧配置无法核验设备策略，请重新生成并重载: %w", err)
	}
	var actual map[string]interface{}
	if err := json.Unmarshal(snapshot.Data, &actual); err != nil {
		return err
	}
	for _, key := range protectedConfigKeys {
		if !reflect.DeepEqual(actual[key], expected[key]) {
			return fmt.Errorf("旧配置的 %s 与受管策略不一致，已保留原配置及防护；请重新生成并重载", key)
		}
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
		return fmt.Errorf("旧配置与持久防泄漏范围不一致，请重新生成并重载")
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
			return fmt.Errorf("旧 MAC 设备配置的入口无法核验，请重新生成并重载")
		}
	}
	snapshot.Manifest = &coreConfigManifest{
		Digest: coreConfigDigest(snapshot.Data), Policy: policy, Request: *request, Sources: sources,
	}
	logging.Info("device_protection.config", "已核验旧配置含现有 %d 个受管设备范围", len(sources))
	return nil
}
