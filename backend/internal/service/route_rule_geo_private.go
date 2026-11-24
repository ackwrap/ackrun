package service

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/netip"

	"github.com/sagernet/sing-box/common/srs"
	"github.com/sagernet/sing-box/option"
	"github.com/sagernet/sing-box/route/rule"
	boxjson "github.com/sagernet/sing/common/json"
)

// private is published as an independent SRS and is absent from SagerNet's
// country database. Derive JSON and lookup prefixes from that same SRS.
const geoPrivateRuleSetMaxSize = 1024 * 1024

func (svc *RouteRuleService) sagerNetPrivateRuleSetSource(ctx context.Context) ([]byte, error) {
	binary, _, err := svc.GeneratedGeoRuleSetContentContext(ctx, "geoip-private")
	if err != nil {
		return nil, fmt.Errorf("读取 SagerNet geoip-private 失败: %w", err)
	}
	return decompileGeoPrivateRuleSet(ctx, binary)
}

func (svc *RouteRuleService) sagerNetPrivatePrefixes(ctx context.Context) ([]netip.Prefix, error) {
	source, err := svc.sagerNetPrivateRuleSetSource(ctx)
	if err != nil {
		return nil, err
	}
	return geoPrivateRuleSetPrefixes(source)
}

func decompileGeoPrivateRuleSet(ctx context.Context, binary []byte) ([]byte, error) {
	if len(binary) > geoPrivateRuleSetMaxSize {
		return nil, fmt.Errorf("SagerNet geoip-private SRS 超过大小限制")
	}
	if err := ctx.Err(); err != nil {
		return nil, fmt.Errorf("解码 SagerNet geoip-private 失败: %w", err)
	}
	if err := validateGeneratedGeoRuleSetSize(binary, geoPrivateRuleSetMaxSize); err != nil {
		return nil, err
	}
	compat, err := srs.Read(bytes.NewReader(binary), true)
	if err != nil {
		return nil, fmt.Errorf("sing-box 解码 SagerNet geoip-private 失败: %w", err)
	}
	if rule.HasHeadlessRule(compat.Options.Rules, func(item option.DefaultHeadlessRule) bool {
		return item.AdGuardDomainMatcher != nil
	}) {
		return nil, fmt.Errorf("SagerNet geoip-private 包含 AdGuard 规则，不是纯 IP CIDR 规则集")
	}
	source, err := boxjson.Marshal(compat)
	if err != nil {
		return nil, err
	}
	if _, err := geoPrivateRuleSetPrefixes(source); err != nil {
		return nil, err
	}
	return source, ctx.Err()
}

// Keep lookup semantics exact: accepting other fields, inverse or logical
// rules and then reading only ip_cidr would silently change their meaning.
func geoPrivateRuleSetPrefixes(source []byte) ([]netip.Prefix, error) {
	if len(source) > geoPrivateRuleSetMaxSize {
		return nil, fmt.Errorf("SagerNet geoip-private JSON 超过大小限制")
	}
	var document struct {
		Version int `json:"version"`
		Rules   []struct {
			Type   string   `json:"type,omitempty"`
			IPCIDR []string `json:"ip_cidr"`
		} `json:"rules"`
	}
	decoder := json.NewDecoder(bytes.NewReader(source))
	decoder.DisallowUnknownFields()
	if err := decoder.Decode(&document); err != nil {
		return nil, fmt.Errorf("SagerNet geoip-private 不是纯 IP CIDR 规则集: %w", err)
	}
	if err := decoder.Decode(new(any)); err != io.EOF {
		return nil, fmt.Errorf("SagerNet geoip-private JSON 包含多余内容")
	}
	if document.Version < 1 || document.Version > generatedGeoRuleSetVersionCurrent || len(document.Rules) == 0 {
		return nil, fmt.Errorf("SagerNet geoip-private 版本无效或规则为空")
	}
	var prefixes []netip.Prefix
	for _, rule := range document.Rules {
		if (rule.Type != "" && rule.Type != "default") || len(rule.IPCIDR) == 0 {
			return nil, fmt.Errorf("SagerNet geoip-private 包含非 IP CIDR 规则或空规则")
		}
		for _, value := range rule.IPCIDR {
			prefix, err := netip.ParsePrefix(value)
			if err != nil {
				return nil, fmt.Errorf("SagerNet geoip-private 包含无效 IP CIDR: %w", err)
			}
			prefixes = append(prefixes, prefix.Masked())
		}
	}
	return prefixes, nil
}
