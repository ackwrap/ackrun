package service

import (
	"encoding/base64"
	"encoding/json"
	"fmt"
	"strings"
	"unicode"

	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/model"
)

const (
	routeRuleShareFormat  = "ackwrap-route-rules"
	routeRuleShareVersion = 1
	maxSharedRouteRules   = 500
)

type routeRuleSharePayload struct {
	Format        string               `json:"format"`
	Version       int                  `json:"version"`
	FinalOutbound string               `json:"final_outbound"`
	Rules         []routeRuleShareItem `json:"rules"`
}

type routeRuleShareItem struct {
	Name          string   `json:"name"`
	Enabled       bool     `json:"enabled"`
	RuleType      string   `json:"rule_type"`
	Values        []string `json:"values"`
	DirectDomains []string `json:"direct_domains,omitempty"`
	Outbound      string   `json:"outbound"`
	Invert        bool     `json:"invert"`
}

func (svc *RouteRuleService) Share() (*model.RouteRuleShareResponse, error) {
	rules, err := svc.store.ListRouteRules()
	if err != nil {
		return nil, err
	}
	payload := routeRuleSharePayload{
		Format:        routeRuleShareFormat,
		Version:       routeRuleShareVersion,
		FinalOutbound: "direct",
		Rules:         make([]routeRuleShareItem, 0, len(rules)),
	}
	for _, rule := range rules {
		if rule.SystemKey == SystemRuleGlobalDirectKey || rule.RuleType == "fallback" {
			payload.FinalOutbound = rule.Outbound
			continue
		}
		if rule.SystemKey != "" {
			continue
		}
		payload.Rules = append(payload.Rules, routeRuleShareItem{
			Name: rule.Name, Enabled: rule.Enabled, RuleType: rule.RuleType,
			DirectDomains: append([]string(nil), rule.DirectDomains...),
			Values:        append([]string(nil), rule.Values...), Outbound: rule.Outbound, Invert: rule.Invert,
		})
	}
	encoded, err := json.Marshal(payload)
	if err != nil {
		return nil, fmt.Errorf("Code rules sharing configuration: %w", err)
	}
	logging.Info("route_rule.share", "generated route rule share code: rules=%d", len(payload.Rules))
	return &model.RouteRuleShareResponse{
		Code:      base64.StdEncoding.EncodeToString(encoded),
		RuleCount: len(payload.Rules),
	}, nil
}

func (svc *RouteRuleService) ImportShare(req *model.RouteRuleImportRequest) (*model.RouteRuleImportResponse, error) {
	defer svc.store.HoldConfigUpdate()()
	if len(req.Code) > model.MaxRouteRuleShareCodeSize {
		return nil, fmt.Errorf("Rules shared more than %d  Byte Limit", model.MaxRouteRuleShareCodeSize)
	}
	code := strings.Map(func(value rune) rune {
		if unicode.IsSpace(value) {
			return -1
		}
		return value
	}, strings.TrimSpace(req.Code))
	if code == "" {
		return nil, fmt.Errorf("Rule sharing code cannot be empty")
	}
	if len(code) > model.MaxRouteRuleShareCodeSize {
		return nil, fmt.Errorf("Rules shared more than %d  Byte Limit", model.MaxRouteRuleShareCodeSize)
	}
	decoded, err := base64.StdEncoding.Strict().DecodeString(code)
	if err != nil {
		return nil, fmt.Errorf("Rules sharing code is not valid, Base64.")
	}
	var payload routeRuleSharePayload
	if err := json.Unmarshal(decoded, &payload); err != nil {
		return nil, fmt.Errorf("The rules share code content is not valid, JSON")
	}
	if payload.Format != routeRuleShareFormat || payload.Version != routeRuleShareVersion {
		return nil, fmt.Errorf("Unsupported rule-sharing code format or version")
	}
	if len(payload.Rules) > maxSharedRouteRules {
		return nil, fmt.Errorf("Share code rules exceeded %d  Restrictions", maxSharedRouteRules)
	}
	if payload.FinalOutbound != "direct" && payload.FinalOutbound != "proxy" {
		return nil, fmt.Errorf("Final strategy supports direct or policy only")
	}

	existing, err := svc.store.ListRouteRules()
	if err != nil {
		return nil, err
	}
	existingIDs := make(map[string]int64, len(existing))
	for _, rule := range existing {
		existingIDs[rule.Name] = rule.ID
	}
	requests := make([]model.RouteRuleRequest, 0, len(payload.Rules))
	seenNames := make(map[string]bool, len(payload.Rules))
	for index, item := range payload.Rules {
		rule := model.RouteRuleRequest{
			Name: item.Name, Enabled: item.Enabled, RuleType: item.RuleType,
			DirectDomains: item.DirectDomains,
			Values:        item.Values, Outbound: item.Outbound, Invert: item.Invert,
		}
		if err := svc.validateRouteRule(&rule); err != nil {
			return nil, fmt.Errorf("I don't think so. %d The rule is invalid: %w", index+1, err)
		}
		if IsSystemRouteRuleName(rule.Name) {
			return nil, fmt.Errorf("I don't think so. %d  Rules cannot use the name of the system rule", index+1)
		}
		if seenNames[rule.Name] {
			return nil, fmt.Errorf("Share code contains a duplicate rule name: %s", rule.Name)
		}
		seenNames[rule.Name] = true
		if err := svc.validateRouteRuleOutboundName(&rule, existingIDs[rule.Name]); err != nil {
			return nil, fmt.Errorf("I don't think so. %d The rule is invalid: %w", index+1, err)
		}
		requests = append(requests, rule)
	}
	created, updated, err := svc.store.MergeRouteRules(requests, payload.FinalOutbound)
	if err != nil {
		return nil, normalizeRouteRuleNameConflict(err)
	}
	logging.Info("route_rule.import", "imported route rule share code: rules=%d created=%d updated=%d", len(requests), created, updated)
	svc.ScheduleGeoRules()
	return &model.RouteRuleImportResponse{
		Success: true, Message: "Rule sharing code imported",
		Created: created, Updated: updated, RuleCount: len(requests),
	}, nil
}
