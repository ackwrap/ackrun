package service

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"maps"
	"slices"
	"strings"

	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/sagernet/sing-box/common/srs"
	C "github.com/sagernet/sing-box/constant"
	"github.com/sagernet/sing-box/option"
	"github.com/sagernet/sing-box/route/rule"
	boxjson "github.com/sagernet/sing/common/json"
)

var errInvertedProcessSubscription = errors.New("inverted subscription contains desktop process rules; reload configuration")

// Include logical ancestors: negating an AND/OR can broaden a match even
// when the rule_set leaf itself isn't inverted.
func invertedRuleSets(config map[string]any) map[string]bool {
	inverted := make(map[string]bool)
	var visit func(any, bool)
	visit = func(value any, parent bool) {
		rules, _ := value.([]any)
		for _, raw := range rules {
			item, _ := raw.(map[string]any)
			negated := parent || item["invert"] == true
			if negated {
				for _, tag := range dnsRuleStringConditions(item, "rule_set") {
					inverted[tag] = true
				}
			}
			visit(item["rules"], negated)
		}
	}
	for _, section := range []string{"route", "dns"} {
		block, _ := config[section].(map[string]any)
		visit(block["rules"], false)
	}
	return inverted
}

// Only rewrite the runtime copy, before validation and hot-reload comparison.
// Different URL hashes keep the core's preloaded cache separate for desktop,
// filtered and guarded subscriptions. Geo and unmanaged HTTP sets stay native.
func (svc *SingboxService) configurePlatformSubscriptions(data []byte, config map[string]any, filter platformRuleFilter) (bool, error) {
	route, _ := config["route"].(map[string]any)
	sets, _ := route["rule_set"].([]any)
	if !slices.ContainsFunc(sets, func(item any) bool {
		set, _ := item.(map[string]any)
		return set["type"] == C.RuleSetTypeRemote
	}) {
		return false, nil
	}
	parent := svc.ruleCheckCtx
	if parent == nil {
		parent = context.Background()
	}
	ctx, cancel := context.WithTimeout(parent, coreStartupReadinessTimeout)
	defer cancel()
	// Use the same HTTP options and legacy detection as the resolver.
	_, options, err := decodeEmbeddedOptions(ctx, data)
	if err != nil {
		return false, fmt.Errorf("invalid configuration for platform rule sets: %s", embeddedDiagnostic(err.Error(), config))
	}
	if options.Route == nil || len(options.Route.RuleSet) != len(sets) {
		return false, errors.New("inconsistent platform rule sets")
	}
	legacy := hasLegacyManagedRuleSets(options.Route)
	inverted := invertedRuleSets(config)
	runtimeSets := make([]any, 0, len(sets))
	changed := false
	for i := range options.Route.RuleSet {
		set := &options.Route.RuleSet[i]
		if set.Type != C.RuleSetTypeRemote {
			runtimeSets = append(runtimeSets, sets[i])
			continue
		}
		// The core expands {tag} before resolving the URL. Tags in one
		// template may refer to different subscriptions and inversions.
		urls := make(map[string]string)
		for _, tag := range set.Tag {
			url := strings.ReplaceAll(set.RemoteOptions.URL, C.RuleSetTagPlaceholder, tag)
			ref, handled, err := parseEmbeddedRuleSetRef(tag, url, set.RemoteOptions, legacy)
			if err != nil || !handled || ref.subscriptionID == 0 {
				continue
			}
			base := routeRuleSubscriptionContentURL(embeddedRuleSetBaseURL, ref.subscriptionID) + "?"
			if ref.contentDigest != "" {
				base += "content=" + ref.contentDigest + "&"
			}
			base += "process="
			policy := processFilter
			if inverted[tag] {
				contains, err := svc.subscriptionHasProcesses(ctx, ref.subscriptionID, set.Format, func() bool {
					return svc.hasGuardedRuleSet(options.Experimental, tag, base+processGuard, set.Format)
				})
				if err != nil {
					return false, err
				}
				if contains {
					filter.filteredSets[tag] = false
					logging.Info("core.config", "Skipping inverted references to subscription %d containing process rules", ref.subscriptionID)
				} else {
					policy = processGuard // reject future refreshes that would broaden the inversion
				}
			}
			urls[tag] = base + policy
		}
		if len(urls) == 0 {
			runtimeSets = append(runtimeSets, sets[i])
			continue
		}
		raw := sets[i].(map[string]any)
		for _, tag := range set.Tag {
			item := maps.Clone(raw)
			item["tag"] = tag
			if url, ok := urls[tag]; ok {
				item["url"] = url
				delete(item, "initial_path") // unfiltered files bypass the resolver
			}
			runtimeSets = append(runtimeSets, item)
		}
		changed = true
	}
	route["rule_set"] = runtimeSets
	return changed, nil
}

func (svc *SingboxService) subscriptionHasProcesses(ctx context.Context, id int64, format string, hasGuardedCache func() bool) (bool, error) {
	lib, ok := svc.embeddedCore.(embeddedLibrary)
	if !ok || lib.ruleContent == nil {
		return false, errors.New("embedded ruleset content service not available")
	}
	// Subscription errors can contain upstream credentials.
	unverified := fmt.Errorf("cannot verify inverted subscription %d", id)
	item, data, err := lib.ruleContent.cachedRuleSubscription(ctx, id)
	if ctx.Err() != nil {
		return false, context.Cause(ctx)
	}
	binary := format == C.RuleSetFormatBinary
	if err != nil || (item.Format == "binary") != binary {
		return false, unverified
	}
	if len(data) > 0 {
		_, err = filterSubscriptionProcesses(data, binary, true)
		if err == nil || errors.Is(err, errInvertedProcessSubscription) {
			return err != nil, nil
		}
	}
	if hasGuardedCache() {
		logging.Info("core.config", "Using verified core cache for inverted subscription %d", id)
		return false, nil
	}
	if len(data) > 0 {
		return false, unverified
	}
	data, _, err = lib.ruleContent.loadRuleSubscription(ctx, item)
	if ctx.Err() != nil {
		return false, context.Cause(ctx)
	}
	if err == nil {
		_, err = filterSubscriptionProcesses(data, binary, true)
	}
	if errors.Is(err, errInvertedProcessSubscription) {
		return true, nil
	}
	if err != nil {
		return false, unverified
	}
	return false, nil
}

func filterSubscriptionProcesses(data []byte, binary, guard bool) ([]byte, error) {
	var source option.PlainRuleSetCompat
	var err error
	if binary {
		// Don't expand compressed IP/domain matchers unless a rewrite is needed.
		source, err = srs.Read(bytes.NewReader(data), false)
	} else {
		source, err = boxjson.UnmarshalExtended[option.PlainRuleSetCompat](data)
	}
	if err != nil {
		return nil, err
	}
	ruleSet, err := source.Upgrade()
	if err != nil || !rule.HasHeadlessRule(ruleSet.Rules, hasHeadlessProcess) {
		return data, err
	}
	if guard {
		return nil, errInvertedProcessSubscription
	}
	if binary {
		source, err = srs.Read(bytes.NewReader(data), true)
		if err != nil {
			return nil, err
		}
	}
	rules, changed := filterSubscriptionRules(source.Options.Rules)
	if !changed {
		return data, nil
	}
	source.Options.Rules = rules
	if !binary {
		return boxjson.Marshal(source)
	}
	var output bytes.Buffer
	if err := srs.Write(&output, source.Options, source.Version); err != nil {
		return nil, err
	}
	return output.Bytes(), nil
}

func hasHeadlessProcess(rule option.DefaultHeadlessRule) bool {
	return len(rule.ProcessName)+len(rule.ProcessPath)+len(rule.ProcessPathRegex) != 0
}

func filterSubscriptionRules(rules []option.HeadlessRule) ([]option.HeadlessRule, bool) {
	kept := rules[:0]
	changed := false
	for i := range rules {
		item := &rules[i]
		if hasHeadlessProcess(item.DefaultOptions) {
			changed = true
			continue
		}
		logical := &item.LogicalOptions
		if children, filtered := filterSubscriptionRules(logical.Rules); filtered {
			changed = true
			if len(children) == 0 || logical.Invert || len(children) < len(logical.Rules) && logical.Mode != "or" {
				continue
			}
			logical.Rules = children
		}
		kept = append(kept, *item)
	}
	return kept, changed
}
