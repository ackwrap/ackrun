package service

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"reflect"
	"strings"

	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/option"
	singservice "github.com/sagernet/sing/service"
)

type embeddedRuleHotReloader interface {
	hotReloadRules(prevData, nextData []byte, routeChanged, dnsChanged bool) error
}

var _ embeddedRuleHotReloader = (*embeddedLibraryInstance)(nil)

var errRouteRollback = errors.New("failed to restore route rules after DNS replacement failed")

type ruleTables struct {
	route, dns bool
}

func (tables ruleTables) any() bool { return tables.route || tables.dns }

// coreHotReloadEligible checks whether nextData differs from prevData strictly
// in route.rules and/or dns.rules. Any structural change (inbounds, outbounds,
// rule_set, dns.servers, route.final, etc.) returns eligible=false so ReloadConfig
// falls back to a full restart.
func coreHotReloadEligible(prevData, nextData []byte) (routeChanged, dnsChanged, eligible bool) {
	prevMap, err := decodeRuleDocument(prevData)
	if err != nil {
		return false, false, false
	}
	nextMap, err := decodeRuleDocument(nextData)
	if err != nil {
		return false, false, false
	}

	prevRouteRules, nextRouteRules := takeRuleList(prevMap, "route"), takeRuleList(nextMap, "route")
	prevDNSRules, nextDNSRules := takeRuleList(prevMap, "dns"), takeRuleList(nextMap, "dns")

	if !reflect.DeepEqual(prevMap, nextMap) {
		return false, false, false
	}

	routeChanged = !reflect.DeepEqual(prevRouteRules, nextRouteRules)
	dnsChanged = !reflect.DeepEqual(prevDNSRules, nextDNSRules)
	if !routeChanged && !dnsChanged {
		// Platform filtering may leave only a difference in JSON formatting.
		return false, false, !bytes.Equal(prevData, nextData)
	}
	// Startup can discard unreferenced rule-set content and skip optional
	// lookups. Replacing the rule list cannot initialize these resources.
	before := ruleDependencies(prevRouteRules, prevDNSRules)
	route, _ := prevMap["route"].(map[string]any)
	if route["find_process"] == true {
		before["process"] = true
	}
	if route["find_neighbor"] == true {
		before["neighbor"] = true
	}
	after := ruleDependencies(nextRouteRules, nextDNSRules)
	for dependency := range after {
		if !before[dependency] {
			return false, false, false
		}
	}
	// The mode list is built once at startup. A removed mode must disappear
	// from the selector when its last reference in either table is gone.
	for dependency := range before {
		if strings.HasPrefix(dependency, "clash_mode:") && !after[dependency] {
			return false, false, false
		}
	}
	return routeChanged, dnsChanged, true
}

// Route and DNS share rule sets, clash modes and metadata providers. Count
// references in both tables, including nested logical rules and scalar fields.
func ruleDependencies(tables ...any) map[string]bool {
	deps := make(map[string]bool)
	var visit func(any)
	visit = func(table any) {
		rules, _ := table.([]any)
		for _, raw := range rules {
			rule, _ := raw.(map[string]any)
			if nested, ok := rule["rules"]; ok {
				visit(nested)
			}
			if hasProcessCondition(rule) || hasRuleCondition(rule, "package_name", "package_name_regex", "user", "user_id") {
				deps["process"] = true
			}
			if hasRuleCondition(rule, "source_mac_address", "source_hostname") {
				deps["neighbor"] = true
			}
			if hasRuleCondition(rule, "wifi_ssid", "wifi_bssid") {
				deps["wifi"] = true
			}
			for _, tag := range dnsRuleStringConditions(rule, "rule_set") {
				deps["set:"+tag] = true
			}
			for _, mode := range dnsRuleStringConditions(rule, "clash_mode") {
				deps["clash_mode:"+mode] = true
			}
		}
	}
	for _, table := range tables {
		visit(table)
	}
	return deps
}

// Keep all structural fields in the document for comparison. Absent, null
// and empty lists represent the same rule table.
func takeRuleList(root map[string]any, section string) any {
	block, _ := root[section].(map[string]any)
	rules := block["rules"]
	delete(block, "rules")
	if emptyRuleList(rules) {
		return nil
	}
	return rules
}

func emptyRuleList(value any) bool {
	items, ok := value.([]any)
	return value == nil || ok && len(items) == 0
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
	var reloader embeddedRuleHotReloader
	if run != nil {
		reloader, _ = run.instance.(embeddedRuleHotReloader)
	}
	svc.mu.Unlock()
	if run == nil || reloader == nil {
		return false, nil
	}

	// lifecycleMu keeps this instance and its immutable revision stable.
	prevConfig := run.config
	routeChanged, dnsChanged, eligible := coreHotReloadEligible(prevConfig, plan.runtimeData)
	// An identical runtime may still need a new or repaired disk snapshot.
	// coreReloadUnchanged already handled the fully consistent case.
	snapshotOnly := bytes.Equal(prevConfig, plan.runtimeData)
	if !eligible && !snapshotOnly {
		return false, nil
	}

	networkReady, err := svc.canReuseCoreNetwork(run, plan, false)
	if err != nil || !networkReady {
		return false, err
	}

	// A failed rollback can leave either table different from the published
	// snapshot. Replace every uncertain table directly with the requested
	// rules, even when that table matches the snapshot. A structural change
	// goes through the normal restart path above without touching old rules.
	pending := run.unconfirmedRules
	tables := ruleTables{route: routeChanged || pending.route, dns: dnsChanged || pending.dns}
	if tables.any() {
		if err := reloader.hotReloadRules(prevConfig, plan.runtimeData, tables.route, tables.dns); err != nil {
			if pending.any() {
				return false, run.markUnconfirmedRules(tables, err)
			}
			// Restart preflight can fail before stopping this instance. Never
			// let the no-op check skip a route table that failed to roll back.
			if errors.Is(err, errRouteRollback) {
				run.unconfirmedRules.route = true
			}
			logging.Info("core.hot_reload", "Rule hot-reload fell back to full core reload: %v", err)
			return false, nil
		}
		run.unconfirmedRules = ruleTables{}
	}

	if err := svc.persistRuleReload(run.snapshot, plan.snapshot); err != nil {
		logging.Error("core.hot_reload", "Could not publish the new rule snapshot: %v", err)
		if routeChanged || dnsChanged {
			// Restarting also needs a successful snapshot write. Never give
			// up live listeners, TUN or DNS to retry a failed publication.
			if rollbackErr := reloader.hotReloadRules(plan.runtimeData, prevConfig, routeChanged, dnsChanged); rollbackErr != nil {
				return false, errors.Join(err, run.markUnconfirmedRules(ruleTables{route: routeChanged, dns: dnsChanged}, rollbackErr))
			}
			logging.Info("core.hot_reload", "Restored the previous live rules")
		}
		return false, err
	}
	svc.networkLifecycleMu.Lock()
	svc.mu.Lock()
	run.config = plan.runtimeData
	run.snapshot = plan.snapshot
	svc.rememberRunningNetwork(plan.network)
	svc.mu.Unlock()
	svc.networkLifecycleMu.Unlock()

	logging.Info("core.hot_reload", "Hot-reloaded runtime rules without restarting core: route=%t dns=%t", tables.route, tables.dns)
	return true, nil
}

func (run *embeddedRun) markUnconfirmedRules(tables ruleTables, err error) error {
	run.unconfirmedRules = tables
	logging.Error("core.hot_reload", "Rule recovery failed; core still running with unconfirmed rules: route=%t dns=%t", tables.route, tables.dns)
	return fmt.Errorf("rule recovery failed; core still running with unconfirmed rules, retry reload: %w", err)
}

func (svc *SingboxService) persistRuleReload(previous, next *coreConfigSnapshot) error {
	configFileMu.Lock()
	defer configFileMu.Unlock()
	err := writeAppliedCoreConfig(svc.paths, next)
	if err != nil {
		// A directory sync error can be reported after the atomic rename.
		// Undo that publication too, without overwriting an unrelated file.
		if saved, readErr := readAppliedCoreConfig(svc.paths); readErr == nil && sameCoreRevision(saved, next) {
			err = errors.Join(err, writeAppliedCoreConfig(svc.paths, previous))
		}
	}
	return err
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
				if rollbackErr := routeMgr.ReplaceRules(prevRouteRules); rollbackErr != nil {
					return errors.Join(err, errRouteRollback, rollbackErr)
				}
			}
			return err
		}
	}
	return nil
}
