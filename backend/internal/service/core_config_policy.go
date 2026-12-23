package service

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"slices"

	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/paths"
	"github.com/ackwrap/ackrun/internal/store"
)

// Each published config records its approved routing policy. Background
// maintenance uses this snapshot. The mutation worker builds a new policy
// from the database and reviews device changes before publication.
type coreRoutingPolicy struct {
	SubscriptionVersions map[int64]string              `json:"subscription_versions,omitempty"`
	Rules                []model.RouteRule             `json:"rules"`
	Collections          []*model.ProxyCollection      `json:"collections"`
	Subscriptions        []model.RouteRuleSubscription `json:"subscriptions"`
}

type coreConfigManifest struct {
	Digest  string                      `json:"digest"`
	Policy  *coreRoutingPolicy          `json:"policy"`
	Request model.ConfigGenerateRequest `json:"request"`
	Sources []string                    `json:"sources"`
	Legacy  bool                        `json:"legacy,omitempty"`
}

// The saved file is a candidate, not the source of truth for boot/recovery.
// BaseDigest identifies the last explicitly selected file even if automatic
// node/settings reconciliation has since prepared different runtime bytes.
type coreConfigSnapshot struct {
	Data             []byte              `json:"data"`
	Manifest         *coreConfigManifest `json:"manifest,omitempty"`
	BaseDigest       string              `json:"base_digest"`
	NarrowAfterStart bool                `json:"narrow_after_start,omitempty"`
	invalidSelection bool
}

func coreConfigDigest(data []byte) string {
	digest := sha256.Sum256(data)
	return hex.EncodeToString(digest[:])
}

func captureCoreRoutingPolicy(db *store.Store) (*coreRoutingPolicy, error) {
	rules, err := db.ListRouteRules()
	if err != nil {
		return nil, err
	}
	collections, err := db.ListProxyCollections()
	if err != nil {
		return nil, err
	}
	subscriptions, err := db.ListRouteRuleSubscriptions()
	if err != nil {
		return nil, err
	}
	versions := make(map[int64]string)
	for i, sub := range subscriptions {
		// Version the core cache key by content, never by a path, URL or
		// synchronization time. An identical refresh is a no-op.
		if sub.Enabled && sub.CachedPath != "" {
			file, openErr := os.Open(sub.CachedPath)
			if openErr == nil {
				hash := sha256.New()
				size, copyErr := io.Copy(hash, file)
				file.Close()
				if copyErr != nil {
					return nil, fmt.Errorf("read rule subscription %d", sub.ID)
				}
				if size > 0 {
					versions[sub.ID] = hex.EncodeToString(hash.Sum(nil))
				}
			} else if !os.IsNotExist(openErr) {
				return nil, fmt.Errorf("open rule subscription %d", sub.ID)
			}
		}
		// Snapshot only references used by the renderer. Credentials,
		// refresh state and remote contents belong to the content service.
		subscriptions[i] = model.RouteRuleSubscription{
			ID: sub.ID, Tag: sub.Tag, Enabled: sub.Enabled, Format: sub.Format,
		}
	}
	return &coreRoutingPolicy{Rules: rules, Collections: collections, Subscriptions: subscriptions, SubscriptionVersions: versions}, nil
}

func (s *ConfigGeneratorService) withRoutingPolicy(policy *coreRoutingPolicy) *ConfigGeneratorService {
	return &ConfigGeneratorService{
		store: s.store, paths: s.paths, singbox: s.singbox,
		readCoreVersion: s.readCoreVersion, checkCoreConfig: s.checkCoreConfig,
		dnsmasqSupported: s.dnsmasqSupported, nodeBypassLookup: s.nodeBypassLookup,
		runtimeAPISecret: s.runtimeAPISecret, routingPolicy: policy, previewMode: s.previewMode,
	}
}

func (s *ConfigGeneratorService) routeRules() ([]model.RouteRule, error) {
	if s.routingPolicy != nil {
		return s.routingPolicy.Rules, nil
	}
	return s.store.ListRouteRules()
}

func (s *ConfigGeneratorService) routeCollections() ([]*model.ProxyCollectionWithNodes, error) {
	if s.routingPolicy != nil {
		return s.store.ResolveProxyCollections(s.routingPolicy.Collections)
	}
	return s.store.ListProxyCollectionsWithNodes()
}

func (s *ConfigGeneratorService) routeSubscriptions() ([]model.RouteRuleSubscription, error) {
	if s.routingPolicy != nil {
		return s.routingPolicy.Subscriptions, nil
	}
	return s.store.ListRouteRuleSubscriptions()
}

func (s *ConfigGeneratorService) generateCandidateLocked(req *model.ConfigGenerateRequest) (*model.ConfigGenerateResponse, error) {
	s.discardGeneratedConfig()
	policy, err := captureCoreRoutingPolicy(s.store)
	if err != nil {
		return nil, err
	}
	worker := s.withRoutingPolicy(policy)
	result, err := worker.generateLocked(req)
	if err != nil || !result.Valid {
		return result, err
	}
	_, manifest, err := worker.snapshotGeneratedConfig(result.FilePath, *req)
	if err != nil {
		s.discardGeneratedConfig()
		return nil, err
	}
	s.generatedManifest = manifest
	return result, nil
}

func (s *ConfigGeneratorService) snapshotGeneratedConfig(path string, req model.ConfigGenerateRequest) ([]byte, *coreConfigManifest, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, nil, err
	}
	rules, err := s.deviceRules()
	if err != nil {
		return nil, nil, err
	}
	sources := deviceRuleCIDRs(rules)
	slices.Sort(sources)
	return data, &coreConfigManifest{
		Digest: coreConfigDigest(data), Policy: s.routingPolicy, Request: req, Sources: sources,
	}, nil
}

func (s *ConfigGeneratorService) reconcileAppliedCoreConfig() (*model.ConfigGenerateResponse, error) {
	release := s.store.HoldConfigSnapshot()
	defer release()
	s.configMu.Lock()
	defer s.configMu.Unlock()
	if core, ok := s.singbox.(*SingboxService); ok && core != nil && core.mobileVPN != nil && s.store.GetInboundMode() == "mixed" {
		return &model.ConfigGenerateResponse{Valid: false, Error: "Select TUN or TUN + Mixed for the system VPN"}, nil
	}
	applied, err := readAppliedCoreConfig(s.paths)
	if err != nil {
		return nil, err
	}
	if applied == nil || applied.Manifest == nil {
		// A legacy/custom file has no recorded policy inputs. Keep its actual
		// bytes; treat the database as drafts until a generated file is loaded.
		logging.Info("config_generator.reconcile", "No managed configuration applied, keep original file; generate, save and reload configuration")
		return &model.ConfigGenerateResponse{Valid: true}, nil
	}
	if applied.Manifest.Legacy || applied.NarrowAfterStart {
		// Recognizing an old protected config proves its scope, not that
		// regenerating it would preserve its exact rules and references.
		return &model.ConfigGenerateResponse{Valid: true}, nil
	}
	result, candidate, err := s.renderManagedConfig(applied.Manifest.Policy, applied.Manifest.Request)
	if err != nil || !result.Valid {
		return result, err
	}
	data, manifest := candidate.Data, candidate.Manifest
	settings, err := s.store.GetGeneralSettings()
	if err != nil {
		return result, err
	}
	if settings.DeviceProtectionEnabled && !slices.Equal(manifest.Sources, applied.Manifest.Sources) {
		return result, fmt.Errorf("Automatic configuration coordination does not change the leak-proof range of the equipment that has been used")
	}
	// Settings and scheduled restarts must not publish a pending change
	// to a fixed node through the older snapshot refresh path.
	changes, err := deviceConfigChanges(applied, candidate)
	if err != nil {
		return result, err
	}
	if changes != (DeviceConfigChanges{}) {
		return result, fmt.Errorf("device changes require confirmation")
	}
	if bytes.Equal(data, applied.Data) {
		return result, nil
	}
	// Do not replace a newer explicit publication, or the user's saved file.
	configFileMu.Lock()
	defer configFileMu.Unlock()
	current, err := readAppliedCoreConfig(s.paths)
	if err != nil {
		return result, err
	}
	if current == nil || current.BaseDigest != applied.BaseDigest || current.NarrowAfterStart != applied.NarrowAfterStart ||
		!bytes.Equal(current.Data, applied.Data) {
		return result, fmt.Errorf("Apply configuration changes during coordination, please try again")
	}
	applied.Data, applied.Manifest = data, manifest
	return result, writeAppliedCoreConfig(s.paths, applied)
}

func readAppliedCoreConfig(p *paths.Paths) (*coreConfigSnapshot, error) {
	if p == nil || p.DataDir == "" {
		return nil, nil
	}
	data, err := os.ReadFile(p.AppliedCoreConfigPath())
	if os.IsNotExist(err) {
		return nil, nil
	}
	if err != nil {
		return nil, fmt.Errorf("Read applied configuration snapshots: %w", err)
	}
	var snapshot coreConfigSnapshot
	if err := json.Unmarshal(data, &snapshot); err != nil {
		return nil, fmt.Errorf("Read applied configuration snapshots: %w", err)
	}
	if len(snapshot.Data) == 0 || snapshot.BaseDigest == "" ||
		(snapshot.Manifest != nil && (snapshot.Manifest.Policy == nil || snapshot.Manifest.Digest != coreConfigDigest(snapshot.Data))) {
		return nil, fmt.Errorf("Profile snapshot incomplete applied and unrecognized candidate profile rejected")
	}
	return &snapshot, nil
}

func writeAppliedCoreConfig(p *paths.Paths, snapshot *coreConfigSnapshot) error {
	data, err := json.Marshal(snapshot)
	if err != nil {
		return err
	}
	if err := writePrivateStateFile(p.AppliedCoreConfigPath(), data); err != nil {
		return fmt.Errorf("Failed to save applied configuration snapshots: %w", err)
	}
	return nil
}

func (svc *SingboxService) readSelectedCoreConfig() (*coreConfigSnapshot, error) {
	path, ok, err := svc.paths.ActiveConfigPath()
	if err != nil {
		return nil, err
	}
	if !ok {
		return nil, ErrConfigFileNotFound
	}
	if err := os.Chmod(path, 0600); err != nil {
		return nil, fmt.Errorf("Limit access to profile: %w", err)
	}
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	digest := coreConfigDigest(data)
	snapshot := &coreConfigSnapshot{Data: data, BaseDigest: digest}
	if svc.store != nil {
		data, err := svc.store.GetSavedCoreConfigManifest(filepath.Base(path))
		if err != nil {
			return nil, err
		}
		if len(data) > 0 {
			var manifest coreConfigManifest
			if err := json.Unmarshal(data, &manifest); err != nil {
				return nil, fmt.Errorf("Read candidate configuration policy: %w", err)
			}
			if manifest.Digest == digest && manifest.Policy != nil {
				snapshot.Manifest = &manifest
				snapshot.BaseDigest = coreConfigDigest(append([]byte(digest), data...))
			} else {
				snapshot.invalidSelection = true
			}
		}
	}
	return snapshot, nil
}

// Caller holds the configuration snapshot and generation locks.
func (s *ConfigGeneratorService) renderManagedConfig(policy *coreRoutingPolicy, req model.ConfigGenerateRequest) (*model.ConfigGenerateResponse, *coreConfigSnapshot, error) {
	tmp, err := os.CreateTemp(s.paths.DataDir, ".ackwrap-reconcile-*.tmp")
	if err != nil {
		return nil, nil, err
	}
	defer os.Remove(tmp.Name())
	if err := tmp.Close(); err != nil {
		return nil, nil, err
	}

	req.LogLevel = s.store.GetLogLevel()
	worker := s.withRoutingPolicy(policy)
	result, err := worker.generateLockedTo(&req, tmp.Name())
	if err != nil || !result.Valid {
		return result, nil, err
	}
	data, manifest, err := worker.snapshotGeneratedConfig(tmp.Name(), req)
	if err != nil {
		return result, nil, err
	}
	return result, &coreConfigSnapshot{Data: data, Manifest: manifest, BaseDigest: manifest.Digest}, nil
}

// The core is stopped and lifecycle and network operations are serialized.
// Render the requested mode without writing it, even temporarily. The only
// policy that may enter this transaction is the already applied one.
func (s *ConfigGeneratorService) switchProxyMode(mode, revision string, review *ConfigReconcileState) error {
	release := s.store.HoldConfigSnapshot()
	defer release()
	s.configMu.Lock()
	defer s.configMu.Unlock()
	old := s.store.GetProxyMode()
	if old == mode {
		return nil
	}
	before, err := readAppliedCoreConfig(s.paths)
	if err != nil {
		return err
	}
	if before == nil || before.Manifest == nil {
		if revision != "" {
			return ErrStaleConfirmation
		}
		return s.store.SetProxyMode(mode)
	}
	if before.NarrowAfterStart {
		return fmt.Errorf("finish the pending protection transition before switching modes")
	}
	worker := s.withRoutingPolicy(before.Manifest.Policy)
	worker.previewMode = mode
	req := before.Manifest.Request
	if before.Manifest.Legacy {
		if err := recoverLegacyInbounds(before.Data, &req); err != nil {
			return err
		}
	}
	result, after, err := worker.renderManagedConfig(before.Manifest.Policy, req)
	if err != nil {
		return err
	}
	if !result.Valid {
		return fmt.Errorf("configuration validation failed: %s", result.Error)
	}
	after.BaseDigest = before.BaseDigest
	diff, err := deviceConfigChanges(before, after)
	if err != nil {
		return err
	}
	digest, err := s.approvalRevision("mode:"+old+":"+mode, before, after, "")
	if err != nil {
		return err
	}
	if diff != (DeviceConfigChanges{}) && digest != revision {
		if review != nil {
			*review = ConfigReconcileState{Status: "confirmation_required", Revision: digest, Changes: &diff, ProxyMode: mode, Stopped: true}
		}
		return ErrConfigConfirmation
	}
	if revision != "" && digest != revision {
		return ErrStaleConfirmation
	}
	configFileMu.Lock()
	defer configFileMu.Unlock()
	current, err := readAppliedCoreConfig(s.paths)
	if err != nil {
		return err
	}
	if !sameCoreRevision(before, current) {
		return ErrStaleConfirmation
	}
	if err = s.store.SetProxyMode(mode); err != nil {
		return err
	}
	if err = writeAppliedCoreConfig(s.paths, after); err != nil {
		return errors.Join(err, s.store.SetProxyMode(old))
	}
	return nil
}
