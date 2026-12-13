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

// A confirmation is valid for one pair of exact revisions and one operation.
// A second edit, a different selected file, or a changed baseline invalidates it.
func configApprovalRevision(selected bool, before, after *coreConfigSnapshot, protected bool) string {
	data, _ := json.Marshal([]any{selected, before, after, protected})
	return coreConfigDigest(data)
}

func (s *ConfigGeneratorService) publishChanges(selected bool, revision string, state *ConfigReconcileState) (*model.ActionResponse, error) {
	core, ok := s.singbox.(*SingboxService)
	if !ok || core == nil {
		return nil, errors.New("core unavailable")
	}
	var initial *coreConfigSnapshot
	reply, err := core.reloadConfig(func() (*coreLaunchConfig, error) {
		before, err := readAppliedCoreConfig(s.paths)
		if err != nil {
			return nil, err
		}
		if before == nil {
			if err := core.recoverySnapshotRequired(); err != nil {
				return nil, err
			}
		}
		var plan *coreLaunchConfig
		if selected {
			plan, err = core.prepareCoreLaunch(true)
		} else {
			candidate, genErr := s.automaticSnapshot(before)
			if genErr != nil {
				return nil, genErr
			}
			plan, err = core.checkCoreLaunch(candidate)
		}
		if err != nil {
			return nil, err
		}
		after := plan.snapshot
		changes, err := deviceConfigChanges(before, after)
		if err != nil {
			return nil, err
		}
		// Explicitly reloading a plain hand-written file is already a user
		// action. Keep reviewing unverified source-based routing and never
		// automatically replace an unmanaged configuration without approval.
		if selected && changes.Unmanaged && !hasSourcePolicy(before.Data) && !hasSourcePolicy(after.Data) {
			changes.Unmanaged = false
		}
		settings, err := s.store.GetGeneralSettings()
		if err != nil {
			return nil, err
		}
		digest := configApprovalRevision(selected, before, after, settings.DeviceProtectionEnabled)
		if changes != (DeviceConfigChanges{}) && digest != revision {
			state.Changes = &changes
			state.Revision = digest
			return nil, ErrConfigConfirmation
		}
		if revision != "" && revision != digest {
			return nil, ErrStaleConfirmation
		}
		current, err := readAppliedCoreConfig(s.paths)
		if err != nil {
			return nil, err
		}
		if configApprovalRevision(selected, current, after, settings.DeviceProtectionEnabled) != digest {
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
		state.Stopped = !core.IsRunning()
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
