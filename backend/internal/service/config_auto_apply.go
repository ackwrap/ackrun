package service

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"

	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/model"
)

var ErrConfigConfirmation = errors.New("configuration requires confirmation")
var ErrStaleConfirmation = errors.New("configuration changed; review the latest changes")

func (s *ConfigGeneratorService) automaticSnapshot(applied *coreConfigSnapshot) (*coreConfigSnapshot, error) {
	release := s.store.HoldConfigSnapshot()
	defer release()
	s.configMu.Lock()
	defer s.configMu.Unlock()
	policy, err := captureCoreRoutingPolicy(s.store)
	if err != nil {
		return nil, err
	}
	var req model.ConfigGenerateRequest
	if applied != nil && applied.Manifest != nil {
		req = applied.Manifest.Request
		if applied.Manifest.Legacy {
			if err := recoverLegacyInbounds(applied.Data, &req); err != nil {
				return nil, err
			}
		}
	} else {
		current, err := s.currentGenerateRequest()
		if err != nil {
			return nil, err
		}
		req = *current
	}
	result, candidate, err := s.renderManagedConfig(policy, req)
	if err != nil {
		return nil, err
	}
	if !result.Valid {
		return nil, fmt.Errorf("configuration validation failed: %s", result.Error)
	}
	if applied != nil {
		candidate.BaseDigest = applied.BaseDigest
	}
	return candidate, nil
}

// Missing recovery state and corrupt snapshots must still block all
// unattended launches. A reviewed, valid selection can repair either one.
func (s *ConfigGeneratorService) approvalBaseline(core *SingboxService, selected bool) (*coreConfigSnapshot, string, error) {
	before, err := readAppliedCoreConfig(s.paths)
	if err == nil && before == nil {
		err = core.recoverySnapshotRequired()
	}
	if err == nil || !selected {
		return before, "", err
	}
	damaged, readErr := os.ReadFile(s.paths.AppliedCoreConfigPath())
	if readErr != nil && !os.IsNotExist(readErr) {
		return nil, "", readErr
	}
	token := "missing"
	if readErr == nil {
		token = coreConfigDigest(damaged)
	}
	if core.deviceProtection != nil {
		sources, err := core.deviceProtection.Sources()
		if err != nil {
			return nil, "", err
		}
		data, _ := json.Marshal(sources)
		token += coreConfigDigest(data)
	}
	return nil, token, nil
}

// Bind approval to the operation, both exact revisions, and the guard.
func (s *ConfigGeneratorService) approvalRevision(operation string, before, after *coreConfigSnapshot, recovery string) (string, error) {
	settings, err := s.store.GetGeneralSettings()
	if err != nil {
		return "", err
	}
	data, err := json.Marshal([]any{operation, before, after, settings.DeviceProtectionEnabled, recovery})
	if err != nil {
		return "", err
	}
	return coreConfigDigest(data), nil
}

func publicationChanges(before, after *coreConfigSnapshot, selected bool) (DeviceConfigChanges, error) {
	changes, err := deviceConfigChanges(before, after)
	if err != nil {
		return changes, err
	}
	// Explicit file operations can replace plain configurations, but cannot
	// silently replace unverified source routing or change device bindings.
	if selected && changes.Unmanaged && !hasSourcePolicy(before.Data) && !hasSourcePolicy(after.Data) {
		changes.Unmanaged = false
	}
	if selected && before == nil && after.Manifest == nil && hasSourcePolicy(after.Data) {
		changes.Unmanaged = true
	}
	return changes, nil
}

func (s *ConfigGeneratorService) publicationCandidate(core *SingboxService, before *coreConfigSnapshot, selected bool) (*coreLaunchConfig, string, error) {
	if selected {
		plan, err := core.prepareCoreLaunch(true)
		return plan, "selection", err
	}
	candidate, err := s.automaticSnapshot(before)
	if err != nil {
		return nil, "", err
	}
	plan, err := core.checkCoreLaunch(candidate)
	return plan, "database", err
}

// Called with the core stopped under lifecycleMu. Rebuild the exact review
// against the last applied baseline, including the device protection setting.
func (s *ConfigGeneratorService) upgradeLaunch(core *SingboxService, pending ConfigReconcileState) (*coreLaunchConfig, error) {
	before, err := readAppliedCoreConfig(s.paths)
	if err != nil || before == nil || before.NarrowAfterStart {
		return nil, err
	}
	plan, operation, err := s.publicationCandidate(core, before, pending.Selected)
	if err != nil {
		return nil, err
	}
	changes, err := publicationChanges(before, plan.snapshot, pending.Selected)
	if err != nil || changes != (DeviceConfigChanges{}) || plan.switchProtection {
		return nil, err
	}
	revision, err := s.approvalRevision(operation+":restart", before, plan.snapshot, "")
	if err != nil || revision != pending.Revision {
		return nil, err
	}
	return plan, nil
}

func (s *ConfigGeneratorService) publishChanges(selected bool, revision string, state *ConfigReconcileState, onStart func()) (*model.ActionResponse, error) {
	core, ok := s.singbox.(*SingboxService)
	if !ok || core == nil {
		return nil, errors.New("core unavailable")
	}
	var initial *coreConfigSnapshot
	reply, err := core.reloadConfig(func() (*coreLaunchConfig, error) {
		// reloadConfig holds lifecycleMu through publication. A manual restart
		// must never become approval of a stopped configuration.
		if state.intent == reconcileRestart && !core.IsRunning() {
			return nil, ErrCoreNotReady
		}
		onStart()
		before, recovery, err := s.approvalBaseline(core, selected)
		if err != nil {
			return nil, err
		}
		plan, operation, err := s.publicationCandidate(core, before, selected)
		if err != nil {
			return nil, err
		}
		after := plan.snapshot
		state.Stopped = !core.IsRunning()
		changes, err := publicationChanges(before, after, selected)
		if err != nil {
			return nil, err
		}
		changes.Recovery = recovery != ""
		if !state.Stopped {
			if err := core.planPublication(plan, before, &changes, state); err != nil {
				return nil, err
			}
			// A WiFi requirement discovered at live-apply time is cached on
			// the running instance. After a stop/start, honor the exact same
			// restart review only if there is still no device change.
			if revision != "" && changes == (DeviceConfigChanges{}) {
				restartDigest, err := s.approvalRevision(operation+":restart", before, after, recovery)
				if err != nil {
					return nil, err
				}
				if revision == restartDigest {
					changes.Restart = true
					plan.publication.restart = true
				}
			}
			if changes.Restart {
				operation += ":restart"
			} else {
				plan.publication.reviewRestart = func() error {
					digest, err := s.approvalRevision(operation+":restart", before, after, recovery)
					if err != nil {
						return err
					}
					changes.Restart = true
					state.Revision = digest
					state.Changes = &changes
					return ErrConfigConfirmation
				}
			}
		}
		digest, err := s.approvalRevision(operation, before, after, recovery)
		if err != nil {
			return nil, err
		}
		if state.intent == reconcileReview && changes == (DeviceConfigChanges{}) {
			if before != nil && bytes.Equal(before.Data, after.Data) {
				return nil, errAlreadyApplied
			}
			changes.Replacement = true
		}
		// Recheck the actual diff under the lifecycle lock. A stale or
		// incomplete persisted summary must not grant device approval.
		restartMismatch := state.intent == reconcileRestart && !changes.restartOnly()
		if restartMismatch && changes == (DeviceConfigChanges{}) {
			return nil, ErrStaleConfirmation
		}
		if changes != (DeviceConfigChanges{}) && (digest != revision || restartMismatch) {
			state.Changes = &changes
			state.Revision = digest
			return nil, ErrConfigConfirmation
		}
		if revision != "" && revision != digest {
			return nil, ErrStaleConfirmation
		}
		current, currentRecovery, err := s.approvalBaseline(core, selected)
		if err != nil {
			return nil, err
		}
		latest, err := s.approvalRevision(operation, current, after, currentRecovery)
		if err != nil {
			return nil, err
		}
		if latest != digest {
			return nil, ErrStaleConfirmation
		}
		if !selected && before == nil {
			initial = after
			// Match the saved manifest identity for subsequent explicit reloads.
			record, err := json.Marshal(after.Manifest)
			if err != nil {
				return nil, err
			}
			after.BaseDigest = coreConfigDigest(append([]byte(after.Manifest.Digest), record...))
		}
		return plan, nil
	})
	if err == nil && initial != nil {
		// Bootstrap the file manager only after a successful first publication.
		// Do not overwrite an independently saved selection or manual preview.
		if seedErr := s.seedInitialFile(initial); seedErr != nil {
			logging.Error("config.reconcile", "Could not save initial file after publication: %v", seedErr)
		}
	}
	return reply, err
}

func (s *ConfigGeneratorService) seedInitialFile(snapshot *coreConfigSnapshot) error {
	configFileMu.Lock()
	defer configFileMu.Unlock()
	if _, exists, err := s.paths.ActiveConfigPath(); err != nil || exists {
		return err
	}
	if err := os.MkdirAll(s.paths.ConfigDir, 0755); err != nil {
		return err
	}
	record, err := json.Marshal(snapshot.Manifest)
	if err != nil {
		return err
	}
	if err := s.store.SetSavedCoreConfigManifest(filepath.Base(s.paths.ConfigPath), record); err != nil {
		return err
	}
	return writePrivateStateFile(s.paths.ConfigPath, snapshot.Data)
}

func hasSourcePolicy(data []byte) bool {
	return bytes.Contains(data, []byte(`"source_ip_cidr"`)) || bytes.Contains(data, []byte(`"source_mac_address"`))
}
