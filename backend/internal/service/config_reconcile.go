package service

import (
	"encoding/json"
	"errors"
	"os"
	"reflect"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/ackwrap/ackrun/internal/buildinfo"
	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/model"
)

var errAlreadyApplied = errors.New("configuration already applied")

const configReconcileDebounce = 1200 * time.Millisecond

type configReconcileGenerator interface {
	publishChanges(bool, string, *ConfigReconcileState, func()) (*model.ActionResponse, error)
}

// Persist both intents when a manual review and background updates overlap.
// Only the current operation can be approved by the clients.
type reconcileRecord struct {
	ConfigReconcileState
	Waiting *ConfigReconcileState `json:"waiting,omitempty"`
	Queued  bool                  `json:"queued,omitempty"`
	Version string                `json:"version,omitempty"`
}

// Intent is local to a single run. Restoring a pending review must never
// restore permission to apply it.
type reconcileIntent uint8

const (
	reconcileApply reconcileIntent = iota
	reconcileReview
	reconcileRestart
	reconcileParked
)

type ConfigReconcileState struct {
	Applied   string `json:"applied,omitempty"`
	intent    reconcileIntent
	ProxyMode string               `json:"proxy_mode,omitempty"`
	Status    string               `json:"status"`
	Revision  string               `json:"revision,omitempty"`
	Changes   *DeviceConfigChanges `json:"changes,omitempty"`
	Selected  bool                 `json:"selected,omitempty"`
	Stopped   bool                 `json:"stopped,omitempty"`
	Error     string               `json:"error,omitempty"`
}

// ConfigReconcileService coalesces data mutations into one validated config update.
type ConfigReconcileService struct {
	state           ConfigReconcileState
	waiting         *ConfigReconcileState // guarded by mu
	path            string
	upgradeRevision string // only the restart review inherited from an older release

	generator configReconcileGenerator
	settings  *SettingsService
	realtime  *RealtimeService
	debounce  time.Duration

	mu      sync.Mutex
	timer   *time.Timer
	reasons map[string]struct{}
	closed  bool
	runMu   sync.Mutex
}

func NewConfigReconcileService(generator *ConfigGeneratorService, realtime *RealtimeService) *ConfigReconcileService {
	svc := newConfigReconcileService(generator, realtime, configReconcileDebounce)
	if generator != nil && generator.paths != nil && generator.paths.DataDir != "" {
		svc.path = generator.paths.ConfigReconcilePath()
		data, err := os.ReadFile(svc.path)
		if err == nil {
			var record reconcileRecord
			if json.Unmarshal(data, &record) != nil {
				svc.state = ConfigReconcileState{Status: "failed", Error: "unknown_intent"}
			} else {
				svc.restore(record)
			}
		} else if !os.IsNotExist(err) {
			logging.Error("config.reconcile", "Failed to read outstanding reconciliation: %v", err)
		}
	}
	return svc
}

func newConfigReconcileService(generator configReconcileGenerator, realtime *RealtimeService, debounce time.Duration) *ConfigReconcileService {
	return &ConfigReconcileService{
		state:     ConfigReconcileState{Status: "idle"},
		generator: generator,
		realtime:  realtime,
		debounce:  debounce,
		reasons:   make(map[string]struct{}),
	}
}

func (state ConfigReconcileState) manualPending() bool {
	return (state.Selected || state.ProxyMode != "") && (state.Status == "confirmation_required" || state.Status == "failed")
}

func (state ConfigReconcileState) restartOnly() bool {
	return state.Status == "confirmation_required" && state.Revision != "" && !state.Stopped &&
		state.ProxyMode == "" && state.Changes != nil && state.Changes.restartOnly()
}

func reconcileVersion() string {
	return strings.TrimPrefix(strings.TrimSpace(buildinfo.Version), "v")
}

// A crash may occur between recording an automatic result and restoring
// a parked manual review. Never use that review as a database approval.
func (svc *ConfigReconcileService) restore(record reconcileRecord) {
	svc.state, svc.waiting = record.ConfigReconcileState, record.Waiting
	if svc.state.Status == "started" || svc.state.Status == "queued" {
		svc.state = ConfigReconcileState{Status: "failed", Error: "interrupted", Selected: svc.state.Selected}
	}
	if svc.waiting != nil {
		if svc.state.Status == "succeeded" {
			svc.state, svc.waiting = *svc.waiting, nil
		} else if svc.waiting.manualPending() {
			active := svc.state
			svc.state, svc.waiting = *svc.waiting, &active
		}
	}
	if record.Queued {
		retry := ConfigReconcileState{Status: "failed", Error: "interrupted"}
		if svc.state.manualPending() {
			svc.waiting = &retry
		} else {
			svc.state = retry
		}
	}
	// Older releases did not stamp the private review file. Subsequent
	// recoveries within one release must never authorize a new draft.
	current := reconcileVersion()
	if svc.state.restartOnly() && isSingboxVersion(current) &&
		(record.Version == "" || isSingboxVersion(record.Version) && compareSingboxVersions(record.Version, current) < 0) {
		svc.upgradeRevision = svc.state.Revision
	}
}

func (svc *ConfigReconcileService) Trigger(reason string) {
	svc.mu.Lock()
	defer svc.mu.Unlock()
	if svc.closed {
		return
	}
	if reason == "" {
		reason = "data.changed"
	}
	first := len(svc.reasons) == 0
	svc.reasons[reason] = struct{}{}
	if first {
		svc.persist(svc.state)
	}
	if svc.timer != nil {
		svc.timer.Stop()
	}
	svc.timer = time.AfterFunc(svc.debounce, svc.runPending)
	logging.Info("config.reconcile", "Configuration coordination has been arranged: %s", reason)
}

func (svc *ConfigReconcileService) runPending() {
	svc.runMu.Lock()
	defer svc.runMu.Unlock()
	svc.mu.Lock()
	if svc.closed || len(svc.reasons) == 0 {
		svc.mu.Unlock()
		return
	}
	reasons := make([]string, 0, len(svc.reasons))
	for reason := range svc.reasons {
		reasons = append(reasons, reason)
	}
	svc.reasons = make(map[string]struct{})
	svc.timer = nil
	svc.mu.Unlock()

	sort.Strings(reasons)
	pending := svc.State()
	if pending.manualPending() {
		svc.setWaiting(&pending)
		_, next, _ := svc.execute(strings.Join(reasons, ","), false, "", reconcileParked)
		if next.Status != "succeeded" {
			svc.setWaiting(&next)
		} else {
			svc.setWaiting(nil)
		}
		if pending.Selected && pending.Status == "confirmation_required" && next.Status == "succeeded" {
			svc.execute("refresh selection", true, "", reconcileReview)
		} else {
			svc.publish(pending, "review")
		}
		return
	}
	svc.run(strings.Join(reasons, ","), false, "")
}

func (svc *ConfigReconcileService) State() ConfigReconcileState {
	svc.mu.Lock()
	defer svc.mu.Unlock()
	return svc.state
}

func (svc *ConfigReconcileService) Resolve(revision string) (ConfigReconcileState, error) {
	svc.runMu.Lock()
	defer svc.runMu.Unlock()
	state := svc.State()
	if revision != "" && (state.Status != "confirmation_required" || state.Revision != revision) {
		return state, ErrStaleConfirmation
	}
	if state.Error == "unknown_intent" || revision == "" && state.Status != "failed" {
		return state, ErrStaleConfirmation
	}
	if state.ProxyMode != "" {
		err := svc.switchMode(state.ProxyMode, revision)
		// This client matched the active review above, but the current
		// policy no longer yields a replacement mode review. Retire the
		// intent rather than turning it into a retry of an unrelated edit.
		if revision != "" && errors.Is(err, ErrStaleConfirmation) && !svc.resumeWaiting() {
			svc.publish(ConfigReconcileState{Status: "idle"}, "proxy.mode.changed")
		}
		return svc.State(), err
	}
	_, state, err := svc.run("review", state.Selected, revision)
	return state, err
}

// Mode approval is separate from editing or reloading a file. Never
// interpret an old mode approval as permission to publish database changes.
func (svc *ConfigReconcileService) SetProxyMode(mode string) error {
	svc.runMu.Lock()
	defer svc.runMu.Unlock()
	return svc.switchMode(mode, "")
}

func (svc *ConfigReconcileService) switchMode(mode, revision string) error {
	if svc.settings == nil {
		return ErrStaleConfirmation
	}
	var review ConfigReconcileState
	err := svc.settings.changeProxyMode(mode, revision, &review)
	previous := svc.State()
	if errors.Is(err, ErrConfigConfirmation) {
		if (previous.Status == "confirmation_required" || previous.Status == "failed") && previous.ProxyMode == "" {
			return ErrConfigConfirmation
		}
		svc.publish(review, "proxy.mode")
	} else if err == nil && previous.ProxyMode != "" && previous.Status == "confirmation_required" {
		// A plain mode preference on a fresh installation is not a
		// configuration publication. Only finish a pending review here.
		svc.publish(ConfigReconcileState{Status: "succeeded", ProxyMode: mode, Stopped: true}, "proxy.mode")
		svc.resumeWaiting()
	}
	return err
}

// Start never confirms a device change. If the selected file needs review,
// surface that exact selection before launching anything. A successful start
// can make an older database review obsolete; compare it to the new baseline
// without publishing newer drafts.
func (svc *ConfigReconcileService) Start(core *SingboxService) (*model.ActionResponse, error) {
	svc.runMu.Lock()
	defer svc.runMu.Unlock()
	pending := svc.State()
	reply, err := core.Start()
	if pending.ProxyMode != "" || pending.Error == "unknown_intent" {
		return reply, err
	}
	outstanding := pending.Status == "confirmation_required" || pending.Status == "failed"
	if errors.Is(err, ErrConfigConfirmation) && core.paths.HasActiveConfigFile() {
		if outstanding && !pending.Selected {
			svc.setWaiting(&pending)
		}
		_, _, reviewErr := svc.execute("core.start", true, "", reconcileReview)
		if reviewErr != nil {
			return nil, reviewErr
		}
		return nil, ErrStaleConfirmation
	}
	if err == nil && outstanding {
		if _, _, reviewErr := svc.execute("refresh after start", pending.Selected, "", reconcileReview); reviewErr == nil {
			svc.resumeWaiting()
		}
	}
	return reply, err
}

// startUpgrade runs under runMu and lifecycleMu. Return false only when
// starting the previous snapshot is still safe.
func (svc *ConfigReconcileService) startUpgrade(core *SingboxService) (bool, error) {
	pending := svc.State()
	generator, ok := svc.generator.(*ConfigGeneratorService)
	if !ok || !pending.restartOnly() || pending.Revision != svc.upgradeRevision {
		return false, nil
	}
	plan, err := generator.upgradeLaunch(core, pending)
	if err != nil || plan == nil {
		logging.Info("config.reconcile", "Upgrade review no longer matches; restoring applied configuration")
		return false, nil
	}
	// Stamp the new version before starting. A crash must recover the last
	// applied snapshot instead of repeatedly attempting the same candidate.
	svc.mu.Lock()
	saved := svc.persist(pending)
	svc.mu.Unlock()
	if !saved {
		return false, nil
	}
	logging.Info("config.reconcile", "Starting upgraded core with pending restart-only configuration")
	_, err = core.startAndSync(plan)
	if err == nil {
		svc.publish(ConfigReconcileState{Status: "succeeded", Applied: "restart", Selected: pending.Selected}, "core.upgrade")
		return true, nil
	}
	if plan.published || core.IsRunning() || core.closing.Load() || errors.Is(err, errAckTierExit) {
		return true, err
	}
	logging.Error("config.reconcile", "Upgrade configuration failed to start; restoring applied configuration")
	return false, nil
}

// Restart applies an outstanding restart-only review through the same
// revision checks as Resolve. Other reviews stay pending across a restart
// of the applied snapshot. Scheduled restarts never enter this path.
func (svc *ConfigReconcileService) Restart(core *SingboxService) (*model.ActionResponse, error) {
	pending := svc.State()
	if !pending.restartOnly() {
		return core.Restart()
	}
	svc.runMu.Lock()
	defer svc.runMu.Unlock()
	if current := svc.State(); current.Status != pending.Status || current.Revision != pending.Revision {
		return nil, ErrStaleConfirmation
	}
	reply, _, err := svc.execute("core.restart", pending.Selected, pending.Revision, reconcileRestart)
	if err == nil {
		svc.resumeWaiting()
	}
	return reply, err
}

func (svc *ConfigReconcileService) ReloadSelected() (*model.ActionResponse, error) {
	svc.runMu.Lock()
	defer svc.runMu.Unlock()
	pending := svc.State()
	if !pending.Selected && pending.ProxyMode == "" && (pending.Status == "confirmation_required" || pending.Status == "failed") {
		svc.setWaiting(&pending)
	}
	reply, _, err := svc.run("core.reload", true, "")
	if err != nil && !errors.Is(err, ErrConfigConfirmation) && !pending.Selected && pending.Status == "confirmation_required" {
		svc.setWaiting(nil)
		svc.publish(pending, "review")
	}
	return reply, err
}

func (svc *ConfigReconcileService) setWaiting(state *ConfigReconcileState) {
	svc.mu.Lock()
	svc.waiting = state
	svc.mu.Unlock()
}

func (svc *ConfigReconcileService) run(reason string, selected bool, revision string) (*model.ActionResponse, ConfigReconcileState, error) {
	reply, state, err := svc.execute(reason, selected, revision, reconcileApply)
	if err == nil {
		svc.resumeWaiting()
		state = svc.State()
	}
	return reply, state, err
}

// resumeWaiting reports whether it published another operation.
func (svc *ConfigReconcileService) resumeWaiting() bool {
	svc.mu.Lock()
	waiting := svc.waiting
	svc.waiting = nil
	svc.mu.Unlock()
	if waiting == nil {
		return false
	}
	if waiting.ProxyMode != "" || waiting.Selected && waiting.Status == "failed" {
		svc.publish(*waiting, "retry")
		return true
	}
	// Re-evaluate against the new baseline. A previous failure (for
	// example a missing snapshot) may have been fixed by this operation.
	svc.execute("refresh review", waiting.Selected, "", reconcileReview)
	return true
}

func (svc *ConfigReconcileService) execute(reason string, selected bool, revision string, intent reconcileIntent) (*model.ActionResponse, ConfigReconcileState, error) {
	state := ConfigReconcileState{Status: "started", Selected: selected, intent: intent}
	started := false
	reply, err := svc.generator.publishChanges(selected, revision, &state, func() {
		started = true
		// Keep the open review stable during a background recheck. Still
		// journal the operation so interruption cannot lose the queued edit.
		if intent == reconcileParked || revision == "" && svc.State().Status == "confirmation_required" {
			svc.mu.Lock()
			svc.persist(state)
			svc.mu.Unlock()
		} else {
			svc.publish(state, reason)
		}
	})
	if intent == reconcileRestart && !started && err != nil {
		// The core stopped before we took the lifecycle lock. Keep the
		// original review on disk and do not broadcast a spurious failure.
		return nil, svc.State(), err
	}
	if errors.Is(err, errAlreadyApplied) {
		err = nil
	}
	state.intent = reconcileApply
	switch {
	case errors.Is(err, ErrConfigConfirmation):
		state.Status = "confirmation_required"
	case err != nil:
		state.Status = "failed"
		state.Error = "apply_failed"
		if errors.Is(err, ErrStaleConfirmation) {
			state.Error = "changed"
		}
		switch {
		case errors.Is(err, errLiveDNSFlush) && errors.Is(err, errLiveExposureSync):
			state.Error = "post_sync"
		case errors.Is(err, errLiveExposureSync):
			state.Error = "exposure_sync"
		case errors.Is(err, errLiveDNSFlush):
			state.Error = "dns_flush"
		}
		if errors.Is(err, ErrNoEnabledNodes) {
			state.Error = "missing_nodes"
		}
		logging.Error("config.reconcile", "Configuration application failed (%s): %v", reason, err)
	default:
		state.Status = "succeeded"
	}
	if intent != reconcileParked {
		svc.publish(state, reason)
	}
	return reply, state, err
}

// Persist only the pending intent and summary. Reopening never grants approval.
func (svc *ConfigReconcileService) persist(state ConfigReconcileState) bool {
	if svc.path == "" {
		return false
	}
	var err error
	if (state.Status == "succeeded" || state.Status == "idle") && svc.waiting == nil && len(svc.reasons) == 0 {
		err = os.Remove(svc.path)
		if os.IsNotExist(err) {
			return true
		}
	} else {
		data, _ := json.Marshal(reconcileRecord{
			ConfigReconcileState: state, Waiting: svc.waiting, Queued: len(svc.reasons) > 0, Version: reconcileVersion(),
		})
		err = writePrivateStateFile(svc.path, data)
	}
	if err != nil {
		logging.Error("config.reconcile", "Could not persist reconciliation state: %v", err)
	}
	return err == nil
}

func (svc *ConfigReconcileService) publish(state ConfigReconcileState, reason string) {
	svc.mu.Lock()
	duplicate := state.Status == "confirmation_required" && reflect.DeepEqual(svc.state, state)
	svc.state = state
	svc.persist(state)
	svc.mu.Unlock()
	if duplicate {
		return
	}
	logging.Info("config.reconcile", "Configuration %s (%s)", state.Status, reason)
	if svc.realtime != nil {
		svc.realtime.Broadcast("config.reconcile", struct {
			ConfigReconcileState
			Reason string `json:"reason"`
		}{state, reason})
	}
}

func (svc *ConfigReconcileService) Close() {
	svc.mu.Lock()
	svc.closed = true
	if svc.timer != nil {
		svc.timer.Stop()
	}
	svc.mu.Unlock()
	svc.runMu.Lock()
	svc.runMu.Unlock()
}

func (svc *ConfigReconcileService) SetModeSettings(settings *SettingsService) {
	svc.settings = settings
}
