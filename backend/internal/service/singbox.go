package service

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/netip"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	goruntime "runtime"
	"slices"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	singjson "github.com/sagernet/sing/common/json"
	"github.com/sagernet/sing/common/json/badoption"

	"github.com/ackwrap/ackrun/internal/acktier"
	"github.com/ackwrap/ackrun/internal/httpclient"
	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/paths"
	"github.com/ackwrap/ackrun/internal/store"
)

type SingboxService struct {
	paths                *paths.Paths
	realtime             *RealtimeService
	coreLogs             *CoreLogService
	store                *store.Store
	dnsmasq              dnsmasqLifecycle
	deviceDNS            deviceDNSLifecycle
	deviceProtection     deviceProtectionFirewall
	dnsmasqSupported     func() bool
	embeddedCore         EmbeddedCore
	ruleCheckCtx         context.Context
	cancelRuleCheck      context.CancelFunc
	ackTier              *acktier.Manager
	ackTierMu            sync.Mutex // mesh lifecycle and saved intent, independent of core startup
	runtimeAPISecret     string
	embeddedRun          *embeddedRun                          // mu; retained until library close is confirmed
	wireGuardProbes      map[*wireGuardExitIPProbeRun]struct{} // mu
	coreStartedAt        time.Time
	mu                   sync.Mutex
	lifecycleMu          sync.Mutex
	networkLifecycleMu   sync.Mutex
	retryStartup         bool        // lifecycleMu, a failed launch released its resources
	exitRetry            *time.Timer // lifecycleMu, deferred daemon startup only
	exitGuard            os.FileInfo // lifecycleMu, temporary guard from a racing cold start
	stopping             bool
	closing              atomic.Bool
	embeddedCallUntil    atomic.Pointer[time.Time]
	lastError            string
	beforeStart          func() error
	afterStart           func(context.Context) error
	beforeStop           func()
	transitionGuard      coreTransitionGuard
	ipv6Guard            tunIPv6Guard
	localTrafficFirewall localTrafficFirewall
	mobileVPN            MobileVPN
	mobileSession        *mobileVPNSession
	runningTUN           bool                     // lifecycleMu: capture old mode before config regeneration
	runningDeviceIPs     []string                 // lifecycleMu: identities from the loaded config
	runningFakeIPCIDRs   atomic.Pointer[[]string] // immutable snapshot for concurrent config generation
}

type coreStartResult struct {
	response        *model.ActionResponse
	instanceClosed  <-chan struct{}
	ownership       *embeddedOwnership
	systemDNS       *desktopTUNDNS
	dnsmasqTakeover bool
	retainedDNSMasq bool
	deviceDNSCIDRs  []string
}

var (
	ansiEscapePattern = regexp.MustCompile(`\x1b\[[0-9;]*[A-Za-z]`)
)

func NewSingboxService(p *paths.Paths, rt *RealtimeService, logs *CoreLogService, s *store.Store) *SingboxService {
	mesh := acktier.NewManager(p.AckTierStatePath(), controlPlaneDialer(10*time.Second))
	return &SingboxService{paths: p, realtime: rt, coreLogs: logs, store: s, ackTier: mesh, embeddedCore: embeddedLibrary{}, dnsmasq: newDNSMasqLifecycle(p), deviceDNS: newDeviceDNSLifecycle(p), deviceProtection: newDeviceProtection(p), dnsmasqSupported: platformSupportsDNSMasqTakeover, transitionGuard: newCoreTransitionGuard(p), ipv6Guard: newTUNIPv6Guard(p), localTrafficFirewall: newLocalTrafficFirewall(p)}
}

// SetRuleSetContentService wires the shared content service during application
// construction, before any requests or core lifecycle actions.
func (svc *SingboxService) SetRuleSetContentService(content *RouteRuleService) {
	svc.ruleCheckCtx, svc.cancelRuleCheck = context.WithCancel(context.Background())
	svc.embeddedCore = embeddedLibrary{ruleContent: content, mobileVPN: svc.mobileVPN, mobileSession: svc.mobileSession}
}

// SetMobileVPN supplies the OS tunnel service during application construction.
func (svc *SingboxService) SetMobileVPN(vpn MobileVPN) {
	clearActiveMobileVPNSession(svc.mobileSession)
	svc.mobileVPN = vpn
	svc.mobileSession = newMobileVPNSession(vpn)
	if svc.mobileSession != nil {
		setActiveMobileVPNSession(svc.mobileSession)
	}
	if svc.ackTier != nil {
		svc.ackTier.SetDialer(controlPlaneDialer(10 * time.Second))
		if svc.mobileSession != nil {
			svc.ackTier.SetPacketDeviceFactory(svc.mobileSession.newAckTierPacketDevice)
		} else {
			svc.ackTier.SetPacketDeviceFactory(nil)
		}
	}
	if lib, ok := svc.embeddedCore.(embeddedLibrary); ok {
		lib.mobileVPN = vpn
		lib.mobileSession = svc.mobileSession
		svc.embeddedCore = lib
	}
}

func (svc *SingboxService) SuspendAckTier() error {
	svc.ackTierMu.Lock()
	defer svc.ackTierMu.Unlock()
	return svc.stopAckTier()
}

func (svc *SingboxService) closeMobileVPNTunnel() error {
	if svc.mobileSession == nil {
		return nil
	}
	return svc.mobileSession.closeTunnel(true)
}

func (svc *SingboxService) SetRuntimeAPISecret(secret string) {
	svc.runtimeAPISecret = secret
}

func (svc *SingboxService) SetStartHooks(beforeStart func() error, afterStart func(context.Context) error) {
	svc.mu.Lock()
	defer svc.mu.Unlock()
	svc.beforeStart = beforeStart
	svc.afterStart = afterStart
}

func (svc *SingboxService) SetBeforeStopHook(hook func()) {
	svc.mu.Lock()
	defer svc.mu.Unlock()
	svc.beforeStop = hook
}

func (svc *SingboxService) Start() (*model.ActionResponse, error) {
	if err := svc.prepareStartConfig(); err != nil {
		return nil, err
	}
	svc.lifecycleMu.Lock()
	defer svc.lifecycleMu.Unlock()
	svc.recheckFailedStartup()
	if svc.IsRunning() {
		return nil, errors.New("The embedded core is running or not yet confirmed closed")
	}
	plan, err := svc.prepareManualLaunch()
	if err != nil {
		return nil, err
	}
	return svc.startAndSync(plan)
}

// Caller holds lifecycleMu.
func (svc *SingboxService) startAppliedCore() (*model.ActionResponse, error) {
	if svc.IsRunning() {
		return nil, errors.New("The embedded core is running or not yet confirmed closed")
	}
	plan, err := svc.prepareCoreLaunch(false)
	if err != nil {
		return nil, err
	}
	return svc.startAndSync(plan)
}

func (svc *SingboxService) prepareStartConfig() error {
	if svc.closing.Load() {
		return errors.New("Ackwrap is closing")
	}
	svc.mu.Lock()
	beforeStart := svc.beforeStart
	svc.mu.Unlock()
	if beforeStart == nil {
		return nil
	}
	if err := beforeStart(); err != nil {
		return fmt.Errorf("prepare sing-box configuration: %w", err)
	}
	return nil
}

func (svc *SingboxService) startAndSync(plan *coreLaunchConfig) (*model.ActionResponse, error) {
	// All launch paths must check before Box.Start takes ownership.
	if err := svc.waitForUpdateTUN(plan.network); err != nil {
		return nil, err
	}
	started, err := svc.start(plan)
	if err != nil {
		return nil, err
	}
	return svc.syncStartedCore(started, plan)
}

func (svc *SingboxService) syncStartedCore(started *coreStartResult, plan *coreLaunchConfig) (*model.ActionResponse, error) {
	ctx, cancel := coreStartupContext(started.instanceClosed)
	defer cancel()
	svc.mu.Lock()
	afterStart := svc.afterStart
	svc.mu.Unlock()
	logging.Info("core.start", "Wait for the core to start. Timeout: %s", coreStartupReadinessTimeout)
	if started.ownership != nil {
		select {
		case <-started.ownership.done:
			if err := started.ownership.err; err != nil {
				return svc.failStartup(fmt.Errorf("The record failed to record the ownership of the embedded core network: %w", err), "network ownership failed")
			}
		case <-ctx.Done():
			return svc.failStartup(fmt.Errorf("I have been waiting for the core network to fail: %w", context.Cause(ctx)), "network ownership failed")
		}
	}
	if started.dnsmasqTakeover {
		if err := activateDNSMasqAfterReady(ctx, func() error {
			return svc.syncDNSMasq(ctx, started.retainedDNSMasq)
		}, probeDNSInbound); err != nil {
			startErr := fmt.Errorf("OpenWrt DNS took over failed: %w", err)
			logging.Error("dnsmasq.takeover", "%v", startErr)
			return svc.failStartup(startErr, "DNS takeover failed")
		}
	}
	if afterStart != nil {
		if err := afterStart(ctx); err != nil {
			return svc.failStartup(fmt.Errorf("Could not synchronize the running core: %w", err), "runtime synchronization failed")
		}
	}
	if err := svc.withNetworkLifecycleLock(func() error {
		return svc.maintainLocalTrafficProtection(plan.runtimeData, true)
	}); err != nil {
		return svc.failStartup(err, "local traffic protection failed")
	}
	if started.systemDNS != nil {
		if err := started.systemDNS.start(ctx); err != nil {
			return svc.failStartup(fmt.Errorf("Could not take over system DNS: %w", err), "system DNS takeover failed")
		}
	}
	if len(started.deviceDNSCIDRs) > 0 {
		if err := svc.activateDeviceDNS(ctx, started.deviceDNSCIDRs); err != nil {
			return svc.failStartup(fmt.Errorf("Device DNS take-over failed: %w", err), "device DNS takeover failed")
		}
	}
	if err := svc.finishCoreLaunch(plan); err != nil {
		return svc.failStartup(err, "configuration publication failed")
	}
	response, err := svc.markStarted(started.response)
	if err != nil {
		return svc.failStartup(err, "final readiness failed")
	}
	return response, nil
}

func (svc *SingboxService) activateDeviceDNS(ctx context.Context, cidrs []string) error {
	if svc.deviceDNS == nil {
		return errors.New("Device DNS life cycle service not available")
	}
	svc.networkLifecycleMu.Lock()
	defer svc.networkLifecycleMu.Unlock()
	release, err := acquireNetworkLifecycleFileLock(svc.paths.NetworkLifecycleLockPath())
	if err != nil {
		return err
	}
	defer release()
	if cause := context.Cause(ctx); cause != nil {
		return cause
	}
	excluded, err := deviceExcludedInterfaces(svc.store)
	if err != nil {
		return err
	}
	return svc.deviceDNS.Activate(cidrs, excluded...)
}

func (svc *SingboxService) syncDNSMasq(ctx context.Context, retained bool) error {
	if svc.dnsmasq == nil {
		return errors.New("dnsmasq life cycle service not available")
	}
	// Keep activation serialized with stale-state repair and exit
	// cleanup so cleanup cannot restore DNS before activation has finished.
	svc.networkLifecycleMu.Lock()
	defer svc.networkLifecycleMu.Unlock()
	releaseNetworkLock, err := acquireNetworkLifecycleFileLock(svc.paths.NetworkLifecycleLockPath())
	if err != nil {
		return err
	}
	defer releaseNetworkLock()
	if cause := context.Cause(ctx); cause != nil {
		return cause
	}
	if retained {
		if err := svc.verifyDNSMasqTakeover(); err != nil {
			return fmt.Errorf("dnsmasq cannot confirm the reservation takes over: %w", err)
		}
		// The new core may answer differently (including a different FakeIP
		// mapping). Clear old answers without rewriting UCI or restarting DHCP.
		if err := flushSystemDNS(); err != nil {
			return err
		}
		logging.Info("dnsmasq.takeover", "Reload reserved dnsmasq forward, without modifying UCI or restarting service")
		return nil
	}
	return svc.dnsmasq.Activate()
}

func (svc *SingboxService) failStartup(startErr error, reason string) (*model.ActionResponse, error) {
	_, stopErr := svc.stop(reason)
	return nil, svc.reportEmbeddedFailure(errors.Join(startErr, stopErr))
}

func (svc *SingboxService) markStarted(response *model.ActionResponse) (*model.ActionResponse, error) {
	err := svc.withNetworkLifecycleLock(func() error {
		svc.mu.Lock()
		defer svc.mu.Unlock()
		if !svc.isRunning() || svc.stopping {
			return errors.New("sing-box exited before startup completed")
		}
		if !svc.embeddedRun.blockIPv6 && svc.ipv6Guard != nil {
			if err := svc.ipv6Guard.disable(); err != nil {
				return err
			}
		}
		// finishCoreLaunch has already recorded the applied snapshot.
		if err := svc.writeCoreRecoveryIntent(recoverRunning); err != nil {
			return err
		}
		if err := svc.releaseCoreTransition(); err != nil {
			return err
		}
		svc.coreStartedAt = time.Now()
		svc.cancelExitRetry()
		logging.Info("core.start", "embedded sing-box is ready")
		svc.realtime.Broadcast("core.status", map[string]any{
			"status": "running",
			"pid":    0,
		})
		svc.broadcastRuntimeStatus(model.RuntimeRunning)
		return nil
	})
	if err != nil {
		return nil, err
	}
	return response, nil
}

// StartIfConfigured is a daemon-start action, not a command from a client.
// Serialize it with manual stop/start so a stale read cannot undo a stop.
func (svc *SingboxService) StartIfConfigured(autoStart bool) error {
	svc.lifecycleMu.Lock()
	defer svc.lifecycleMu.Unlock()
	return svc.startIfConfiguredLocked(autoStart)
}

func (svc *SingboxService) startIfConfiguredLocked(autoStart bool) error {
	if svc.closing.Load() {
		return nil
	}
	if svc.IsRunning() {
		return nil
	}
	start := func() error {
		if err := svc.prepareStartConfig(); err != nil {
			return err
		}
		_, err := svc.startAppliedCore()
		if errors.Is(err, errAckTierExit) && !svc.IsRunning() {
			svc.waitForAckTierExit(autoStart)
			return nil
		}
		if err == nil && svc.runningTUN {
			svc.watchAckTierExit(autoStart)
		}
		return err
	}
	intent, err := svc.readCoreRecoveryIntent()
	if err != nil {
		return svc.reportEmbeddedFailure(err)
	}
	switch intent {
	case recoverStopped:
		logging.Info("core.recovery", "Embedded core has been definitively stopped last time, skipping recovery")
		return nil
	case recoverRunning:
		logging.Info("core.recovery", "Ackwrap restores the applied inner core after restart")
		if err := start(); err != nil {
			return svc.reportEmbeddedFailure(fmt.Errorf("Recovering the embedded core failed: %w", err))
		}
		return nil
	}
	if !autoStart {
		logging.Info("core.autostart", "Autostart core closed, skip startup")
		return nil
	}
	err = startIfConfigured(
		svc.IsRunning,
		func() (string, bool, error) {
			applied, err := readAppliedCoreConfig(svc.paths)
			if err != nil || applied != nil {
				return svc.paths.AppliedCoreConfigPath(), applied != nil, err
			}
			return svc.paths.ActiveConfigPath()
		},
		start,
	)
	if err != nil {
		return svc.reportEmbeddedFailure(err)
	}
	return nil
}

func startIfConfigured(isRunning func() bool, activeConfig func() (string, bool, error), start func() error) error {
	if isRunning() {
		logging.Info("core.auto_start", "sing-box is already running")
		return nil
	}
	_, configured, err := activeConfig()
	if err != nil {
		return fmt.Errorf("check active config: %w", err)
	}
	if !configured {
		logging.Info("core.auto_start", "skipping auto-start because no active config exists")
		return nil
	}

	logging.Info("core.auto_start", "starting sing-box after Ackwrap startup")
	return start()
}

func (svc *SingboxService) start(plan *coreLaunchConfig) (*coreStartResult, error) {
	if svc.closing.Load() {
		return nil, errors.New("Ackwrap is closing")
	}
	if err := svc.checkCoreStartPermissions(plan); err != nil {
		return nil, err
	}
	svc.networkLifecycleMu.Lock()
	defer svc.networkLifecycleMu.Unlock()
	releaseNetworkLock, err := acquireNetworkLifecycleFileLock(svc.paths.NetworkLifecycleLockPath())
	if err != nil {
		return nil, err
	}
	defer releaseNetworkLock()

	svc.mu.Lock()
	defer svc.mu.Unlock()

	if svc.stopping {
		return nil, fmt.Errorf("sing-box is stopping")
	}
	if svc.isRunning() {
		return nil, errors.New("Embedded core is running")
	}
	releaseEmbeddedLease, err := tryLockEmbeddedCore(svc.paths.EmbeddedCoreLockPath())
	if err != nil {
		return nil, err
	}
	defer func() {
		if svc.embeddedRun == nil {
			releaseEmbeddedLease()
		}
	}()
	if err := svc.restoreDeviceProtection(plan.network.FakeIPCIDRs...); err != nil {
		return nil, fmt.Errorf("Recovering equipment for leaks failed and core was not activated: %w", err)
	}
	if err := svc.verifyCoreProtection(plan); err != nil {
		return nil, svc.reportEmbeddedFailureLocked(fmt.Errorf("Device protection startup verification failed: %w", err))
	}
	if err := svc.maintainLocalTrafficProtection(plan.runtimeData, false); err != nil {
		return nil, svc.reportEmbeddedFailureLocked(err)
	}
	// A cold launch can race an independent system exit after preflight.
	// Never transfer an existing guard or a device protection policy.
	fresh := false
	if svc.transitionGuard != nil && !svc.runningTUN && plan.network.ManagesRoutes && !plan.switchProtection &&
		len(plan.network.DeviceSources) == 0 && len(plan.network.DeviceDNSCIDRs) == 0 {
		_, statErr := os.Stat(svc.paths.CoreTransitionGuardPath())
		fresh = os.IsNotExist(statErr)
	}
	started, err := svc.startEmbeddedLocked(plan, releaseEmbeddedLease)
	if errors.Is(err, errAckTierExit) && svc.embeddedRun == nil {
		if fresh {
			svc.exitGuard, _ = os.Stat(svc.paths.CoreTransitionGuardPath())
			if handoffErr := svc.releaseExitGuard(); handoffErr != nil {
				logging.Error("core.auto_start", "Cannot hand over temporary TUN protection: %v", handoffErr)
			}
		}
		svc.realtime.Broadcast("core.status", map[string]any{"status": "stopped", "pid": 0})
		svc.broadcastRuntimeStatus(model.RuntimeStopped)
		return nil, err
	}
	if err != nil {
		return nil, svc.reportEmbeddedFailureLocked(err)
	}
	return started, nil
}

func (svc *SingboxService) checkCoreStartPermissions(plan *coreLaunchConfig) error {
	if !plan.network.Enabled {
		return nil
	}
	err := svc.embeddedCore.CheckTUNStartPermissions()
	if err == nil && plan.network.ManagesRoutes {
		err = checkAckTierExit()
		if errors.Is(err, errAckTierExit) {
			return err
		}
	}
	if err == nil && plan.blockIPv6 {
		if svc.ipv6Guard == nil {
			return errors.New("IPv4-only TUN requires IPv6 protection")
		}
		if guardErr := svc.ipv6Guard.preflight(); guardErr != nil {
			err = fmt.Errorf("Cannot protect IPv6 traffic while starting an IPv4-only TUN: %w", guardErr)
		}
	}
	if err != nil && !svc.IsRunning() {
		// A rejected replacement must not mark a live core as failed.
		return svc.reportEmbeddedFailure(err)
	}
	return err
}

func (svc *SingboxService) shouldActivateDNSMasqTakeover(tunState activeTUNState) (bool, error) {
	if !tunState.DNSMasqTakeover {
		return false, nil
	}
	if svc.dnsmasqSupported == nil || !svc.dnsmasqSupported() {
		return false, nil
	}
	if svc.store == nil {
		return false, errors.New("Settings storage not available")
	}
	generalSettings, err := svc.store.GetGeneralSettings()
	if err != nil {
		return false, err
	}
	if !generalSettings.DNSMasqTakeoverEnabled {
		return false, nil
	}
	dnsSettings, err := svc.store.GetDNSGlobalSettings()
	if err != nil {
		return false, err
	}
	return dnsSettings.Enabled, nil
}

func (svc *SingboxService) Stop() (*model.ActionResponse, error) {
	svc.lifecycleMu.Lock()
	defer svc.lifecycleMu.Unlock()
	svc.cancelExitRetry()
	svc.recheckFailedStartup()
	svc.retryStartup = false
	if !svc.IsRunning() {
		// A failed restore can leave no live instance but still have a running
		// intent. A manual stop must cancel that intent as well.
		release, err := tryLockEmbeddedCore(svc.paths.EmbeddedCoreLockPath())
		if err != nil {
			return nil, err
		}
		defer release()
		if err := svc.writeCoreRecoveryIntent(recoverStopped); err != nil {
			return nil, err
		}
		if err := errors.Join(svc.releaseAfterManualStop(), svc.closeMobileVPNTunnel()); err != nil {
			return nil, err
		}
		return &model.ActionResponse{Success: true, Message: "service already stopped"}, nil
	}
	if err := svc.writeCoreRecoveryIntent(recoverStopped); err != nil {
		return nil, err
	}
	response, err := svc.stop("manual stop request")
	closeErr := svc.closeMobileVPNTunnel()
	if err == nil {
		// stopEmbedded releases the instance lease. Reacquire it before
		// removing protection in case another backend has taken ownership.
		var release func()
		if release, err = tryLockEmbeddedCore(svc.paths.EmbeddedCoreLockPath()); err == nil {
			defer release()
			err = svc.releaseAfterManualStop()
		}
	}
	return response, errors.Join(err, closeErr)
}

func (svc *SingboxService) releaseAfterManualStop() error {
	if svc.ipv6Guard != nil {
		if err := svc.withNetworkLifecycleLock(svc.ipv6Guard.disable); err != nil {
			return err
		}
	}
	return svc.releaseLocalTrafficProtectionAfterStop()
}

// BeginShutdown interrupts startup before the application waits for its
// lifecycle lock. Shutdown still serializes teardown with the core lifecycle.
func (svc *SingboxService) BeginShutdown() {
	svc.closing.Store(true)
	if svc.cancelRuleCheck != nil {
		svc.cancelRuleCheck()
	}
}

func (svc *SingboxService) Shutdown() (*model.ActionResponse, error) {
	svc.BeginShutdown()
	meshErr := svc.SuspendAckTier()
	svc.lifecycleMu.Lock()
	defer svc.lifecycleMu.Unlock()
	svc.cancelExitRetry()
	defer clearActiveMobileVPNSession(svc.mobileSession)
	if !svc.IsRunning() {
		return &model.ActionResponse{Success: true, Message: "service already stopped"}, errors.Join(meshErr, svc.closeMobileVPNTunnel())
	}
	svc.mu.Lock()
	config := svc.embeddedRun.config
	svc.mu.Unlock()
	if err := svc.withNetworkLifecycleLock(func() error {
		if err := svc.maintainLocalTrafficProtection(config, false); err != nil {
			return err
		}
		return svc.protectCoreTransition(activeTUNState{})
	}); err != nil {
		return nil, errors.Join(err, meshErr)
	}
	// Stopping the management service is not a command to change core intent.
	response, err := svc.stop("Ackwrap backend shutdown")
	return response, errors.Join(err, svc.closeMobileVPNTunnel(), meshErr)
}

func (svc *SingboxService) stop(reason string) (*model.ActionResponse, error) {
	return svc.stopCore(reason, false)
}

func (svc *SingboxService) stopCore(reason string, retainDNSMasq bool) (*model.ActionResponse, error) {
	// Capture the last counters before graceful shutdown resets the core session.
	svc.mu.Lock()
	beforeStop := svc.beforeStop
	svc.mu.Unlock()
	if beforeStop != nil {
		beforeStop()
	}
	if err := svc.stopEmbedded(reason, retainDNSMasq); err != nil {
		return nil, err
	}
	return &model.ActionResponse{Success: true, Message: "service stopped"}, nil
}

// RecoverStaleState removes sing-box-owned OpenWrt state left by an unclean
// process exit. It is safe to call on every Ackwrap startup.
func (svc *SingboxService) RecoverStaleState() error {
	svc.lifecycleMu.Lock()
	defer svc.lifecycleMu.Unlock()
	svc.networkLifecycleMu.Lock()
	defer svc.networkLifecycleMu.Unlock()
	releaseNetworkLock, err := acquireNetworkLifecycleFileLock(svc.paths.NetworkLifecycleLockPath())
	if err != nil {
		return err
	}
	defer releaseNetworkLock()

	svc.mu.Lock()
	running := svc.isRunning()
	svc.mu.Unlock()
	if running {
		return nil
	}
	releaseEmbedded, err := tryLockEmbeddedCore(svc.paths.EmbeddedCoreLockPath())
	if errors.Is(err, ErrNetworkRepairCoreRunning) {
		logging.Info("core.cleanup", "skipping stale-state cleanup because an embedded sing-box is running")
		return nil
	}
	if err != nil {
		return err
	}
	defer releaseEmbedded()
	return svc.recoverStoppedState(stoppedStateRecoveryOptions{})
}

type stoppedStateRecoveryOptions struct {
	flushDNS      bool
	forceCleanup  bool
	rejectRunning bool
	retainDNSMasq bool
}

func (svc *SingboxService) recoverStoppedState(options stoppedStateRecoveryOptions) error {
	recovery, err := svc.recoverStoppedStateDetailed(options)
	if err != nil {
		return err
	}
	if recovery.ProcessRunning && options.rejectRunning {
		return fmt.Errorf("an unmanaged sing-box process is already running")
	}
	return nil
}

type stoppedStateRecovery struct {
	ProcessRunning  bool
	NetworkCleaned  bool
	DNSMasqRestored bool
}

func (svc *SingboxService) recoverStoppedStateDetailed(options stoppedStateRecoveryOptions) (stoppedStateRecovery, error) {
	// Reinstall persistent device policy BEFORE clearing stale TUN/DNS state.
	// Never undo this table in exit, shutdown, or routine network repair.
	if err := svc.restoreDeviceProtection(); err != nil {
		return stoppedStateRecovery{}, fmt.Errorf("could not restore device protection. TUN and DNS cleanup paused: %w", err)
	}
	cleanup := cleanupPlatformSingboxState
	if options.forceCleanup {
		cleanup = forceCleanupPlatformSingboxState
	}
	result, cleanupErr := cleanup(svc.routeTableStatePath())
	if result.ProcessRunning {
		logging.Info("core.cleanup", "skipping stale-state cleanup because a sing-box process is running")
		return stoppedStateRecovery{ProcessRunning: true}, nil
	}
	if result.Cleaned && cleanupErr == nil {
		logging.Info("core.cleanup", "removed stale sing-box OpenWrt network state")
	}
	var failures []error
	if cleanupErr != nil {
		failures = append(failures, fmt.Errorf("cleanup sing-box network state: %w", cleanupErr))
	}
	if svc.deviceDNS != nil {
		if err := svc.deviceDNS.Restore(); err != nil {
			failures = append(failures, fmt.Errorf("Cleaning device DNS take-over failed: %w", err))
		}
	}
	dnsmasqRestored := false
	if svc.dnsmasq != nil && !options.retainDNSMasq {
		var restoreErr error
		dnsmasqRestored, restoreErr = svc.dnsmasq.Restore()
		if restoreErr != nil {
			failures = append(failures, fmt.Errorf("restore OpenWrt dnsmasq: %w", restoreErr))
		}
	}
	if !options.retainDNSMasq && (options.flushDNS || result.Cleaned || dnsmasqRestored) {
		if err := flushSystemDNS(); err != nil {
			failures = append(failures, err)
		}
	}
	return stoppedStateRecovery{
		NetworkCleaned:  result.Cleaned,
		DNSMasqRestored: dnsmasqRestored,
	}, errors.Join(failures...)
}

func (svc *SingboxService) routeTableStatePath() string {
	return filepath.Join(svc.paths.DataDir, ".singbox-route-tables.json")
}

func (svc *SingboxService) Restart() (*model.ActionResponse, error) {
	return svc.restartWithReason("manual restart request", true)
}

func (svc *SingboxService) ScheduledRestart() (*model.ActionResponse, error) {
	return svc.restartWithReason("scheduled restart", false)
}

func (svc *SingboxService) restartWithReason(reason string, manual bool) (*model.ActionResponse, error) {
	if err := svc.prepareStartConfig(); err != nil {
		return nil, err
	}
	svc.lifecycleMu.Lock()
	defer svc.lifecycleMu.Unlock()
	if manual {
		svc.recheckFailedStartup()
		if svc.retryStartup && !svc.IsRunning() {
			return svc.startAppliedCore()
		}
	}
	return svc.restart(reason)
}

func (svc *SingboxService) restart(reason string) (*model.ActionResponse, error) {
	plan, err := svc.prepareCoreLaunch(false)
	if err != nil {
		return nil, err
	}
	if err := svc.checkCoreStartPermissions(plan); err != nil {
		return nil, err
	}
	// Preserve preflight errors, but never re-arm a paused firewall or
	// install a transition guard for a stopped core. Caller holds lifecycleMu.
	if !svc.IsRunning() {
		return nil, ErrCoreNotReady
	}
	return svc.restartCoreLaunch(plan, reason, nil)
}

func (svc *SingboxService) restartCoreLaunch(plan *coreLaunchConfig, reason string, prior []string) (_ *model.ActionResponse, resultErr error) {
	if err := svc.withNetworkLifecycleLock(func() error {
		if err := svc.restoreDeviceProtection(plan.network.FakeIPCIDRs...); err != nil {
			return err
		}
		if err := svc.verifyCoreProtection(plan); err != nil {
			return err
		}
		if err := svc.maintainLocalTrafficProtection(plan.runtimeData, false); err != nil {
			return err
		}
		return svc.protectCoreTransition(plan.network)
	}); err != nil {
		return nil, err
	}
	svc.mu.Lock()
	var previous *coreConfigSnapshot
	var previousData []byte
	if svc.embeddedRun != nil {
		previous = svc.embeddedRun.snapshot
		previousData = svc.embeddedRun.config
	}
	svc.mu.Unlock()
	if plan.retainDNSMasq {
		defer func() {
			if resultErr != nil && !svc.IsRunning() {
				resultErr = errors.Join(resultErr, svc.restoreDNSMasqAfterFailedReload())
			}
		}()
	}
	if svc.mobileSession != nil {
		svc.mobileSession.retaining.Store(true)
		defer func() {
			svc.mobileSession.retaining.Store(false)
			if !svc.IsRunning() {
				resultErr = errors.Join(resultErr, svc.closeMobileVPNTunnel())
			}
		}()
	}
	if _, err := svc.stopCore(reason, plan.retainDNSMasq); err != nil {
		return nil, err
	}

	// The active file can change while the old instance is closing. Only
	// start the exact bytes that passed preflight.
	response, err := svc.startAndSync(plan)
	if err == nil || plan.published || previous == nil || svc.IsRunning() {
		return response, err
	}
	rollback := *previous
	rollback.NarrowAfterStart = false
	if plan.switchProtection && rollback.Manifest != nil && slices.Equal(prior, rollback.Manifest.Sources) {
		// Roll back only our widening. Do not remove protection left by
		// an unrelated interrupted transition.
		rollback.NarrowAfterStart = true
	}
	return svc.restoreEmbeddedConfig(&rollback, previousData, err)
}

func (svc *SingboxService) validateActiveConfig() ([]byte, error) {
	// NetworkCheck can consult the live rule-set cache. Keep the instance
	// stable just as start, restart and reload do while preparing their plan.
	svc.lifecycleMu.Lock()
	defer svc.lifecycleMu.Unlock()
	plan, err := svc.prepareCoreLaunch(false)
	if err != nil {
		return nil, err
	}
	return plan.runtimeData, nil
}

func (svc *SingboxService) checkConfig(path string) error {
	return checkEmbeddedFile(svc.embeddedCore, path)
}

func (svc *SingboxService) ReloadConfig() (*model.ActionResponse, error) {
	if err := svc.prepareStartConfig(); err != nil {
		return nil, err
	}
	return svc.reloadConfig(func() (*coreLaunchConfig, error) { return svc.prepareCoreLaunch(true) })
}

// The plan is built under the lifecycle lock, before any protection or
// runtime change. An automatic candidate must never replace a saved preview.
func (svc *SingboxService) reloadConfig(prepare func() (*coreLaunchConfig, error)) (*model.ActionResponse, error) {
	svc.lifecycleMu.Lock()
	defer svc.lifecycleMu.Unlock()
	if svc.closing.Load() {
		return nil, errors.New("Ackwrap is closing")
	}
	logging.Info("core.reload_config", "reloading sing-box config")
	svc.recheckFailedStartup()
	running := svc.IsRunning()
	if !running {
		// Approving a stopped configuration can still change nftables.
		// Do not do so if another daemon owns this data directory's core.
		release, err := tryLockEmbeddedCore(svc.paths.EmbeddedCoreLockPath())
		if err != nil {
			return nil, err
		}
		defer release()
	}
	plan, err := prepare()
	if err != nil {
		return nil, err
	}
	if running {
		unchanged, err := svc.coreReloadUnchanged(plan)
		if err != nil {
			return nil, err
		}
		if unchanged {
			if plan.publication != nil {
				plan.publication.state.Applied = "unchanged"
			}
			logging.Info("core.reload_config", "Configure with running core, skip load")
			return &model.ActionResponse{Success: true, Message: "configuration unchanged; core left running"}, nil
		}
		if plan.publication != nil && !plan.publication.restart {
			return svc.publishLivePolicy(plan)
		}
		if err := svc.checkCoreStartPermissions(plan); err != nil {
			return nil, err
		}
		plan.retainDNSMasq, err = svc.canRetainDNSMasq(plan.network)
		if err != nil {
			return nil, err
		}
	}
	prior, err := svc.stageCorePublication(plan)
	if err != nil {
		return nil, err
	}
	if !running {
		plan.snapshot.NarrowAfterStart = plan.switchProtection
		configFileMu.Lock()
		defer configFileMu.Unlock()
		if err := writeAppliedCoreConfig(svc.paths, plan.snapshot); err != nil {
			return nil, err
		}
		return &model.ActionResponse{Success: true, Message: "core is stopped; config will be used on next start"}, nil
	}
	if plan.publication != nil {
		result, err := svc.restartCoreLaunch(plan, "approved config reload", prior)
		if err == nil {
			plan.publication.state.Applied = "restart"
		}
		return result, err
	}
	if hotReloaded, err := svc.tryHotReloadRules(plan); err != nil {
		return nil, err
	} else if hotReloaded {
		return &model.ActionResponse{Success: true, Message: "routing and DNS rules hot-reloaded without restarting core"}, nil
	}
	return svc.restartCoreLaunch(plan, "config reload", prior)
}

// ApplyConfigRuntime atomically observes the core lifecycle and loads the
// applied configuration. Rollback callers can request restoring a core
// that was running before a failed reload.
func (svc *SingboxService) ApplyConfigRuntime(startIfStopped bool) (bool, error) {
	if err := svc.prepareStartConfig(); err != nil {
		return false, err
	}
	svc.lifecycleMu.Lock()
	defer svc.lifecycleMu.Unlock()
	wasRunning := svc.IsRunning()
	if wasRunning {
		_, err := svc.restart("config reload")
		return true, err
	}
	if startIfStopped {
		plan, err := svc.prepareCoreLaunch(false)
		if err != nil {
			return false, err
		}
		_, err = svc.startAndSync(plan)
		return false, err
	}
	return false, nil
}

func (svc *SingboxService) isRunning() bool {
	return svc.embeddedRun != nil
}

func (svc *SingboxService) IsRunning() bool {
	svc.mu.Lock()
	defer svc.mu.Unlock()
	return svc.isRunning()
}

func (svc *SingboxService) IsInstalledAndConfigured() bool {
	_, configured, err := svc.paths.ActiveConfigPath()
	return err == nil && configured
}

func (svc *SingboxService) broadcastRuntimeStatus(status model.RuntimeStatus) {
	resp := model.RuntimeResponse{Status: status, Version: svc.getVersion(), CoreMode: "embedded"}
	if status == model.RuntimeRunning {
		coreUptimeSeconds := int64(time.Since(svc.coreStartedAt).Seconds())
		resp.CoreUptimeSeconds = &coreUptimeSeconds
		resp.ProxyPort = mixedInboundPort(svc.embeddedRun.config)
	}
	svc.realtime.Broadcast("runtime.status", resp)
}

func (svc *SingboxService) getVersion() string {
	return svc.embeddedCore.Version()
}

func cleanLogLine(line string) string {
	line = ansiEscapePattern.ReplaceAllString(line, "")
	return redactAccessToken(line)
}

func redactAccessToken(value string) string {
	return logging.RedactAccessToken(value)
}

func embeddedStartupErrorMessage(message string) string {
	lower := strings.ToLower(message)
	if strings.Contains(lower, "configure tun interface") && strings.Contains(lower, "access is denied") {
		return "TUN mode startup failed: Windows refused to create TUN webcard, running AckWrap as administrator"
	}
	if strings.Contains(lower, "auto-redirect") || strings.Contains(lower, "auto_redirect") || strings.Contains(lower, "nftables") {
		return "OpenWrt Transparency Agent startup failed: sing-box cannot configure nftables/fw4, please confirm that running in root or CAP_NET_ADMIN and using fw4/nftables; core error:" + message
	}
	if strings.Contains(lower, "configure tun interface") && (strings.Contains(lower, "operation not permitted") || strings.Contains(lower, "permission denied")) {
		return "TUN interface configuration denied. Check IPv4/IPv6 support for new interfaces and network permissions"
	}
	return message
}

type clashAPIResponseError struct {
	statusCode int
	message    string
}

func (err *clashAPIResponseError) Error() string {
	if err.message != "" {
		return fmt.Sprintf("Clash API returned HTTP %d: %s", err.statusCode, err.message)
	}
	return fmt.Sprintf("Clash API returned HTTP %d", err.statusCode)
}

func (svc *SingboxService) requestClashAPI(method, path string) error {
	settings, err := svc.store.GetExperimentalSettings()
	if err != nil {
		return fmt.Errorf("read Clash API settings: %w", err)
	}
	port := "9090"
	secret := ""
	if settings != nil {
		if settings.ClashAPIPort != "" {
			port = settings.ClashAPIPort
		}
		secret = settings.ClashAPISecret
	}
	portNumber, err := strconv.Atoi(port)
	if err != nil || portNumber < 1 || portNumber > 65535 {
		return fmt.Errorf("invalid Clash API port")
	}
	target := "http://" + net.JoinHostPort("127.0.0.1", strconv.Itoa(portNumber)) + path
	if err := requestClashAPI(method, target, secret); err != nil {
		return err
	}
	return nil
}

func requestClashAPI(method, target, secret string) error {
	req, err := http.NewRequest(method, target, nil)
	if err != nil {
		return err
	}
	httpclient.SetBrowserUserAgent(req)
	if secret != "" {
		req.Header.Set("Authorization", "Bearer "+secret)
	}
	resp, err := (&http.Client{Timeout: 5 * time.Second}).Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	body, _ := io.ReadAll(io.LimitReader(resp.Body, 4096))
	if resp.StatusCode < http.StatusOK || resp.StatusCode >= http.StatusMultipleChoices {
		var payload struct {
			Message string `json:"message"`
		}
		_ = json.Unmarshal(body, &payload)
		return &clashAPIResponseError{statusCode: resp.StatusCode, message: strings.TrimSpace(payload.Message)}
	}
	return nil
}

func (svc *SingboxService) NetworkCheck() (*model.MaintenanceCheckResponse, error) {
	logging.Info("core.network_check", "checking core readiness")
	return svc.networkCheck(), nil
}

type activeTUNState struct {
	Enabled                  bool
	InterfaceName            string
	IPv4                     bool
	IPv6                     bool
	ManagesRoutes            bool
	AutoRedirect             bool
	RouteManagingInbounds    int
	ExpectedIPv4             bool
	ExpectedIPv6             bool
	AutoRouteWithoutRedirect bool
	CleanupIdentityError     string
	DNSMasqTakeover          bool
	DeviceDNSCIDRs           []string
	DeviceSources            []string
	DeviceMAC                bool
	FakeIPCIDRs              []string
}

func readActiveTUNState(configPath string) (activeTUNState, error) {
	data, err := os.ReadFile(configPath)
	if err != nil {
		return activeTUNState{}, err
	}
	return parseActiveTUNState(data)
}

func parseActiveTUNState(data []byte) (activeTUNState, error) {
	var config struct {
		DNS      *struct{} `json:"dns"`
		Inbounds []struct {
			Tag                           string                     `json:"tag"`
			Type                          string                     `json:"type"`
			Listen                        string                     `json:"listen"`
			ListenPort                    int                        `json:"listen_port"`
			InterfaceName                 string                     `json:"interface_name"`
			Address                       badoption.Listable[string] `json:"address"`
			AutoRoute                     bool                       `json:"auto_route"`
			AutoRedirect                  bool                       `json:"auto_redirect"`
			IPRoute2TableIndex            json.RawMessage            `json:"iproute2_table_index"`
			IPRoute2RuleIndex             json.RawMessage            `json:"iproute2_rule_index"`
			AutoRedirectFallbackRuleIndex json.RawMessage            `json:"auto_redirect_iproute2_fallback_rule_index"`
			AutoRedirectInputMark         json.RawMessage            `json:"auto_redirect_input_mark"`
			AutoRedirectOutputMark        json.RawMessage            `json:"auto_redirect_output_mark"`
			AutoRedirectResetMark         json.RawMessage            `json:"auto_redirect_reset_mark"`
		} `json:"inbounds"`
		Route struct {
			Rules []map[string]json.RawMessage `json:"rules"`
		} `json:"route"`
	}
	if err := singjson.Unmarshal(data, &config); err != nil {
		return activeTUNState{}, err
	}
	fakeIPs, err := configDeviceFakeIPCIDRs(data)
	if err != nil {
		return activeTUNState{}, err
	}
	state := activeTUNState{FakeIPCIDRs: fakeIPs}
	dnsInboundPresent := false
	deviceDNSPresent := false
	for index, inbound := range config.Inbounds {
		if inbound.Tag == deviceMACInboundTag || inbound.Tag == deviceMACDNSInboundTag {
			state.DeviceMAC = true
		}
		if inbound.Tag == deviceDNSInboundTag {
			if inbound.Type != "direct" || inbound.Listen != "::" || inbound.ListenPort != deviceDNSPort {
				return activeTUNState{}, fmt.Errorf("Invalid device DNS entry configuration")
			}
			deviceDNSPresent = true
		}
		if inbound.Tag == dnsInboundTag {
			if inbound.Type != "direct" || inbound.Listen != "127.0.0.1" || inbound.ListenPort != defaultDNSInboundPort {
				return activeTUNState{}, fmt.Errorf("Ackwrap DNS entry configuration is invalid")
			}
			dnsInboundPresent = true
		}
		if inbound.Type != "tun" {
			continue
		}
		managesRoutes := inbound.AutoRoute || inbound.AutoRedirect
		if !state.Enabled || managesRoutes {
			state.InterfaceName = inbound.InterfaceName
		}
		state.Enabled = true
		if managesRoutes {
			state.ManagesRoutes = true
			state.RouteManagingInbounds++
			state.AutoRedirect = state.AutoRedirect || inbound.AutoRedirect
			state.AutoRouteWithoutRedirect = state.AutoRouteWithoutRedirect || inbound.AutoRoute && !inbound.AutoRedirect
			identityFields := []struct {
				name string
				raw  json.RawMessage
				want uint64
			}{
				{name: "iproute2_table_index", raw: inbound.IPRoute2TableIndex, want: defaultIPRoute2TableIndex},
				{name: "iproute2_rule_index", raw: inbound.IPRoute2RuleIndex, want: defaultIPRoute2RuleIndex},
				{name: "auto_redirect_iproute2_fallback_rule_index", raw: inbound.AutoRedirectFallbackRuleIndex, want: defaultFallbackRuleIndex},
				{name: "auto_redirect_input_mark", raw: inbound.AutoRedirectInputMark, want: defaultAutoRedirectInputMark},
				{name: "auto_redirect_output_mark", raw: inbound.AutoRedirectOutputMark, want: defaultAutoRedirectMark},
				{name: "auto_redirect_reset_mark", raw: inbound.AutoRedirectResetMark, want: defaultAutoRedirectResetMark},
			}
			for _, field := range identityFields {
				value, present, parseErr := parseOptionalTUNUint(field.raw)
				if parseErr != nil {
					return activeTUNState{}, fmt.Errorf("parse TUN inbound %d %s: %w", index, field.name, parseErr)
				}
				if present && value != 0 && value != field.want && state.CleanupIdentityError == "" {
					state.CleanupIdentityError = fmt.Sprintf("TUN inbound %d uses non-default %s=%d; cleanup identity requires %d", index, field.name, value, field.want)
				}
			}
		}
		for _, address := range inbound.Address {
			prefix, err := netip.ParsePrefix(address)
			if err != nil {
				continue
			}
			if prefix.Addr().Is4() {
				state.IPv4 = true
				state.ExpectedIPv4 = state.ExpectedIPv4 || managesRoutes
			} else if prefix.Addr().Is6() {
				state.IPv6 = true
				state.ExpectedIPv6 = state.ExpectedIPv6 || managesRoutes
			}
		}
	}
	if deviceDNSPresent {
		if !state.Enabled || !state.AutoRedirect || config.DNS == nil {
			return activeTUNState{}, fmt.Errorf("Device DNS takeover requires TUN auto_redirect and a DNS configuration")
		}
		for _, rule := range config.Route.Rules {
			var inbound, action string
			_ = json.Unmarshal(rule["inbound"], &inbound)
			_ = json.Unmarshal(rule["action"], &action)
			if inbound != deviceDNSInboundTag || action != "hijack-dns" {
				continue
			}
			var cidrs []string
			if err := json.Unmarshal(rule["source_ip_cidr"], &cidrs); err != nil {
				return activeTUNState{}, fmt.Errorf("The device DNS source configuration is invalid")
			}
			normalized, err := normalizeDeviceCIDRs(cidrs)
			if err != nil {
				return activeTUNState{}, err
			}
			state.DeviceDNSCIDRs = appendUniqueStrings(state.DeviceDNSCIDRs, normalized...)
		}
		if len(state.DeviceDNSCIDRs) == 0 {
			return activeTUNState{}, fmt.Errorf("Device DNS take-over lacked source limits")
		}
	}
	dnsHijackRulePresent := false
	if len(config.Route.Rules) > 0 && len(config.Route.Rules[0]) == 2 {
		var inboundTag, action string
		inboundErr := json.Unmarshal(config.Route.Rules[0]["inbound"], &inboundTag)
		actionErr := json.Unmarshal(config.Route.Rules[0]["action"], &action)
		dnsHijackRulePresent = inboundErr == nil && actionErr == nil && inboundTag == dnsInboundTag && action == "hijack-dns"
	}
	state.DNSMasqTakeover = state.Enabled && config.DNS != nil && dnsInboundPresent && dnsHijackRulePresent
	return state, nil
}

func parseOptionalTUNUint(raw json.RawMessage) (uint64, bool, error) {
	value := strings.TrimSpace(string(raw))
	if value == "" || value == "null" {
		return 0, false, nil
	}
	if strings.HasPrefix(value, `"`) {
		var text string
		if err := json.Unmarshal(raw, &text); err != nil {
			return 0, true, err
		}
		value = strings.TrimSpace(text)
	}
	parsed, err := strconv.ParseUint(value, 0, 32)
	if err != nil {
		return 0, true, fmt.Errorf("expected an unsigned 32-bit integer: %w", err)
	}
	return parsed, true, nil
}

func validateLinuxTUNCompatibility(state activeTUNState) error {
	if !state.ManagesRoutes {
		return nil
	}
	if state.RouteManagingInbounds != 1 {
		return fmt.Errorf("Linux route-managing TUN requires exactly one route-managing inbound, found %d", state.RouteManagingInbounds)
	}
	if !state.ExpectedIPv4 && !state.ExpectedIPv6 {
		return fmt.Errorf("Linux route-managing TUN requires at least one parseable IPv4 or IPv6 address family")
	}
	if state.AutoRouteWithoutRedirect {
		return fmt.Errorf("Linux auto_route without auto_redirect is not lifecycle-safe and cannot be started")
	}
	if state.CleanupIdentityError != "" {
		return fmt.Errorf("Linux TUN cleanup identity mismatch: %s", state.CleanupIdentityError)
	}
	return nil
}

func (svc *SingboxService) networkCheck() *model.MaintenanceCheckResponse {
	checks := make([]model.MaintenanceCheck, 0, 5)
	add := func(key, label, status, message string) {
		checks = append(checks, model.MaintenanceCheck{Key: key, Label: label, Status: status, Message: message})
	}

	add("binary", "Core procedures", "pass", "sing-box embedded to Ackwrap")

	configPath, configPresent, configPathErr := svc.paths.ActiveConfigPath()
	if configPathErr != nil {
		add("config", "Configuration File", "fail", "Could not read current configuration status")
	} else if !configPresent {
		add("config", "Configuration File", "fail", "No configuration file currently available")
	} else if _, err := svc.validateActiveConfig(); err != nil {
		add("config", "Configuration File", "fail", "Current configuration is not verified by sing-box")
	} else {
		add("config", "Configuration File", "pass", "Current Configuration Validation")
	}

	status, _, _ := svc.embeddedRuntimeStatus()
	if status == model.RuntimeRunning {
		add("process", "Embedded Core Examples", "pass", "sing-box core is running")
		if err := svc.requestClashAPI(http.MethodGet, "/version"); err != nil {
			add("clash_api", "Clash API Port", "fail", "Clash API is not accessible. Check port and key settings")
		} else {
			add("clash_api", "Clash API Port", "pass", "Clash API is accessible regularly")
		}
	} else {
		add("process", "Embedded Core Examples", "warn", "sing-box Core is currently not running")
		add("clash_api", "Clash API Port", "warn", "Clash API will only be tested after core starts")
	}

	if goruntime.GOOS == "windows" {
		if err := exec.Command("net", "session").Run(); err != nil {
			add("administrator", "Administrator Permissions", "warn", "The current process may not have administrator privileges and TUN and system maintenance operations may fail")
		} else {
			add("administrator", "Administrator Permissions", "pass", "The current process has administrator privileges")
		}
	} else if goruntime.GOOS == "darwin" {
		if os.Geteuid() != 0 {
			add("tun_permission", "TUN administrative privileges", "warn", "MacOS utun and group routers need to run with root privileges")
		} else {
			add("tun_permission", "TUN administrative privileges", "pass", "Current Process Runs as root")
		}
	} else if goruntime.GOOS == "linux" && configPathErr == nil && configPresent {
		tunState, err := readActiveTUNState(configPath)
		if err != nil {
			add("tun_config", "TUN Configuration", "warn", "Unable to parse TUN status of active configuration")
		} else if tunState.Enabled {
			if os.Geteuid() != 0 {
				add("tun_permission", "TUN administrative privileges", "warn", "The current process is not root; OpenWrt Transparency Agent requires CAP_NET_ADMIN and nftables admins")
			} else {
				add("tun_permission", "TUN administrative privileges", "pass", "Current Process Runs as root")
			}
			forwarding, err := os.ReadFile("/proc/sys/net/ipv4/ip_forward")
			if err != nil {
				add("ip_forward", "IPv4 Forward", "warn", "Unable to read net.ipv4.ip_forward; please confirm OpenWrt LAN forward enabled")
			} else if strings.TrimSpace(string(forwarding)) != "1" {
				add("ip_forward", "IPv4 Forward", "warn", "net.ipv4.ip_forward is not enabled, the TUN is available but cannot be transparent about the LAN device")
			} else {
				add("ip_forward", "IPv4 Forward", "pass", "IPv4 LAN forwarding enabled")
			}
			if !tunState.IPv6 {
				add("ipv6_forward", "IPv6 Forward", "warn", "Active TUN does not configure IPv6 address, LAN IPv6 traffic may bypass proxy")
			} else {
				forwarding, err := os.ReadFile("/proc/sys/net/ipv6/conf/all/forwarding")
				if err != nil {
					add("ipv6_forward", "IPv6 Forward", "warn", "Unable to read IPv6 forwarding; please confirm OpenWrt IPv6 LAN is enabled")
				} else if strings.TrimSpace(string(forwarding)) != "1" {
					add("ipv6_forward", "IPv6 Forward", "warn", "IPv6 forwarding not enabled, LAN IPv6 traffic may bypass agent")
				} else {
					add("ipv6_forward", "IPv6 Forward", "pass", "IPv6 LAN forwarding enabled")
				}
			}
		}
	}

	success := true
	for _, check := range checks {
		if check.Status == "fail" {
			success = false
			break
		}
	}
	return &model.MaintenanceCheckResponse{Success: success, Checks: checks}
}

type systemDNSFlushCommand struct {
	name string
	path string
	args []string
}

func systemDNSFlushCommands(platform string, lookPath func(string) (string, error)) []systemDNSFlushCommand {
	if platform == "windows" {
		return []systemDNSFlushCommand{{name: "ipconfig", path: "ipconfig", args: []string{"/flushdns"}}}
	}
	if platform == "darwin" {
		return []systemDNSFlushCommand{{name: "dscacheutil", path: "/usr/bin/dscacheutil", args: []string{"-flushcache"}}}
	}
	if platform != "linux" {
		return nil
	}
	path, err := lookPath("ubus")
	if err != nil {
		return nil
	}
	return []systemDNSFlushCommand{{
		name: "OpenWrt dnsmasq",
		path: path,
		args: []string{"call", "service", "signal", `{"name":"dnsmasq","signal":1}`},
	}}
}

var flushSystemDNS = flushSystemDNSDefault

func flushSystemDNSDefault() error {
	commands := systemDNSFlushCommands(goruntime.GOOS, exec.LookPath)
	if len(commands) == 0 {
		return nil
	}
	failures := make([]string, 0, len(commands))
	for _, command := range commands {
		ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
		output, err := exec.CommandContext(ctx, command.path, command.args...).CombinedOutput()
		cancel()
		if err == nil {
			logging.Info("core.flush_dns", "DNS cache flushed successfully via %s", command.name)
			return nil
		}
		details := strings.Join(strings.Fields(string(output)), " ")
		if len(details) > 512 {
			details = details[:512]
		}
		logging.Error("core.flush_dns", "%s failed: %v, output: %s", command.name, err, details)
		failure := fmt.Sprintf("%s: %v", command.name, err)
		if details != "" {
			failure += ": " + details
		}
		failures = append(failures, failure)
	}
	return fmt.Errorf("Clearing system DNS cache failed: %s", strings.Join(failures, "; "))
}
