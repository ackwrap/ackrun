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
	core.mu.Unlock()
	result := func(status, message string) model.RuntimeNetworkStatus {
		check := model.RuntimeNetworkCheck{Status: status, Message: message}
		return model.RuntimeNetworkStatus{TUN: check, DNSMasq: check}
	}
	if run == nil {
		return result("unknown", "核心未就绪")
	}
	status := model.RuntimeNetworkStatus{
		TUN:     model.RuntimeNetworkCheck{Status: "inactive", Message: "当前实例没有 TUN 入站"},
		DNSMasq: model.RuntimeNetworkCheck{Status: "inactive", Message: "当前实例未接管 dnsmasq"},
	}
	if run.tun {
		status.TUN = model.RuntimeNetworkCheck{Status: "unknown", Message: "当前 TUN 没有可核验的自动接管记录"}
		if run.ownership != nil {
			status.TUN = verifyCoreTUNOwnership(core.routeTableStatePath(), run.tunInterface)
		} else {
			status.TUN = verifyNativeCoreTUN(run.config)
		}
	}
	if run.dnsmasqTakeover {
		status.DNSMasq = model.RuntimeNetworkCheck{Status: "unknown", Message: "当前平台不能核验 dnsmasq 转发设置"}
		if manager, ok := core.dnsmasq.(dnsmasqTakeoverVerifier); ok {
			if err := manager.verifyTakeover(); err != nil {
				status.DNSMasq = model.RuntimeNetworkCheck{Status: "error", Message: "dnsmasq 未运行或转发设置已变更，无法确认接管"}
			} else {
				status.DNSMasq = model.RuntimeNetworkCheck{Status: "verified", Message: "dnsmasq 运行中，转发配置与接管记录一致"}
			}
		}
	}
	if instance, ok := run.instance.(*embeddedLibraryInstance); ok && instance.systemDNS != nil {
		check := instance.systemDNS.status(context.Background())
		status.SystemDNS = &check
	}
	core.mu.Lock()
	defer core.mu.Unlock()
	if core.readyEmbeddedRunLocked() != run {
		return result("unknown", "核心在核验期间已切换，请重新核验")
	}
	return status
}
