package service

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"os"
	"runtime"
	"slices"

	"github.com/ackwrap/ackrun/internal/logging"
)

// Background reconciliation can prepare newer bytes without changing the
// selected file or the running core. Compare both the revision and the bytes.
func sameCoreRevision(left, right *coreConfigSnapshot) bool {
	return left != nil && right != nil && !left.NarrowAfterStart && !right.NarrowAfterStart &&
		left.BaseDigest == right.BaseDigest && bytes.Equal(left.Data, right.Data)
}

// Caller holds lifecycleMu. Do not short-circuit an unfinished network change
// or report success if the running network needs repair.
func (svc *SingboxService) coreReloadUnchanged(plan *coreLaunchConfig) (bool, error) {
	svc.mu.Lock()
	run := svc.readyEmbeddedRunLocked()
	svc.mu.Unlock()
	if run == nil || run.pendingDNSFlush || run.pendingExposureSync || run.unconfirmedRules.any() || plan.switchProtection || !sameCoreRevision(run.snapshot, plan.snapshot) || !bytes.Equal(run.config, plan.runtimeData) {
		return false, nil
	}
	return svc.canReuseCoreNetwork(run, plan, true)
}

// Both a no-op and an in-place rule update keep existing network resources.
// Never bypass an unfinished transition or a needed network repair.
func (svc *SingboxService) canReuseCoreNetwork(run *embeddedRun, plan *coreLaunchConfig, requireSnapshot bool) (bool, error) {
	ready := false
	err := svc.withNetworkLifecycleLock(func() error {
		if run.blockIPv6 != plan.blockIPv6 || (run.blockIPv6 && svc.ipv6Guard.verify() != nil) {
			return nil
		}
		if runtime.GOOS == "linux" {
			if intent, err := svc.readCoreRecoveryIntent(); err != nil || intent != recoverRunning {
				return nil
			}
		}
		for _, path := range []string{svc.paths.CoreTransitionGuardPath(), svc.paths.CoreTransitionOffloadPath()} {
			if _, err := os.Stat(path); !os.IsNotExist(err) {
				return nil
			}
		}
		takeover, err := svc.shouldActivateDNSMasqTakeover(plan.network)
		if err != nil {
			return err
		}
		if takeover != run.dnsmasqTakeover {
			return nil
		}
		if takeover {
			if err := svc.verifyDNSMasqTakeover(); err != nil {
				return nil
			}
		} else if _, err := os.Stat(svc.paths.DNSMasqTakeoverStatePath()); !os.IsNotExist(err) {
			return nil
		}
		nextDeviceDNSCIDRs := slices.Clone(plan.network.DeviceDNSCIDRs)
		slices.Sort(nextDeviceDNSCIDRs)
		if !slices.Equal(run.deviceDNSCIDRs, nextDeviceDNSCIDRs) {
			return nil
		}
		if len(nextDeviceDNSCIDRs) > 0 && (svc.deviceDNS == nil || !svc.deviceDNS.Active()) {
			return nil
		}
		if run.ownership != nil && verifyCoreTUNOwnership(svc.routeTableStatePath(), run.tunInterface).Status != "verified" {
			return nil
		}
		if instance, ok := run.instance.(*embeddedLibraryInstance); ok && instance.systemDNS != nil &&
			instance.systemDNS.status(context.Background()).Status == "error" {
			return nil
		}
		mode, err := svc.localTrafficProtectionMode()
		if err != nil {
			return err
		}
		if mode != "" {
			installed, err := svc.localTrafficFirewall.IsInstalled()
			if err != nil || !installed || mode != "armed\n" {
				return nil
			}
			if filter, ok := svc.localTrafficFirewall.(interface{ canReusePeers([]byte, []byte) bool }); ok && !filter.canReusePeers(run.config, plan.runtimeData) {
				return nil
			}
		}
		if err := svc.verifyCoreProtection(plan); err != nil {
			return nil
		}
		if !requireSnapshot {
			ready = true
			return nil
		}
		configFileMu.Lock()
		defer configFileMu.Unlock()
		persisted, err := readAppliedCoreConfig(svc.paths)
		// A valid explicit reload can repair a missing or corrupt snapshot.
		ready = err == nil && sameCoreRevision(persisted, plan.snapshot)
		return nil
	})
	return ready, err
}

// Both configurations must have the managed hijack and the same fixed
// loopback listener, as checked by parseActiveTUNState. Takeover must still
// be enabled and the router must already be forwarding to that listener.
func (svc *SingboxService) canRetainDNSMasq(next activeTUNState) (bool, error) {
	svc.mu.Lock()
	run := svc.readyEmbeddedRunLocked()
	svc.mu.Unlock()
	if run == nil || !run.dnsmasqTakeover || !next.DNSMasqTakeover {
		return false, nil
	}
	retain := false
	err := svc.withNetworkLifecycleLock(func() error {
		enabled, err := svc.shouldActivateDNSMasqTakeover(next)
		if err != nil || !enabled {
			return err
		}
		if err := svc.verifyDNSMasqTakeover(); err != nil {
			logging.Info("dnsmasq.takeover", "Dnsmasq cannot verify current takeover, reloading will follow the routine takeover process")
			return nil
		}
		retain = true
		return nil
	})
	return retain, err
}

func (svc *SingboxService) verifyDNSMasqTakeover() error {
	manager, ok := svc.dnsmasq.(dnsmasqTakeoverVerifier)
	if !ok {
		return errors.New("The current platform cannot verify dnsmasq takeover")
	}
	return manager.verifyTakeover()
}

// If replacement and rollback leave no core, do not strand dnsmasq at a
// closed listener. Never touch its settings if another instance owns the
// network. Recheck persistent protection before restoring the unproxied DNS
// settings, and leave the transition guard in place.
func (svc *SingboxService) restoreDNSMasqAfterFailedReload() error {
	err := svc.withNetworkLifecycleLock(func() error {
		release, err := tryLockEmbeddedCore(svc.paths.EmbeddedCoreLockPath())
		if err != nil {
			return err
		}
		defer release()
		if err := verifyPlatformSingboxStopped(); err != nil {
			return err
		}
		if err := svc.restoreDeviceProtection(); err != nil {
			return err
		}
		restored, err := svc.dnsmasq.Restore()
		if err != nil || !restored {
			return err
		}
		return flushSystemDNS()
	})
	if err != nil {
		return fmt.Errorf("Restored dnsmasq after reloading failed: %w", err)
	}
	return nil
}
