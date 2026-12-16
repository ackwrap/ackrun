package service

import (
	"bytes"
	"context"
	"errors"
	"net/netip"
	"reflect"
	"runtime"
	"strconv"
	"strings"

	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/model"
	box "github.com/sagernet/sing-box"
)

var errLiveExposureSync = errors.New("policy applied but node exposure synchronization failed")
var errLiveDNSFlush = errors.New("policy applied but dnsmasq cache flush failed")

type policyPublication struct {
	reviewRestart func() error
	state         *ConfigReconcileState
	restart       bool
	revoke        func(netip.Addr, string) bool
}

type embeddedPolicyReloader interface {
	replacePolicy([]byte, func() error, func(netip.Addr, string) bool, func()) error
}

func (core *embeddedLibraryInstance) replacePolicy(data []byte, persist func() error, revoke func(netip.Addr, string) bool, drained func()) error {
	_, opts, err := decodeEmbeddedOptions(context.Background(), data)
	if err != nil {
		return err
	}
	return core.Box.ReplacePolicy(opts, persist, revoke, drained)
}

// Compare the part owned by the running Box. Unknown sections, endpoints,
// listeners, FakeIP pools and options for OS integration stay immutable.
// Clash builds its mode list once. A running WiFi monitor can be reused.
func policyEnvelope(data []byte) (map[string]any, error) {
	doc, err := decodeRuleDocument(data)
	if err != nil {
		return nil, err
	}
	route, _ := doc["route"].(map[string]any)
	dns, _ := doc["dns"].(map[string]any)
	deps := ruleDependencies(route["rules"], dns["rules"], route["rule_set"])
	// TUN retains concrete RuleSet pointers and subscriptions until it stops.
	inbounds, _ := doc["inbounds"].([]any)
	for _, raw := range inbounds {
		in, _ := raw.(map[string]any)
		if in["type"] == "tun" && (len(dnsRuleStringConditions(in, "route_address_set")) != 0 || len(dnsRuleStringConditions(in, "route_exclude_address_set")) != 0) {
			return nil, nil
		}
	}
	for k := range deps {
		if k != "wifi" && !strings.HasPrefix(k, "clash_mode:") {
			delete(deps, k)
		}
	}
	delete(doc, "outbounds")
	for _, key := range []string{"rules", "rule_set", "final", "default_domain_resolver"} {
		delete(route, key)
	}
	if len(route) == 0 {
		delete(doc, "route")
	}
	servers, _ := dns["servers"].([]any)
	var pools []any
	for i, raw := range servers {
		server, _ := raw.(map[string]any)
		if server["type"] == "fakeip" {
			if tag, _ := server["tag"].(string); tag == "" {
				server["tag"] = strconv.Itoa(i)
			}
			pools = append(pools, raw)
		}
	}
	// With persistent DNS storage the expiry worker belongs to the
	// process-wide cache file. Its cleanup policy cannot change in place.
	experimental, _ := doc["experimental"].(map[string]any)
	cache, _ := experimental["cache_file"].(map[string]any)
	if cache["store_dns"] != true {
		delete(dns, "disable_expire")
		delete(dns, "optimistic")
	}
	for _, key := range []string{"servers", "rules", "final", "strategy", "timeout", "disable_cache", "cache_capacity", "independent_cache", "client_subnet", "reverse_mapping"} {
		delete(dns, key)
	}
	if len(dns) == 0 {
		delete(doc, "dns")
	}
	return map[string]any{"box": doc, "pools": pools, "dependencies": deps}, nil
}

func samePolicyEnvelope(previous, next []byte) (bool, error) {
	return compatiblePolicy(previous, next, false)
}

func compatiblePolicy(previous, next []byte, wifiReady bool) (bool, error) {
	a, err := policyEnvelope(previous)
	if err != nil {
		return false, err
	}
	b, err := policyEnvelope(next)
	if err != nil {
		return false, err
	}
	if a == nil || b == nil {
		return false, nil
	}
	oldDeps := a["dependencies"].(map[string]bool)
	nextDeps := b["dependencies"].(map[string]bool)
	if nextDeps["wifi"] && !oldDeps["wifi"] && !wifiReady {
		return false, nil
	}
	delete(oldDeps, "wifi")
	delete(nextDeps, "wifi")
	return reflect.DeepEqual(a, b), nil
}

// macOS only takes over system DNS when all upstreams are non-local.
// TUN options are identical at this point, but changing the upstream kind
// can still require releasing the system resolver to prevent a loop.
func darwinTakesOverDNS(data []byte) (bool, error) {
	_, opts, err := decodeEmbeddedOptions(context.Background(), data)
	if err != nil {
		return false, err
	}
	if err = configureDesktopTUNOptions("darwin", opts.Inbounds); err != nil {
		return false, err
	}
	return planDesktopTUNDNS("darwin", opts).inactive == "", nil
}

// Called under lifecycleMu before hashing the approval. A restart always
// gets its own review, including when a previously live update needs repair.
func (svc *SingboxService) planPublication(plan *coreLaunchConfig, before *coreConfigSnapshot, diff *DeviceConfigChanges, state *ConfigReconcileState) error {
	svc.mu.Lock()
	run := svc.readyEmbeddedRunLocked()
	svc.mu.Unlock()
	if run == nil {
		return ErrCoreNotReady
	}
	pub := &policyPublication{state: state}
	plan.publication = pub
	_, supported := run.instance.(embeddedPolicyReloader)
	restart := plan.switchProtection || before == nil || !sameCoreRevision(run.snapshot, before) || diff.Added != 0 || diff.Removed != 0 || diff.Unmanaged || diff.Recovery || diff.Protection
	if !restart && (!bytes.Equal(run.config, plan.runtimeData) || run.unconfirmedRules.any()) {
		core, _ := run.instance.(*embeddedLibraryInstance)
		wifiReady := core != nil && core.Network().NeedWIFIState()
		compatible, err := compatiblePolicy(run.config, plan.runtimeData, wifiReady)
		if err != nil {
			return err
		}
		restart = !supported || !compatible || (run.wifiRestartDigest != "" && run.wifiRestartDigest == coreConfigDigest(plan.runtimeData))
		// macOS installs a system resolver only for a non-local upstream.
		// With PF enabled it also pins the allowed upstream addresses.
		if !restart && runtime.GOOS == "darwin" && run.tun {
			enabled, err := darwinTakesOverDNS(run.config)
			if err != nil {
				return err
			}
			desired, err := darwinTakesOverDNS(plan.runtimeData)
			if err != nil {
				return err
			}
			restart = enabled != desired
		}
	}
	if !restart {
		ready, err := svc.canReuseCoreNetwork(run, plan, false)
		if err != nil {
			return err
		}
		restart = !ready
	}
	pub.restart = restart
	diff.Restart = restart
	if !restart && (diff.Exits != 0 || diff.AllowLists != 0 || diff.Order) {
		revoke, err := changedDeviceFlows(before, plan.snapshot)
		if err != nil {
			return err
		}
		pub.revoke = revoke
	}
	return nil
}

// Existing sessions may keep their original outbound only while the device
// binding is unchanged. The transparent MAC listeners share a single tag;
// retire all of their sessions when a MAC binding changes.
func changedDeviceFlows(before, after *coreConfigSnapshot) (func(netip.Addr, string) bool, error) {
	old, err := deviceBindings(before)
	if err != nil {
		return nil, err
	}
	next, err := deviceBindings(after)
	if err != nil {
		return nil, err
	}
	var changed []string
	for source, binding := range old {
		if binding != next[source] {
			changed = append(changed, source)
		}
	}
	cidrs, macs := splitDeviceSources(changed)
	var prefixes []netip.Prefix
	for _, value := range cidrs {
		prefix, err := netip.ParsePrefix(value)
		if err != nil {
			return nil, errors.New("invalid device source prefix")
		}
		prefixes = append(prefixes, prefix)
	}
	return func(addr netip.Addr, inbound string) bool {
		if len(macs) > 0 && (inbound == deviceMACInboundTag || inbound == deviceMACDNSInboundTag) {
			return true
		}
		for _, prefix := range prefixes {
			if prefix.Contains(addr.Unmap()) {
				return true
			}
		}
		return false
	}, nil
}

// A failed in-place update must never fall through to an unattended restart.
// The candidate is completely initialized before this callback writes its
// snapshot. No failing operation is left between that write and the swap.
func (svc *SingboxService) publishLivePolicy(plan *coreLaunchConfig) (*model.ActionResponse, error) {
	svc.mu.Lock()
	run := svc.readyEmbeddedRunLocked()
	svc.mu.Unlock()
	if run == nil {
		return nil, ErrCoreNotReady
	}
	persist := func() error {
		ready, err := svc.canReuseCoreNetwork(run, plan, false)
		if err != nil {
			return err
		}
		if !ready {
			return errors.New("network protection changed during live update")
		}
		return svc.persistRuleReload(run.snapshot, plan.snapshot)
	}
	var err error
	applied := "hot"
	if bytes.Equal(run.config, plan.runtimeData) && !run.unconfirmedRules.any() {
		err = persist()
		applied = "unchanged"
	} else if live, ok := run.instance.(embeddedPolicyReloader); ok {
		var drained func()
		var finish func(bool)
		if run.logValues != nil {
			finish, err = run.logValues.add(plan.runtimeData)
			if err != nil {
				return nil, errors.New("invalid live policy JSON")
			}
			drained = func() { finish(true) }
		}
		err = live.replacePolicy(plan.runtimeData, persist, plan.publication.revoke, drained)
		if err != nil && finish != nil {
			finish(false)
		}
	} else {
		return nil, errCoreRuntimeUnavailable
	}
	if err != nil {
		if errors.Is(err, box.ErrPolicyRequiresWiFi) && plan.publication.reviewRestart != nil {
			// Remote/binary rule set metadata is available only after staging.
			run.wifiRestartDigest = coreConfigDigest(plan.runtimeData)
			logging.Info("core.hot_reload", "Rule set requires WiFi monitoring; requesting restart review")
			return nil, plan.publication.reviewRestart()
		}
		logging.Error("core.hot_reload", "Live policy publication failed; keeping the running policy")
		return nil, err
	}
	svc.networkLifecycleMu.Lock()
	svc.mu.Lock()
	run.config = plan.runtimeData
	run.snapshot = plan.snapshot
	run.unconfirmedRules = ruleTables{}
	run.wifiRestartDigest = ""
	syncExposures := svc.afterStart
	svc.rememberRunningNetwork(plan.network)
	svc.mu.Unlock()
	svc.networkLifecycleMu.Unlock()
	// Publication is committed. Retry failed follow-up work independently,
	// without applying the policy or revoking existing sessions twice.
	retrying := run.pendingDNSFlush || run.pendingExposureSync
	if run.dnsmasqTakeover && (applied == "hot" || run.pendingDNSFlush) {
		run.pendingDNSFlush = flushSystemDNS() != nil
		if run.pendingDNSFlush {
			err = errLiveDNSFlush
		}
	}
	if syncExposures != nil && (applied == "hot" || run.pendingExposureSync) {
		ctx, cancel := context.WithTimeout(context.Background(), coreStartupReadinessTimeout)
		run.pendingExposureSync = syncExposures(ctx) != nil
		cancel()
		if run.pendingExposureSync {
			err = errors.Join(err, errLiveExposureSync)
		}
	}
	if err != nil {
		return nil, err
	}
	if retrying {
		applied = "hot"
	}
	plan.publication.state.Applied = applied
	logging.Info("core.hot_reload", "Published routing, outbounds and DNS without restarting core (%s)", applied)
	return &model.ActionResponse{Success: true, Message: "configuration applied without restarting core"}, nil
}
