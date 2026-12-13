package service

import (
	"encoding/json"
	"errors"
	"os"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/model"
)

const configReconcileDebounce = 1200 * time.Millisecond

type configReconcileGenerator interface {
	publishChanges(bool, string, *ConfigReconcileState) (*model.ActionResponse, error)
}

type ConfigReconcileState struct {
	Status   string               `json:"status"`
	Revision string               `json:"revision,omitempty"`
	Changes  *DeviceConfigChanges `json:"changes,omitempty"`
	Selected bool                 `json:"selected,omitempty"`
	Stopped  bool                 `json:"stopped,omitempty"`
	Error    string               `json:"error,omitempty"`
}

// ConfigReconcileService coalesces data mutations into one validated config update.
type ConfigReconcileService struct {
	state ConfigReconcileState
	path  string

	generator configReconcileGenerator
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
			if json.Unmarshal(data, &svc.state) != nil || svc.state.Status == "started" || svc.state.Status == "queued" {
				svc.state = ConfigReconcileState{Status: "failed", Error: "interrupted"}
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

func (svc *ConfigReconcileService) Trigger(reason string) {
	svc.mu.Lock()
	defer svc.mu.Unlock()
	if svc.closed {
		return
	}
	if reason == "" {
		reason = "data.changed"
	}
	if len(svc.reasons) == 0 {
		svc.persist(ConfigReconcileState{Status: "queued"})
	}
	svc.reasons[reason] = struct{}{}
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
	if revision == "" && state.Status != "failed" {
		return state, ErrStaleConfirmation
	}
	_, state, err := svc.run("review", state.Selected, revision)
	return state, err
}

func (svc *ConfigReconcileService) ReloadSelected() (*model.ActionResponse, error) {
	svc.runMu.Lock()
	defer svc.runMu.Unlock()
	pending := svc.State()
	reply, _, err := svc.run("core.reload", true, "")
	// An explicit reload of the old file is not approval of database edits.
	// Keep the notice. A later review still validates both revisions.
	if err == nil && pending.Status == "confirmation_required" && !pending.Selected {
		svc.publish(pending, "review")
	}
	return reply, err
}

func (svc *ConfigReconcileService) run(reason string, selected bool, revision string) (*model.ActionResponse, ConfigReconcileState, error) {
	state := ConfigReconcileState{Status: "started", Selected: selected}
	svc.publish(state, reason)
	reply, err := svc.generator.publishChanges(selected, revision, &state)
	switch {
	case errors.Is(err, ErrConfigConfirmation):
		state.Status = "confirmation_required"
	case err != nil:
		state.Status = "failed"
		state.Error = "apply_failed"
		if errors.Is(err, ErrStaleConfirmation) {
			state.Error = "changed"
		}
		if errors.Is(err, ErrNoEnabledNodes) {
			state.Error = "missing_nodes"
		}
		logging.Error("config.reconcile", "Configuration application failed (%s): %v", reason, err)
	default:
		state.Status = "succeeded"
	}
	svc.publish(state, reason)
	return reply, state, err
}

// Persist only the pending intent and summary. Reopening never grants approval.
func (svc *ConfigReconcileService) persist(state ConfigReconcileState) {
	if svc.path == "" {
		return
	}
	var err error
	if state.Status == "succeeded" {
		err = os.Remove(svc.path)
		if os.IsNotExist(err) {
			return
		}
	} else {
		data, _ := json.Marshal(state)
		err = writePrivateStateFile(svc.path, data)
	}
	if err != nil {
		logging.Error("config.reconcile", "Could not persist reconciliation state: %v", err)
	}
}

func (svc *ConfigReconcileService) publish(state ConfigReconcileState, reason string) {
	svc.mu.Lock()
	svc.state = state
	if len(svc.reasons) == 0 {
		svc.persist(state)
	}
	svc.mu.Unlock()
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
