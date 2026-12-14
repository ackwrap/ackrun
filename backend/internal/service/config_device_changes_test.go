package service

import (
	"fmt"
	"net/netip"
	"testing"

	"github.com/ackwrap/ackrun/internal/model"
)

func TestDeviceFixedExitChainReview(t *testing.T) {
	const source = "192.0.2.5/32"
	snapshot := func(via, relay, unrelated string) *coreConfigSnapshot {
		return &coreConfigSnapshot{
			Manifest: &coreConfigManifest{
				Sources: []string{source},
				Policy: &coreRoutingPolicy{
					Rules:       []model.RouteRule{{ID: 1, Enabled: true, RuleType: "source_ip_cidr", Outbound: "proxy", Values: []string{source}}},
					Collections: []*model.ProxyCollection{{Name: "fixed", Enabled: true, RouteRuleID: 1, NodeUIDs: `["fixture"]`}},
				},
			},
			Data: fmt.Appendf(nil, `{"outbounds":[
                {"type":"selector","tag":"fixed","outbounds":["exit"]},
                {"type":"socks","tag":"exit","server":"exit.invalid","detour":%q},
                {"type":"selector","tag":%q,"outbounds":["relay"],"default":"relay"},
                {"type":"socks","tag":"relay","server":%q},
                {"type":"socks","tag":"unused","server":%q}
            ]}`, via, via, relay, unrelated),
		}
	}
	original := snapshot("via", "one.invalid", "unused.invalid")
	changed := snapshot("via", "two.invalid", "unused.invalid")
	if diff, err := deviceConfigChanges(original, changed); err != nil || diff != (DeviceConfigChanges{Exits: 1}) {
		t.Fatalf("changed relay skipped fixed-exit approval: %+v %v", diff, err)
	}
	revoke, err := changedDeviceFlows(original, changed)
	if err != nil || !revoke(netip.MustParseAddr("192.0.2.5"), "tun-in") || revoke(netip.MustParseAddr("192.0.2.6"), "tun-in") {
		t.Fatalf("wrong revocation scope: %v", err)
	}
	if diff, err := deviceConfigChanges(original, snapshot("renamed", "one.invalid", "other.invalid")); err != nil || diff != (DeviceConfigChanges{}) {
		t.Fatalf("unrelated update or display rename changed exit: %+v %v", diff, err)
	}
	for _, invalid := range []string{"missing", "exit"} {
		bad := snapshot("via", "one.invalid", "unused.invalid")
		bad.Data = fmt.Appendf(nil, `{"outbounds":[
            {"type":"selector","tag":"fixed","outbounds":["exit"]},
            {"type":"socks","tag":"exit","detour":%q}]}`, invalid)
		if _, err := deviceConfigChanges(original, bad); err == nil {
			t.Fatalf("accepted missing or cyclic dependency %s", invalid)
		}
	}
}
