package service

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"reflect"
	"runtime"

	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/option"
	singservice "github.com/sagernet/sing/service"
)

type embeddedRuleHotReloader interface {
	hotReloadRules(prevData, nextData []byte, routeChanged, dnsChanged bool) error
}

var _ embeddedRuleHotReloader = (*embeddedLibraryInstance)(nil)

// coreHotReloadEligible checks whether nextData differs from prevData strictly
// in route.rules and/or dns.rules. Any structural change (inbounds, outbounds,
// rule_set, dns.servers, route.final, etc.) returns eligible=false so ReloadConfig
// falls back to a full restart.
func coreHotReloadEligible(prevData, nextData []byte) (routeChanged, dnsChanged, eligible bool) {
	var prevMap, nextMap map[string]any
	if err := json.Unmarshal(prevData, &prevMap); err != nil || prevMap == nil {
		return false, false, false
	}
	if err := json.Unmarshal(nextData, &nextMap); err != nil || nextMap == nil {
		return false, false, false
	}

	prevRouteRules, prevHasRouteRules := extractSubfield(prevMap, "route", "rules")
	nextRouteRules, nextHasRouteRules := extractSubfield(nextMap, "route", "rules")
	prevDNSRules, prevHasDNSRules := extractSubfield(prevMap, "dns", "rules")
	nextDNSRules, nextHasDNSRules := extractSubfield(nextMap, "dns", "rules")

	if !reflect.DeepEqual(prevMap, nextMap) {
		return false, false, false
	}

	routeChanged = !sameOptionalJSONField(prevRouteRules, prevHasRouteRules, nextRouteRules, nextHasRouteRules)
	dnsChanged = !sameOptionalJSONField(prevDNSRules, prevHasDNSRules, nextDNSRules, nextHasDNSRules)
	if !routeChanged && !dnsChanged {
		return false, false, false
	}
	return routeChanged, dnsChanged, true
}

func extractSubfield(root map[string]any, section, field string) (any, bool) {
	rawSection, ok := root[section]
	if !ok {
		return nil, false
	}
	sectionMap, ok := rawSection.(map[string]any)
	if !ok || sectionMap == nil {
		return nil, false
	}
	value, exists := sectionMap[field]
	if exists {
		delete(sectionMap, field)
	}
	return value, exists
}

func sameOptionalJSONField(left any, leftPresent bool, right any, rightPresent bool) bool {
	if !leftPresent && !rightPresent {
		return true
	}
	if isEmptyJSONSlice(left, leftPresent) && isEmptyJSONSlice(right, rightPresent) {
		return true
	}
	if leftPresent != rightPresent {
		return false
	}
	return reflect.DeepEqual(left, right)
}

func isEmptyJSONSlice(value any, present bool) bool {
	if !present || value == nil {
		return true
	}
	items, ok := value.([]any)
	return ok && len(items) == 0
}

// Caller holds lifecycleMu and running is true. Returns (true, nil) when live
// rules were replaced in place without restarting the core, or (false, nil) to
// fall back to a full restart.
func (svc *SingboxService) tryHotReloadRules(plan *coreLaunchConfig) (bool, error) {
	if plan == nil || plan.switchProtection {
		return false, nil
	}
	svc.mu.Lock()
	run := svc.readyEmbeddedRunLocked()
	var prevConfig []byte
	var reloader embeddedRuleHotReloader
	if run != nil {
		prevConfig = append([]byte(nil), run.config...)
		reloader, _ = run.instance.(embeddedRuleHotReloader)
	}
	svc.mu.Unlock()
	if run == nil || reloader == nil {
		return false, nil
	}

	routeChanged, dnsChanged, eligible := coreHotReloadEligible(prevConfig, plan.runtimeData)
	if !eligible {
		return false, nil
	}

	networkReady := false
	err := svc.withNetworkLifecycleLock(func() error {
		if runtime.GOOS == "linux" {
			if intent, err := svc.readCoreRecoveryIntent(); err != nil || intent != recoverRunning {
				return nil
			}
		}
		for _, path := range []string{svc.paths.CoreTransitionGuardPath(), svc.paths.CoreTransitionOffloadPath()} {
			if _, err := os.Stat(path); !os.IsNotExist(err) {
				return nil
			}
		}
		takeover, err := svc.shouldActivateDNSMasqTakeover(plan.network)
		if err != nil {
			return err
		}
		if takeover != run.dnsmasqTakeover {
			return nil
		}
		if takeover {
			if err := svc.verifyDNSMasqTakeover(); err != nil {
				return nil
			}
		} else if _, err := os.Stat(svc.paths.DNSMasqTakeoverStatePath()); !os.IsNotExist(err) {
			return nil
		}
		if run.ownership != nil && verifyCoreTUNOwnership(svc.routeTableStatePath(), run.tunInterface).Status != "verified" {
			return nil
		}
		if instance, ok := run.instance.(*embeddedLibraryInstance); ok && instance.systemDNS != nil &&
			instance.systemDNS.status(context.Background()).Status == "error" {
			return nil
		}
		if err := svc.verifyCoreProtection(plan); err != nil {
			return nil
		}
		networkReady = true
		return nil
	})
	if err != nil {
		return false, err
	}
	if !networkReady {
		return false, nil
	}

	if err := reloader.hotReloadRules(prevConfig, plan.runtimeData, routeChanged, dnsChanged); err != nil {
		logging.Info("core.hot_reload", "Rule hot-reload fell back to full core reload: %v", err)
		return false, nil
	}

	svc.mu.Lock()
	if svc.readyEmbeddedRunLocked() == run {
		run.config = append([]byte(nil), plan.runtimeData...)
		run.snapshot = plan.snapshot
	}
	svc.mu.Unlock()

	configFileMu.Lock()
	writeErr := writeAppliedCoreConfig(svc.paths, plan.snapshot)
	configFileMu.Unlock()
	if writeErr != nil {
		return false, writeErr
	}

	logging.Info("core.hot_reload", "Hot-reloaded runtime rules without restarting core: route=%t dns=%t", routeChanged, dnsChanged)
	return true, nil
}

func (core *embeddedLibraryInstance) hotReloadRules(prevData, nextData []byte, routeChanged, dnsChanged bool) error {
	_, prevOptions, err := decodeEmbeddedOptions(context.Background(), prevData)
	if err != nil {
		return err
	}
	_, nextOptions, err := decodeEmbeddedOptions(context.Background(), nextData)
	if err != nil {
		return err
	}

	var routeMgr adapter.RuntimeRuleManager
	if routeChanged {
		var ok bool
		routeMgr, ok = core.Router().(adapter.RuntimeRuleManager)
		if !ok {
			return errors.New("embedded router does not support rule hot reload")
		}
	}

	var dnsMgr adapter.RuntimeDNSRuleManager
	if dnsChanged {
		var ok bool
		dnsMgr, ok = singservice.FromContext[adapter.DNSRouter](core.ctx).(adapter.RuntimeDNSRuleManager)
		if !ok {
			return errors.New("embedded DNS router does not support rule hot reload")
		}
	}

	var prevRouteRules, nextRouteRules []option.Rule
	if prevOptions.Route != nil {
		prevRouteRules = prevOptions.Route.Rules
	}
	if nextOptions.Route != nil {
		nextRouteRules = nextOptions.Route.Rules
	}

	var nextDNSRules []option.DNSRule
	if nextOptions.DNS != nil {
		nextDNSRules = nextOptions.DNS.Rules
	}

	if routeChanged {
		if err := routeMgr.ReplaceRules(nextRouteRules); err != nil {
			return err
		}
	}
	if dnsChanged {
		if err := dnsMgr.ReplaceRules(nextDNSRules); err != nil {
			if routeChanged {
				_ = routeMgr.ReplaceRules(prevRouteRules)
			}
			return err
		}
	}
	return nil
}
