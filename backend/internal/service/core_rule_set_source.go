package service

import (
	"context"
	"errors"
	"fmt"
	"net/url"
	"slices"
	"strconv"
	"strings"

	"github.com/ackwrap/ackrun/internal/logging"
	C "github.com/sagernet/sing-box/constant"
	"github.com/sagernet/sing-box/option"
	"github.com/sagernet/sing-box/route/rule"
)

const (
	embeddedRuleSetBaseURL  = "ackwrap://rules"
	subscriptionContentPath = "/api/v1/rules/subscriptions/"
	generatedGeoContentPath = "/api/v1/rules/geo/rule-sets/"
	ruleSetContentSuffix    = "/content"
)

type embeddedRuleSetRef struct {
	subscriptionID  int64
	skipProcesses   bool
	tag             string
	source, version string
	format          string
}

// The core may load its cached bytes before asking the resolver. Give the
// filtered variant its own URL hash, leaving the subscription cache portable.
func configurePlatformSubscriptions(route *option.RouteOptions, legacy bool) {
	for i := range route.RuleSet {
		set := &route.RuleSet[i]
		if set.Type != C.RuleSetTypeRemote {
			continue
		}
		ref, handled, err := parseEmbeddedRuleSetRef("", set.RemoteOptions.URL, set.RemoteOptions, legacy)
		if err == nil && handled && ref.subscriptionID > 0 {
			set.RemoteOptions.URL = routeRuleSubscriptionContentURL(embeddedRuleSetBaseURL, ref.subscriptionID) + "?process=off"
		}
	}
}

func hasLegacyManagedRuleSets(route *option.RouteOptions) bool {
	if route.DefaultHTTPClient != "" {
		return route.DefaultHTTPClient == defaultRuleSetHTTPClientTag
	}
	// Early generators included this process rule even in Mixed mode,
	// before managed configs had a dedicated rule-set HTTP client tag.
	for _, item := range route.Rules {
		options := item.DefaultOptions
		if item.Type == C.RuleTypeDefault && slices.Contains(options.Inbound, "tun-in") &&
			slices.Contains(options.ProcessName, "ackwrap") && slices.Contains(options.ProcessName, "ackwrap.exe") {
			return true
		}
	}
	return false
}

func embeddedRuleSetResolver(content *RouteRuleService, legacyManaged bool) rule.RemoteRuleSetResolver {
	return func(tag, rawURL string, options option.RemoteRuleSet) (rule.RemoteRuleSetLoader, error) {
		ref, handled, err := parseEmbeddedRuleSetRef(tag, rawURL, options, legacyManaged)
		if !handled || err != nil {
			return nil, err
		}
		return func(ctx context.Context) ([]byte, error) {
			if content == nil {
				return nil, errors.New("Embedded ruleset content service not available")
			}
			return ref.load(ctx, content)
		}, nil
	}
}

func parseEmbeddedRuleSetRef(tag, rawURL string, options option.RemoteRuleSet, legacyManaged bool) (embeddedRuleSetRef, bool, error) {
	internal := strings.EqualFold(strings.SplitN(rawURL, ":", 2)[0], "ackwrap")
	if !internal && !legacyManaged {
		return embeddedRuleSetRef{}, false, nil
	}
	parsed, err := url.Parse(rawURL)
	invalid := func() (embeddedRuleSetRef, bool, error) {
		if internal {
			return embeddedRuleSetRef{}, true, errors.New("Invalid Ackwrap Embedded Ruleset Reference")
		}
		return embeddedRuleSetRef{}, false, nil
	}
	if err != nil {
		return invalid()
	}
	if !internal {
		// Legacy generators used explicit IPv4 loopback URLs. Keep those
		// URLs verbatim for the existing core cache. Only recognize the
		// generated content paths, not arbitrary loopback rule servers.
		port, err := strconv.Atoi(parsed.Port())
		if parsed.Scheme != "http" || parsed.Hostname() != "127.0.0.1" ||
			err != nil || port < 1 || port > 65535 {
			return embeddedRuleSetRef{}, false, nil
		}
	} else if parsed.Host != "rules" {
		return invalid()
	}
	if parsed.User != nil || parsed.Fragment != "" || parsed.Opaque != "" ||
		options.DownloadDetour != "" || options.HTTPClient != nil && !options.HTTPClient.IsEmpty() { //nolint:staticcheck
		return invalid()
	}
	query, err := url.ParseQuery(parsed.RawQuery)
	if err != nil {
		return invalid()
	}
	var ref embeddedRuleSetRef
	switch {
	case strings.HasPrefix(parsed.Path, subscriptionContentPath) && strings.HasSuffix(parsed.Path, ruleSetContentSuffix):
		value := strings.TrimSuffix(strings.TrimPrefix(parsed.Path, subscriptionContentPath), ruleSetContentSuffix)
		ref.subscriptionID, err = strconv.ParseInt(value, 10, 64)
		if err != nil || ref.subscriptionID <= 0 || value != strconv.FormatInt(ref.subscriptionID, 10) {
			return invalid()
		}
	case strings.HasPrefix(parsed.Path, generatedGeoContentPath) && strings.HasSuffix(parsed.Path, ruleSetContentSuffix):
		ref.tag = strings.TrimSuffix(strings.TrimPrefix(parsed.Path, generatedGeoContentPath), ruleSetContentSuffix)
		if !isGeneratedGeoRuleSetTag(ref.tag) || !internal && ref.tag != tag {
			return invalid()
		}
		ref.source, ref.version, ref.format = query.Get("source"), query.Get("version"), query.Get("format")
	default:
		return invalid()
	}
	for key, values := range query {
		if len(values) != 1 {
			return invalid()
		}
		if key == "access_token" && !internal {
			continue // No HTTP request or token forwarding for legacy managed URLs.
		}
		if internal && ref.subscriptionID > 0 && key == "process" && values[0] == "off" {
			ref.skipProcesses = true
			continue
		}
		if ref.tag == "" || key != "source" && key != "version" && key != "format" {
			return invalid()
		}
	}
	return ref, true, nil
}

func (ref embeddedRuleSetRef) load(ctx context.Context, svc *RouteRuleService) ([]byte, error) {
	var data []byte
	var err error
	var description string
	if ref.subscriptionID > 0 {
		description = fmt.Sprintf("Rule Subscriptions %d", ref.subscriptionID)
		var contentType string
		data, contentType, err = svc.SubscriptionContent(ctx, ref.subscriptionID)
		if err == nil && ref.skipProcesses {
			data, err = filterSubscriptionProcesses(data, contentType == "application/octet-stream")
		}
	} else {
		description = "Geo Rulebook" + ref.tag
		data, _, err = svc.GeneratedGeoRuleSetContentForSource(ctx, ref.tag, ref.source, ref.version, ref.format)
	}
	if cause := context.Cause(ctx); cause != nil {
		return nil, cause
	}
	if err != nil {
		// Upstream download errors may include a private subscription URL.
		// The old core fetch only exposed the HTTP status, not that body.
		logging.Error("core.rule_set_content", "Unable to read %s", description)
		return nil, fmt.Errorf("Unable to read %s", description)
	}
	return data, nil
}
