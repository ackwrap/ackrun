package service

import (
	"errors"
	"fmt"
	"os"

	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/paths"
	"github.com/ackwrap/ackrun/internal/store"
)

var ErrNetworkRepairCoreRunning = errors.New("sing-box core is in operation, please stop the core before the network is repaired")

// RepairNetwork restores network state without opening the database or starting
// services. Force mode stops sing-box and does not require ownership records.
func RepairNetwork(p *paths.Paths, force bool) (string, error) {
	return repairNetwork(p, force, false)
}

// ResetNetwork performs forced repair and explicitly opts out of device leak
// protection. The caller must stop the daemon/respawn before invoking it.
func ResetNetwork(p *paths.Paths) (string, error) {
	return repairNetwork(p, true, true)
}

func repairNetwork(p *paths.Paths, force, resetProtection bool) (string, error) {
	logging.Info("network.repair", "Commence inspection of Ackwrap network residue: force=%t reset_protection=%t", force, resetProtection)
	if p == nil {
		logging.Error("network.repair", "Network repair failed: path configuration not available")
		return "", errors.New("Path Configuration Not Available")
	}
	// Check the nonblocking instance lock first: a library that is still
	// starting can also hold the network lifecycle lock.
	releaseEmbedded, err := tryLockEmbeddedCore(p.EmbeddedCoreLockPath())
	if err != nil {
		return "", err // Even --force must not clean a live in-process TUN.
	}
	defer releaseEmbedded()
	releaseNetworkLock, err := acquireNetworkLifecycleFileLock(p.NetworkLifecycleLockPath())
	if err != nil {
		logging.Error("network.repair", "Network repair failure: unable to access network life-cycle locks")
		return "", err
	}
	defer releaseNetworkLock()
	if force {
		if err := stopPlatformSingboxForRepair(); err != nil {
			return "", err
		}
	}

	svc := &SingboxService{paths: p, dnsmasq: newDNSMasqLifecycle(p), deviceDNS: newDeviceDNSLifecycle(p), deviceProtection: newDeviceProtection(p)}
	var resetErr error
	if resetProtection {
		resetErr = resetDeviceProtectionForRepair(p, svc.deviceProtection)
		// An explicit reset must not reinstall the policy (including damaged
		// files). Other repair steps still run if protection release failed.
		svc.deviceProtection = nil
	}
	recovery, err := svc.recoverStoppedStateDetailed(stoppedStateRecoveryOptions{flushDNS: force, forceCleanup: force})
	if recovery.ProcessRunning {
		return "", errors.Join(ErrNetworkRepairCoreRunning, resetErr, err)
	}
	message, resultErr := networkRepairResult(recovery, errors.Join(resetErr, err))
	if errors.Is(resultErr, ErrNetworkRepairCoreRunning) {
		logging.Info("network.repair", "The core is still in operation and the network repair has been refused")
		return "", resultErr
	}
	if resetProtection {
		// An interrupted exit may have lost the DNS ownership marker while its
		// redirect still points to the stopped core's device resolver.
		resultErr = errors.Join(resultErr, resetPlatformDeviceDNS(p))
	}
	if resultErr != nil {
		logging.Error("network.repair", "Network repair failed: %v", resultErr)
		return "", resultErr
	}
	// Only an explicit force repair may opt back into direct networking without
	// a ready core. Routine startup/exit cleanup must preserve leak protection.
	if resetProtection {
		if err := resetPlatformTransitionGuard(p); err != nil {
			return "", err
		}
		if firewall := newLocalTrafficFirewall(p); firewall != nil {
			if _, err := os.Stat(p.LocalTrafficProtectionPath()); !errors.Is(err, os.ErrNotExist) {
				if err := disableLocalTrafficProtection(p, firewall); err != nil {
					return "", err
				}
			}
		}
	} else if force {
		if guard := newCoreTransitionGuard(p); guard != nil {
			if err := guard.Disable(); err != nil {
				return "", err
			}
		}
	}
	logging.Info("network.repair", "Network rehabilitation completed and rehabilitation implemented: %t", recovery.NetworkCleaned || recovery.DNSMasqRestored)
	if force {
		message = "Compulsory network repair completed: sing-box network residue cleared and temporary restart protection released; equipment flow protection maintained and services stopped."
	}
	if resetProtection {
		message = "Forced replacement complete: sing-box network residuals cleared and traffic secured so that equipment can resume direct connection; subscriptions, nodes and equipment rules maintained and services stopped."
		logging.Info("network.reset", "Force replacement completed, equipment leak-proofing setup and durable rule removed")
	}
	return message, nil
}

func resetDeviceProtectionForRepair(p *paths.Paths, guard deviceProtectionFirewall) error {
	// Persist opt-out before deleting rules, so a later daemon start cannot
	// silently turn protection back on. A failed database write retains the guard.
	if err := store.DisableDeviceProtectionForRepair(p.DBPath); err != nil {
		return fmt.Errorf("Closing traffic leak-proof settings failed, protection reserved: %w", err)
	}
	if guard != nil {
		if err := guard.ForceDisable(); err != nil {
			return fmt.Errorf("Could not remove device protection rules. Retry with a forced reset: %w", err)
		}
	}
	return nil
}

func networkRepairResult(recovery stoppedStateRecovery, err error) (string, error) {
	if err != nil {
		return "", err
	}
	if recovery.ProcessRunning {
		return "", ErrNetworkRepairCoreRunning
	}
	if recovery.NetworkCleaned || recovery.DNSMasqRestored {
		return "Network repair completed. DNS and network settings managed by Ackwrap were restored.", nil
	}
	return "Network state is healthy. No Ackwrap network changes need cleanup.", nil
}
