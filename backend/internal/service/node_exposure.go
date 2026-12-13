package service

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"net"
	"os"
	"strconv"
	"strings"
	"sync"
	"unicode/utf8"

	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/store"
)

var (
	ErrNodeExposureNotFound = errors.New("Node Exposure Configuration does not exist")
	ErrNodeExposureConflict = errors.New("Node Exposure Configuration Conflict")
	ErrNodeExposureInvalid  = errors.New("Node Exposure Configuration Invalid")
	ErrNodeExposureApply    = errors.New("Node Exposure Configuration Application Failed")
)

type NodeExposureService struct {
	store                *store.Store
	runtime              nodeExposureRuntime
	core                 nodeExposureCore
	managementListenAddr string
	mu                   sync.Mutex
}

type nodeExposureCore interface {
	IsRunning() bool
	lockNodeExposureLifecycle() func()
}

func NewNodeExposureService(store *store.Store) *NodeExposureService {
	return &NodeExposureService{store: store}
}

func (s *NodeExposureService) SetRuntimeDependencies(runtime nodeExposureRuntime, core nodeExposureCore) {
	s.runtime = runtime
	s.core = core
}

func (s *NodeExposureService) SetManagementListenAddr(addr string) {
	s.managementListenAddr = strings.TrimSpace(addr)
}

func (s *NodeExposureService) List() ([]model.NodeExposureWithNode, error) {
	logging.Info("node_exposure.list", "Read Node Exposure Configuration")
	return s.store.ListNodeExposures()
}

func (s *NodeExposureService) Create(req model.NodeExposureRequest) (*model.NodeExposureWithNode, error) {
	defer s.lockMutation()()
	item, err := s.normalize(req, nil)
	if err != nil {
		return nil, err
	}
	if err := s.validateRuntimeConflicts(item, 0); err != nil {
		return nil, err
	}
	logging.Info("node_exposure.create", "Create node exposure: %s, %s://%s:%d", item.Name, item.InboundType, item.Listen, item.ListenPort)
	if err := s.store.CreateNodeExposure(item); err != nil {
		return nil, normalizeNodeExposureStoreError(err)
	}
	created, err := s.store.GetNodeExposure(item.ID)
	if err != nil {
		if rollbackErr := s.store.DeleteNodeExposure(item.ID); rollbackErr != nil {
			return nil, fmt.Errorf("Reading new node exposure failed: %v;back-rolling database also failed: %w", err, rollbackErr)
		}
		return nil, normalizeNodeExposureStoreError(err)
	}
	if err := s.applyRuntimeMutation(func() error {
		return s.applyRuntimeItem(*created)
	}, func() error {
		return s.store.DeleteNodeExposure(item.ID)
	}, func() error {
		return s.runtime.Delete(item.ID)
	}, item.Password); err != nil {
		return nil, err
	}
	logging.Info("node_exposure.create", "Node exposure applied: %d", item.ID)
	return s.store.GetNodeExposure(item.ID)
}

func (s *NodeExposureService) Update(id int64, req model.NodeExposureRequest) (*model.NodeExposureWithNode, error) {
	defer s.lockMutation()()
	existing, err := s.store.GetNodeExposure(id)
	if err != nil {
		return nil, normalizeNodeExposureStoreError(err)
	}
	item, err := s.normalize(req, existing)
	if err != nil {
		return nil, err
	}
	if err := s.validateRuntimeConflicts(item, id); err != nil {
		return nil, err
	}
	logging.Info("node_exposure.update", "Update node exposure: %d, %s://%s:%d", id, item.InboundType, item.Listen, item.ListenPort)
	if err := s.store.UpdateNodeExposure(id, item); err != nil {
		return nil, normalizeNodeExposureStoreError(err)
	}
	updated, err := s.store.GetNodeExposure(id)
	if err != nil {
		if rollbackErr := s.store.RestoreNodeExposure(&existing.NodeExposure); rollbackErr != nil {
			return nil, fmt.Errorf("Reading updated node exposure failed: %v;back-rolling database also failed: %w", err, rollbackErr)
		}
		return nil, normalizeNodeExposureStoreError(err)
	}
	if err := s.applyRuntimeMutation(func() error {
		return s.applyRuntimeItem(*updated)
	}, func() error {
		return s.store.RestoreNodeExposure(&existing.NodeExposure)
	}, func() error {
		return s.applyRuntimeItem(*existing)
	}, item.Password, existing.Password); err != nil {
		return nil, err
	}
	logging.Info("node_exposure.update", "Node exposure applied: %d", id)
	return s.store.GetNodeExposure(id)
}

func (s *NodeExposureService) Delete(id int64) error {
	defer s.lockMutation()()
	existing, err := s.store.GetNodeExposure(id)
	if err != nil {
		return normalizeNodeExposureStoreError(err)
	}
	sshHostCount, err := s.store.CountSSHHostsByNodeExposure(id)
	if err != nil {
		return err
	}
	if sshHostCount > 0 {
		return fmt.Errorf("%w: Node entrance is still being used %d A SSH host reference", ErrNodeExposureConflict, sshHostCount)
	}
	logging.Info("node_exposure.delete", "Delete node exposure: %d", id)
	if err := s.store.DeleteNodeExposure(id); err != nil {
		return normalizeNodeExposureStoreError(err)
	}
	if err := s.applyRuntimeMutation(func() error {
		return s.runtime.Delete(id)
	}, func() error {
		return s.store.RestoreNodeExposure(&existing.NodeExposure)
	}, func() error {
		return s.applyRuntimeItem(*existing)
	}, existing.Password); err != nil {
		return err
	}
	logging.Info("node_exposure.delete", "Node exposure deleted and applied: %d", id)
	return nil
}

func (s *NodeExposureService) normalize(req model.NodeExposureRequest, existing *model.NodeExposureWithNode) (*model.NodeExposure, error) {
	item := &model.NodeExposure{
		Name:           strings.TrimSpace(req.Name),
		SubscriptionID: req.SubscriptionID,
		NodeUID:        strings.TrimSpace(req.NodeUID),
		InboundType:    strings.ToLower(strings.TrimSpace(req.InboundType)),
		Listen:         strings.TrimSpace(req.Listen),
		ListenPort:     req.ListenPort,
		Username:       strings.TrimSpace(req.Username),
		Password:       req.Password,
		Enabled:        req.Enabled,
	}
	if item.Listen == "" {
		item.Listen = "127.0.0.1"
	}
	if existing != nil && item.Password == "" && !req.ClearPassword {
		item.Password = existing.Password
	}
	if req.ClearPassword {
		item.Password = ""
	}
	if item.Name == "" {
		return nil, fmt.Errorf("%w: Name cannot be empty", ErrNodeExposureInvalid)
	}
	if len([]rune(item.Name)) > 100 {
		return nil, fmt.Errorf("%w: The name cannot exceed 100 characters", ErrNodeExposureInvalid)
	}
	if item.SubscriptionID <= 0 || item.NodeUID == "" {
		return nil, fmt.Errorf("%w: The target node must be selected", ErrNodeExposureInvalid)
	}
	switch item.InboundType {
	case "mixed":
	default:
		return nil, fmt.Errorf("%w: Port binding only supports mixed protocols", ErrNodeExposureInvalid)
	}
	ip := net.ParseIP(item.Listen)
	if ip == nil {
		return nil, fmt.Errorf("%w: The listening address must be an IP address", ErrNodeExposureInvalid)
	}
	item.Listen = ip.String()
	if item.ListenPort < 1 || item.ListenPort > 65535 {
		return nil, fmt.Errorf("%w: The listening port must be between 1 and 65535", ErrNodeExposureInvalid)
	}
	hasUsername := item.Username != ""
	if item.Password != "" && strings.TrimSpace(item.Password) == "" {
		return nil, fmt.Errorf("%w: The password cannot contain only whitespace", ErrNodeExposureInvalid)
	}
	if utf8.RuneCountInString(item.Username) > 64 || strings.ContainsAny(item.Username, "\r\n\x00") {
		return nil, fmt.Errorf("%w: The user name must be a single line text within 64 characters", ErrNodeExposureInvalid)
	}
	if utf8.RuneCountInString(item.Password) > 128 || strings.ContainsAny(item.Password, "\r\n\x00") {
		return nil, fmt.Errorf("%w: The password must be a single line text within 128 characters", ErrNodeExposureInvalid)
	}
	hasPassword := item.Password != ""
	if hasUsername != hasPassword {
		return nil, fmt.Errorf("%w: Username and password must be set together", ErrNodeExposureInvalid)
	}
	if !ip.IsLoopback() && (!hasUsername || !hasPassword) {
		return nil, fmt.Errorf("%w: a non-loopback listener requires a username and password", ErrNodeExposureInvalid)
	}

	node, err := s.store.GetNodeByReference(item.SubscriptionID, item.NodeUID)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) && existing != nil && !item.Enabled &&
			existing.SubscriptionID == item.SubscriptionID && existing.NodeUID == item.NodeUID {
			return item, nil
		}
		if errors.Is(err, sql.ErrNoRows) {
			return nil, fmt.Errorf("%w: Target node does not exist", ErrNodeExposureInvalid)
		}
		return nil, err
	}
	if item.Enabled && !node.Enabled {
		return nil, fmt.Errorf("%w: Target node disabled, exposure not enabled", ErrNodeExposureInvalid)
	}
	return item, nil
}

func (s *NodeExposureService) applyRuntimeMutation(apply, rollback, restore func() error, secrets ...string) error {
	if s.runtime == nil || s.core == nil || !s.core.IsRunning() {
		return nil
	}
	applyErr := apply()
	if applyErr == nil {
		return nil
	}
	applyErr = s.redactError(applyErr, secrets...)
	logging.Error("node_exposure.apply", "%v", applyErr)
	if rollbackErr := rollback(); rollbackErr != nil {
		return fmt.Errorf("%w: %v;back-rolling database also failed: %w", ErrNodeExposureApply, applyErr, rollbackErr)
	}
	if restoreErr := restore(); restoreErr != nil {
		restoreErr = s.redactError(restoreErr, secrets...)
		return fmt.Errorf("%w: %v;the database has been rolled back but failed to resume operations: %w", ErrNodeExposureApply, applyErr, restoreErr)
	}
	return fmt.Errorf("%w, roll back: %w", ErrNodeExposureApply, applyErr)
}

func (s *NodeExposureService) applyRuntimeItem(item model.NodeExposureWithNode) error {
	if item.Enabled {
		return s.runtime.Upsert(item)
	}
	return s.runtime.Delete(item.ID)
}

func (s *NodeExposureService) SyncRuntime(ctx context.Context) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.runtime == nil {
		return nil
	}
	items, err := s.store.ListNodeExposures()
	if err != nil {
		return err
	}
	logging.Info("node_exposure.sync", "Sync %d  When the item is exposed to core running", len(items))
	if err := s.runtime.Sync(ctx, items); err != nil {
		redactedErr := s.redactError(err)
		logging.Error("node_exposure.sync", "Could not synchronize node exposures: %v", redactedErr)
		return redactedErr
	}
	logging.Info("node_exposure.sync", "Synchronize node exposure running")
	return nil
}

func (s *NodeExposureService) lockMutation() func() {
	// Acquire the core lifecycle lock before holding a config update so lock
	// ordering matches core startup/reload (lifecycleMu -> configUpdateMu -> s.mu).
	var releaseCore func()
	if s.core != nil {
		releaseCore = s.core.lockNodeExposureLifecycle()
	}
	releaseConfig := s.store.HoldConfigUpdate()
	s.mu.Lock()
	return func() {
		s.mu.Unlock()
		releaseConfig()
		if releaseCore != nil {
			releaseCore()
		}
	}
}

func (svc *SingboxService) lockNodeExposureLifecycle() func() {
	svc.lifecycleMu.Lock()
	return svc.lifecycleMu.Unlock
}

func (s *NodeExposureService) redactError(err error, secrets ...string) error {
	if err == nil {
		return nil
	}
	message := err.Error()
	for _, secret := range secrets {
		if secret != "" {
			message = strings.ReplaceAll(message, secret, "[REDACTED]")
		}
	}
	items, listErr := s.store.ListNodeExposures()
	if listErr == nil {
		for _, item := range items {
			if item.Password != "" {
				message = strings.ReplaceAll(message, item.Password, "[REDACTED]")
			}
		}
	}
	if message == err.Error() {
		return err
	}
	return errors.New(message)
}

func (s *NodeExposureService) validateRuntimeConflicts(item *model.NodeExposure, excludeID int64) error {
	if !item.Enabled {
		return nil
	}
	items, err := s.store.ListNodeExposures()
	if err != nil {
		return err
	}
	for _, other := range items {
		if !other.Enabled || other.ID == excludeID || other.ListenPort != item.ListenPort {
			continue
		}
		if listenersOverlap(item.Listen, other.Listen) {
			return fmt.Errorf("%w: Listen port and %q  Conflict", ErrNodeExposureConflict, other.Name)
		}
	}
	for port, owner := range reservedNodeExposurePorts(s.store, s.managementListenAddr) {
		if item.ListenPort == port {
			return fmt.Errorf("%w: Listen port %d  Already %s Use", ErrNodeExposureConflict, port, owner)
		}
	}
	return nil
}

func listenersOverlap(left, right string) bool {
	leftIP, rightIP := net.ParseIP(left), net.ParseIP(right)
	if leftIP == nil || rightIP == nil {
		return left == right
	}
	return leftIP.IsUnspecified() || rightIP.IsUnspecified() || leftIP.Equal(rightIP)
}

func reservedNodeExposurePorts(db *store.Store, configuredListenAddr ...string) map[int]string {
	ports := map[int]string{
		defaultDNSInboundPort: "Ackwrap DNS entry station",
		singboxRuntimeAPIPort: "Core Runtime API",
	}
	if request, err := db.GetConfigGenerateRequest(); err == nil && request != nil && request.InboundPort > 0 {
		ports[request.InboundPort] = "Mixed Enter"
	} else {
		ports[model.DefaultMixedInboundPort] = "Default Mixed entry"
	}
	if settings, err := db.GetExperimentalSettings(); err == nil && settings != nil {
		if port, err := strconv.Atoi(settings.ClashAPIPort); err == nil && port > 0 && port <= 65535 {
			ports[port] = "Clash API"
		}
	}
	listenAddr := ""
	if len(configuredListenAddr) > 0 {
		listenAddr = strings.TrimSpace(configuredListenAddr[0])
	}
	if listenAddr == "" {
		listenAddr = strings.TrimSpace(os.Getenv("ACKWRAP_LISTEN_ADDR"))
	}
	if listenAddr == "" {
		if !mobileOS() {
			ports[8080] = "Ackwrap Manager"
		}
	} else {
		if _, value, err := net.SplitHostPort(listenAddr); err == nil {
			if port, err := strconv.Atoi(value); err == nil && port > 0 && port <= 65535 {
				ports[port] = "Ackwrap Manager"
			}
		}
	}
	return ports
}

func normalizeNodeExposureStoreError(err error) error {
	if err == nil {
		return nil
	}
	if errors.Is(err, sql.ErrNoRows) {
		return ErrNodeExposureNotFound
	}
	if errors.Is(err, store.ErrNodeExposureTargetUnavailable) {
		return fmt.Errorf("%w: Target node does not exist or is disabled", ErrNodeExposureInvalid)
	}
	message := strings.ToLower(err.Error())
	if strings.Contains(message, "unique constraint") {
		return fmt.Errorf("%w: Name or listening address is already used", ErrNodeExposureConflict)
	}
	return err
}
