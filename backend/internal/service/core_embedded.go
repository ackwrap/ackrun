package service

import (
	"context"
	"errors"
	"fmt"
	"os"
	"slices"
	"syscall"
	"time"

	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/model"
)

const embeddedCloseTimeout = 10 * time.Second

// EmbeddedCore is the library boundary of the normal Ackwrap lifecycle.
// New must validate and construct without starting listeners.
type EmbeddedCore interface {
	Version() string
	CheckTUNStartPermissions() error
	New(ctx context.Context, data []byte, emit func(level, line string)) (EmbeddedCoreInstance, error)
}

type EmbeddedCoreInstance interface {
	Start() error
	Close() error
}

type embeddedRun struct {
	instance        EmbeddedCoreInstance
	config          []byte
	snapshot        *coreConfigSnapshot
	logValues       *coreLogValues
	cancel          context.CancelFunc
	exited          chan struct{}
	closeErr        error // published by closing exited
	checkTUNRelease bool  // lifecycleMu, first Close succeeded but the adapter still exists
	releaseLease    func()
	ownership       *embeddedOwnership
	tun             bool
	blockIPv6       bool
	tunInterface    string
	dnsmasqTakeover bool
	deviceDNSCIDRs  []string

	wifiRestartDigest   string     // lifecycleMu; metadata discovered during staging
	pendingExposureSync bool       // lifecycleMu; retry runtime binding after publication
	pendingDNSFlush     bool       // lifecycleMu; retry only the dnsmasq cache flush
	unconfirmedRules    ruleTables // lifecycleMu; live tables may differ from config
}

type embeddedOwnership struct {
	done chan struct{}
	err  error // published by closing done
}

func checkEmbeddedFile(core EmbeddedCore, path string) error {
	data, err := os.ReadFile(path)
	if err != nil {
		return err
	}
	return checkEmbeddedConfig(core, data)
}

func checkLinkedCoreFile(path string) error {
	return checkEmbeddedFile(NewEmbeddedCore(), path)
}

func checkEmbeddedConfig(core EmbeddedCore, data []byte) error {
	if _, _, err := migrateDevelopmentConfigData(data, core.Version()); err != nil {
		return err
	}
	run, err := newEmbeddedRun(core, data, nil)
	if err != nil {
		return err
	}
	return run.close()
}

func newEmbeddedRun(core EmbeddedCore, data []byte, observer func(level, line string)) (*embeddedRun, error) {
	logValues := new(coreLogValues)
	if _, err := logValues.add(data); err != nil {
		return nil, errors.New("Embedded core configuration is not effective JSON")
	}
	ctx, cancel := context.WithCancel(context.Background())
	var emit func(string, string)
	if observer != nil {
		emit = func(level, line string) {
			if ctx.Err() != nil {
				return
			}
			if line = embeddedDiagnostic(line, logValues); line != "" {
				observer(level, line)
			}
		}
	}
	instance, err := core.New(ctx, data, emit)
	if err != nil {
		cancel()
		return nil, fmt.Errorf("Inline core configuration verification failed: %s", embeddedDiagnostic(err.Error(), logValues))
	}
	return &embeddedRun{instance: instance, config: data, logValues: logValues, cancel: cancel, exited: make(chan struct{})}, nil
}

func (run *embeddedRun) close() error {
	run.cancel()
	if err := run.instance.Close(); err != nil {
		return fmt.Errorf("Embedded core shut down failed: %s", embeddedDiagnostic(err.Error(), run.logValues))
	}
	return nil
}

// Callers hold the normal network lifecycle locks and mu. The lease stays
// open as long as this library may own listeners or TUN resources.
func (svc *SingboxService) startEmbeddedLocked(plan *coreLaunchConfig, releaseLease func()) (*coreStartResult, error) {
	tunState := plan.network
	dnsmasqTakeover, err := svc.shouldActivateDNSMasqTakeover(tunState)
	if err != nil {
		return nil, err
	}
	retainedDNSMasq := plan.retainDNSMasq && dnsmasqTakeover
	run, err := newEmbeddedRun(svc.embeddedCore, plan.runtimeData, func(level, line string) {
		entry := svc.coreLogs.Append(level, time.Now().UnixMilli(), line)
		svc.realtime.Broadcast("core.log", entry)
	})
	if err != nil {
		return nil, err
	}
	if err := svc.closeConflictingWireGuardProbesLocked(run.config); err != nil {
		return nil, errors.Join(err, svc.closeEmbeddedRun(run))
	}
	// Do not kill another daemon to switch runtime backends. Stop the
	// previous external core first, then use the same stale-state recovery.
	if err := svc.recoverBeforeStart(tunState, retainedDNSMasq, verifyPlatformSingboxStopped); err != nil {
		return nil, errors.Join(err, svc.closeEmbeddedRun(run))
	}
	run.blockIPv6 = plan.blockIPv6
	if run.blockIPv6 {
		if err := svc.ipv6Guard.enable(); err != nil {
			return nil, errors.Join(err, svc.closeEmbeddedRun(run))
		}
	}
	pending, err := svc.prepareNetworkOwnership(tunState)
	if err != nil {
		if closeErr := svc.closeEmbeddedRun(run); closeErr != nil {
			return nil, fmt.Errorf("%v: %w", err, closeErr)
		}
		return nil, err
	}
	if err := verifyPlatformSingboxStopped(); err != nil {
		if pending {
			err = errors.Join(err, discardPendingSingboxRouteTableState(svc.routeTableStatePath()))
		}
		return nil, errors.Join(err, svc.closeEmbeddedRun(run))
	}

	svc.realtime.Broadcast("core.status", map[string]any{"status": "starting", "pid": 0})
	svc.lastError = ""
	run.releaseLease = releaseLease
	run.snapshot = plan.snapshot
	run.tun = tunState.Enabled
	run.tunInterface = tunState.InterfaceName
	run.dnsmasqTakeover = dnsmasqTakeover
	run.deviceDNSCIDRs = slices.Clone(tunState.DeviceDNSCIDRs)
	slices.Sort(run.deviceDNSCIDRs)
	svc.embeddedRun = run
	svc.retryStartup = false
	logging.Info("core.start", "starting embedded sing-box %s", svc.embeddedCore.Version())
	startErr := func() (err error) {
		// Rule-set initialization can download from upstream. Keep status
		// reads available during library startup.
		svc.mu.Unlock()
		defer svc.mu.Lock()
		defer svc.trackEmbeddedCall(coreStartupReadinessTimeout)()
		deadline := time.AfterFunc(coreStartupReadinessTimeout, run.cancel)
		defer func() {
			if !deadline.Stop() {
				err = errors.Join(err, errors.New("Embedded core start timeout"))
			}
		}()
		return run.instance.Start()
	}()
	if startErr != nil {
		unreachable := errors.Is(startErr, syscall.ENETUNREACH)
		startErr = fmt.Errorf("Embedded core startup failed: %s", embeddedStartupErrorMessage(embeddedDiagnostic(startErr.Error(), run.logValues)))
		closeErr := svc.closeEmbeddedRun(run)
		if tunState.Enabled && svc.mobileVPN == nil {
			observer, ok := run.instance.(interface{ startupTUNReleased() bool })
			released := closeErr == nil && ok && observer.startupTUNReleased()
			if released && pending {
				// The adapter disappearing alone doesn't account for Linux
				// routing rules. Verify the saved baseline under both locks.
				result, err := cleanupPlatformSingboxState(svc.routeTableStatePath())
				closeErr = errors.Join(closeErr, err)
				released = err == nil && result.Cleaned && !result.ProcessRunning
			}
			if released {
				logging.Info("core.start", "Verified TUN release after failed startup, allowing recovery")
			} else {
				run.checkTUNRelease = closeErr == nil && !pending && ok
				closeErr = errors.Join(closeErr, errors.New("Could not verify that embedded TUN was cleaned up after the startup failure. Exit Ackwrap and check the network"))
			}
		}
		if closeErr != nil {
			run.closeErr = closeErr
			svc.stopping = true
			close(run.exited)
		} else {
			svc.embeddedRun = nil
			svc.retryStartup = true
			// AckTier can install its fail-closed rule between the route
			// snapshot and the kernel's nexthop validation.
			if pending && unreachable && errors.Is(checkAckTierExit(), errAckTierExit) {
				return nil, errors.Join(errAckTierExit, startErr)
			}
		}
		return nil, errors.Join(startErr, closeErr)
	}
	svc.rememberRunningNetwork(tunState)
	if pending {
		ownership := &embeddedOwnership{done: make(chan struct{})}
		run.ownership = ownership
		go func() {
			ownership.err = recordPlatformSingboxRouteTables(svc.routeTableStatePath(), run.exited)
			close(ownership.done)
		}()
	}
	started := &coreStartResult{
		response:        &model.ActionResponse{Success: true, Message: "service started"},
		instanceClosed:  run.exited,
		ownership:       run.ownership,
		dnsmasqTakeover: dnsmasqTakeover,
		retainedDNSMasq: retainedDNSMasq,
		deviceDNSCIDRs:  tunState.DeviceDNSCIDRs,
	}
	if instance, ok := run.instance.(*embeddedLibraryInstance); ok {
		started.systemDNS = instance.systemDNS
	}
	return started, nil
}

func (svc *SingboxService) reportEmbeddedFailure(err error) error {
	svc.mu.Lock()
	defer svc.mu.Unlock()
	return svc.reportEmbeddedFailureLocked(err)
}

func (svc *SingboxService) reportEmbeddedFailureLocked(err error) error {
	svc.lastError = err.Error()
	logging.Error("core.embedded", "%v", err)
	svc.realtime.Broadcast("core.status", map[string]any{"status": "error", "pid": 0, "error": err.Error()})
	svc.broadcastRuntimeStatus(model.RuntimeError)
	return err
}

func (svc *SingboxService) stopEmbedded(reason string, retainDNSMasq bool) error {
	svc.mu.Lock()
	run := svc.embeddedRun
	if run == nil {
		svc.mu.Unlock()
		return errors.New("Embedded core is not running")
	}
	if !svc.stopping {
		svc.stopping = true
		svc.realtime.Broadcast("core.status", map[string]any{"status": "stopping", "pid": 0})
		go func() {
			run.closeErr = svc.closeEmbeddedRun(run)
			close(run.exited)
		}()
	}
	svc.mu.Unlock()

	timer := time.NewTimer(embeddedCloseTimeout)
	defer timer.Stop()
	select {
	case <-run.exited:
		if run.closeErr != nil {
			return svc.reportEmbeddedFailure(run.closeErr)
		}
	case <-timer.C:
		// This instance cannot be killed separately. Keep ownership so no
		// restart can replace a possibly live listener.
		return svc.reportEmbeddedFailure(errors.New("Waiting for embedded core to close timeout; not starting another instance"))
	}

	// Keep the lease until network cleanup finishes. An observer may still be
	// writing the ownership marker, so wait for it before using the marker.
	if run.ownership != nil {
		<-run.ownership.done
	}
	svc.networkLifecycleMu.Lock()
	defer svc.networkLifecycleMu.Unlock()
	releaseNetworkLock, lockErr := acquireNetworkLifecycleFileLock(svc.paths.NetworkLifecycleLockPath())
	if releaseNetworkLock != nil {
		defer releaseNetworkLock()
	}
	cleanupErr := svc.cleanupStoppedCore(lockErr, stoppedStateRecoveryOptions{
		flushDNS: run.tun && svc.mobileVPN == nil, retainDNSMasq: retainDNSMasq,
	})
	run.releaseLease()
	svc.mu.Lock()
	svc.embeddedRun = nil
	svc.coreStartedAt = time.Time{}
	svc.stopping = false
	svc.lastError = ""
	svc.mu.Unlock()
	if cleanupErr != nil {
		return svc.reportEmbeddedFailure(fmt.Errorf("The embedded core has been shut down, but network clean-up failed: %w", cleanupErr))
	}
	logging.Info("core.stop", "embedded sing-box stopped, reason=%s", reason)
	svc.realtime.Broadcast("core.status", map[string]any{"status": "stopped", "pid": 0})
	svc.broadcastRuntimeStatus(model.RuntimeStopped)
	return nil
}

func (svc *SingboxService) closeEmbeddedRun(run *embeddedRun) error {
	defer svc.trackEmbeddedCall(embeddedCloseTimeout)()
	return run.close()
}

func (svc *SingboxService) cleanupStoppedCore(lockErr error, options stoppedStateRecoveryOptions) error {
	if lockErr != nil {
		return fmt.Errorf("acquire network lifecycle lock before core cleanup: %w", lockErr)
	}
	return svc.recoverStoppedState(options)
}

func (svc *SingboxService) restoreEmbeddedConfig(previous *coreConfigSnapshot, previousData []byte, reloadErr error) (*model.ActionResponse, error) {
	plan, restoreErr := svc.validateCoreLaunch(previous, previousData)
	if restoreErr == nil {
		_, restoreErr = svc.startAndSync(plan)
	}
	if restoreErr != nil {
		return nil, svc.reportEmbeddedFailure(fmt.Errorf("Reload failed: %v. Could not restore the previous core instance: %w", reloadErr, restoreErr))
	}
	logging.Info("core.embedded", "The embedded core has returned to the last run configuration")
	return nil, fmt.Errorf("Reload failed. The previous core instance was restored: %w", reloadErr)
}

func (svc *SingboxService) embeddedRuntimeStatus() (model.RuntimeStatus, int64, int) {
	svc.mu.Lock()
	defer svc.mu.Unlock()
	if run := svc.readyEmbeddedRunLocked(); run != nil {
		return model.RuntimeRunning, int64(time.Since(svc.coreStartedAt).Seconds()), mixedInboundPort(run.config)
	}
	if svc.lastError != "" {
		return model.RuntimeError, 0, 0
	}
	return model.RuntimeStopped, 0, 0
}

// Callers hold mu. An instance can exist while startup or cleanup is still in
// progress, but only a ready instance may serve management operations.
func (svc *SingboxService) readyEmbeddedRunLocked() *embeddedRun {
	if svc.stopping || svc.coreStartedAt.IsZero() {
		return nil
	}
	return svc.embeddedRun
}
