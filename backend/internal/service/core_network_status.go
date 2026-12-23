package service

import (
	"context"

	"github.com/ackwrap/ackrun/internal/model"
)

// NetworkStatus checks the current instance and relevant local rules only.
// No outbound probes or repairs are performed, and a config switch invalidates
// the observation rather than mistaking a previous instance for the current one.
func (svc *RuntimeService) NetworkStatus() model.RuntimeNetworkStatus {
	core := svc.singbox
	core.mu.Lock()
	run := core.readyEmbeddedRunLocked()
	// A rule reload keeps the instance but publishes a new immutable config.
	var config []byte
	var revision *coreConfigSnapshot
	if run != nil {
		config, revision = run.config, run.snapshot
	}
	core.mu.Unlock()
	result := func(status, message string) model.RuntimeNetworkStatus {
		check := model.RuntimeNetworkCheck{Status: status, Message: message}
		return model.RuntimeNetworkStatus{TUN: check, DNSMasq: check}
	}
	if run == nil {
		return result("unknown", "The core is not ready")
	}
	status := model.RuntimeNetworkStatus{
		TUN:     model.RuntimeNetworkCheck{Status: "inactive", Message: "The current core instance has no TUN inbound"},
		DNSMasq: model.RuntimeNetworkCheck{Status: "inactive", Message: "The current core instance has not taken over dnsmasq forwarding"},
	}
	if run.tun {
		status.TUN = model.RuntimeNetworkCheck{Status: "unknown", Message: "No TUN takeover record is available for verification"}
		if instance, ok := run.instance.(*embeddedLibraryInstance); ok && instance.vpn != nil && instance.vpn.active.Load() {
			status.TUN = model.RuntimeNetworkCheck{Status: "verified", Message: "System VPN tunnel established"}
		} else if run.ownership != nil {
			status.TUN = verifyCoreTUNOwnership(core.routeTableStatePath(), run.tunInterface)
		} else {
			status.TUN = verifyNativeCoreTUN(config)
		}
		if run.blockIPv6 && core.ipv6Guard.verify() != nil {
			status.TUN = model.RuntimeNetworkCheck{Status: "error", Message: "IPv6 TUN protection is unavailable or has changed"}
		}
	}
	if run.dnsmasqTakeover {
		status.DNSMasq = model.RuntimeNetworkCheck{Status: "unknown", Message: "The current platform cannot verify dnsmasq forwarding"}
		if manager, ok := core.dnsmasq.(dnsmasqTakeoverVerifier); ok {
			if err := manager.verifyTakeover(); err != nil {
				status.DNSMasq = model.RuntimeNetworkCheck{Status: "error", Message: "Could not verify dnsmasq takeover. The service has stopped or its forwarding settings have changed"}
			} else {
				status.DNSMasq = model.RuntimeNetworkCheck{Status: "verified", Message: "dnsmasq is running and its forwarding configuration matches the takeover record"}
			}
		}
	}
	if instance, ok := run.instance.(*embeddedLibraryInstance); ok && instance.systemDNS != nil {
		check := instance.systemDNS.status(context.Background())
		status.SystemDNS = &check
	}
	core.mu.Lock()
	defer core.mu.Unlock()
	if core.readyEmbeddedRunLocked() != run || run.snapshot != revision {
		return result("unknown", "The core instance changed during verification. Check again")
	}
	return status
}
