package service

import (
	"bytes"
	"context"

	"errors"
	"net/netip"
	"reflect"
	"runtime"
	"strings"

	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/model"
)

var errLiveDNSFlush = errors.New("policy applied but dnsmasq cache flush failed")

type policyPublication struct {
	state   *ConfigReconcileState
	restart bool
	revoke  func(netip.Addr, string) bool
}

type embeddedPolicyReloader interface {
	replacePolicy([]byte, func() error, func(netip.Addr, string) bool) error
}

func (core *embeddedLibraryInstance) replacePolicy(data []byte, persist func() error, revoke func(netip.Addr, string) bool) error {
	_, opts, err := decodeEmbeddedOptions(context.Background(), data)
	if err != nil {
		return err
	}
	return core.Box.ReplacePolicy(opts, persist, revoke)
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
	deps := ruleDependencies(route["rules"], dns["rules"])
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
	for _, raw := range servers {
		server, _ := raw.(map[string]any)
		if server["type"] == "fakeip" {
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
	a, err := policyEnvelope(previous)
	if err != nil {
		return false, err
	}
	b, err := policyEnvelope(next)
	if err != nil {
		return false, err
	}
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
		compatible, err := samePolicyEnvelope(run.config, plan.runtimeData)
		if err != nil {
			return err
		}
		restart = !supported || !compatible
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
		err = live.replacePolicy(plan.runtimeData, persist, plan.publication.revoke)
	} else {
		return nil, errCoreRuntimeUnavailable
	}
	if err != nil {
		logging.Error("core.hot_reload", "Live policy publication failed; keeping the running policy")
		return nil, err
	}
	svc.networkLifecycleMu.Lock()
	svc.mu.Lock()
	run.config = plan.runtimeData
	run.snapshot = plan.snapshot
	run.unconfirmedRules = ruleTables{}
	svc.rememberRunningNetwork(plan.network)
	svc.mu.Unlock()
	svc.networkLifecycleMu.Unlock()
	if run.dnsmasqTakeover && (applied == "hot" || run.pendingDNSFlush) {
		// The core has already committed. Only retry the outer resolver cache
		// on the next reconciliation, without publishing the old policy again.
		run.pendingDNSFlush = true
		if err := flushSystemDNS(); err != nil {
			return nil, errLiveDNSFlush
		}
		run.pendingDNSFlush = false
		applied = "hot"
	}
	plan.publication.state.Applied = applied
	logging.Info("core.hot_reload", "Published routing, outbounds and DNS without restarting core (%s)", applied)
	return &model.ActionResponse{Success: true, Message: "configuration applied without restarting core"}, nil
}
