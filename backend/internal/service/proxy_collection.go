package service

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"net/url"
	"strings"
	"sync"
	"time"

	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/store"
	"github.com/robfig/cron/v3"
)

// ProxyCollectionService 代理集合服务
type ProxyCollectionService struct {
	store        *store.Store
	realtime     *RealtimeService
	cron         *cron.Cron
	entries      map[int]cron.EntryID
	healthJobsMu sync.Mutex
	mu           sync.Mutex
	runningTests map[int]bool
	probeDelay   func(context.Context, string, string, time.Duration) (int, error)
}

var (
	ErrSystemProxyCollectionProtected     = errors.New("System Default Policy Group is not editable")
	ErrProxyCollectionRuleBindingInvalid  = errors.New("Agent rule is invalid.")
	ErrProxyCollectionRuleNotFound        = errors.New("There are no rules for bound paths.")
	ErrProxyCollectionRuleBindingConflict = errors.New("Conflict of agency rules")
	ErrProxyCollectionNotFound            = errors.New("Proxy Policy Configuration does not exist")
)

const (
	proxyCollectionSourceManual             = "manual"
	proxyCollectionSourceNodeGroups         = "node_groups"
	proxyCollectionSourceNodeGroupsAndNodes = "node_groups_and_nodes"
)

// NewProxyCollectionService 创建代理集合服务
func NewProxyCollectionService(store *store.Store, realtime *RealtimeService) *ProxyCollectionService {
	return &ProxyCollectionService{
		store:        store,
		realtime:     realtime,
		cron:         newSchedulerCron(),
		entries:      make(map[int]cron.EntryID),
		runningTests: make(map[int]bool),
	}
}

func (s *ProxyCollectionService) SetCoreDelayProbe(probe func(context.Context, string, string, time.Duration) (int, error)) {
	s.probeDelay = probe
}

// Create 创建代理集合
func (s *ProxyCollectionService) Create(req model.ProxyCollectionRequest) (*model.ProxyCollectionWithNodes, error) {
	defer s.store.HoldConfigUpdate()()
	if err := s.bindCollectionRequestToProxyRule(&req, 0); err != nil {
		return nil, err
	}
	logging.Info("proxy_collection.create", "Create proxy collection: %s", req.Name)
	pc, err := prepareProxyCollection(&req)
	if err != nil {
		return nil, err
	}
	if err := s.store.CreateProxyCollection(pc); err != nil {
		return nil, normalizeProxyCollectionRuleBindingError(err)
	}
	s.refreshHealthCheckJob(pc.ID)
	return s.store.GetProxyCollectionWithNodes(pc.ID)
}

func prepareProxyCollection(req *model.ProxyCollectionRequest) (*model.ProxyCollection, error) {
	if IsReservedProxyCollectionName(req.Name) {
		return nil, ErrSystemProxyCollectionProtected
	}

	// 验证类型
	if !isSupportedGroupType(req.Type) {
		return nil, fmt.Errorf("Invalid pool type: %s", req.Type)
	}
	if err := normalizeCollectionHealthSettings(req); err != nil {
		return nil, err
	}

	sourceType, err := normalizeCollectionSourceType(req.SourceType)
	if err != nil {
		return nil, err
	}

	if err := validateCollectionMembers(req, sourceType); err != nil {
		return nil, err
	}

	referencedGroupIDsJSON, _ := json.Marshal(req.ReferencedGroupIDs)
	routeRuleIDsJSON, _ := json.Marshal(req.RouteRuleIDs)
	nodeUIDsJSON, _ := json.Marshal(req.NodeUIDs)

	// 创建集合
	pc := &model.ProxyCollection{
		Name:               req.Name,
		Type:               req.Type,
		SourceType:         sourceType,
		ReferencedGroupIDs: string(referencedGroupIDsJSON),
		RouteRuleID:        req.RouteRuleID,
		RouteRuleIDs:       string(routeRuleIDsJSON),
		NodeUIDs:           string(nodeUIDsJSON),
		TestURL:            req.TestURL,
		TestInterval:       req.TestInterval,
		Tolerance:          req.Tolerance,
		Enabled:            req.Enabled,
	}

	return pc, nil
}

// Get 获取代理集合
func (s *ProxyCollectionService) Get(id int) (*model.ProxyCollectionWithNodes, error) {
	return s.store.GetProxyCollectionWithNodes(id)
}

// List 列出所有代理集合
func (s *ProxyCollectionService) List() ([]*model.ProxyCollectionWithNodes, error) {
	return s.store.ListProxyCollectionsWithNodes()
}

func (s *ProxyCollectionService) Reorder(ids []int) error {
	defer s.store.HoldConfigUpdate()()
	if len(ids) == 0 {
		return fmt.Errorf("Policy group ID cannot be empty")
	}
	seen := make(map[int]bool, len(ids))
	for _, id := range ids {
		if id <= 0 || seen[id] {
			return fmt.Errorf("Policy group ID is invalid or duplicated")
		}
		seen[id] = true
	}
	logging.Info("proxy_collection.reorder", "Adjustments %d  Order of a Policy Group", len(ids))
	return s.store.ReorderProxyCollections(ids)
}

// Update 更新代理集合
func (s *ProxyCollectionService) Update(id int, req model.ProxyCollectionRequest) error {
	defer s.store.HoldConfigUpdate()()
	logging.Info("proxy_collection.update", "Update proxy collection: %d", id)
	existing, err := s.store.GetProxyCollection(id)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return ErrProxyCollectionNotFound
		}
		return err
	}
	if IsSystemProxyCollectionName(existing.Name) {
		return ErrSystemProxyCollectionProtected
	}
	if err := s.bindCollectionRequestToProxyRule(&req, id); err != nil {
		return err
	}
	if IsReservedProxyCollectionName(req.Name) {
		return ErrSystemProxyCollectionProtected
	}

	// 验证类型
	if !isSupportedGroupType(req.Type) {
		return fmt.Errorf("Invalid pool type: %s", req.Type)
	}
	if err := normalizeCollectionHealthSettings(&req); err != nil {
		return err
	}

	sourceType, err := normalizeCollectionSourceType(req.SourceType)
	if err != nil {
		return err
	}

	if err := validateCollectionMembers(&req, sourceType); err != nil {
		return err
	}

	referencedGroupIDsJSON, _ := json.Marshal(req.ReferencedGroupIDs)
	routeRuleIDsJSON, _ := json.Marshal(req.RouteRuleIDs)
	nodeUIDsJSON, _ := json.Marshal(req.NodeUIDs)

	// 更新集合
	pc := &model.ProxyCollection{
		Name:               req.Name,
		Type:               req.Type,
		SourceType:         sourceType,
		ReferencedGroupIDs: string(referencedGroupIDsJSON),
		RouteRuleID:        req.RouteRuleID,
		RouteRuleIDs:       string(routeRuleIDsJSON),
		NodeUIDs:           string(nodeUIDsJSON),
		TestURL:            req.TestURL,
		TestInterval:       req.TestInterval,
		Tolerance:          req.Tolerance,
		Enabled:            req.Enabled,
	}

	if err := s.store.UpdateProxyCollection(id, pc); err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return ErrProxyCollectionNotFound
		}
		return normalizeProxyCollectionRuleBindingError(err)
	}
	s.refreshHealthCheckJob(id)
	return nil
}

func (s *ProxyCollectionService) bindCollectionRequestToProxyRule(req *model.ProxyCollectionRequest, collectionID int) error {
	routeRuleID := req.RouteRuleID
	if routeRuleID <= 0 {
		return fmt.Errorf("%w: The collection of agents must be bound and only one rule of agency must be bound", ErrProxyCollectionRuleBindingInvalid)
	}
	rule, err := s.store.GetRouteRule(routeRuleID)
	if err != nil {
		return err
	}
	if rule == nil {
		return ErrProxyCollectionRuleNotFound
	}
	bound, err := s.store.GetProxyCollectionByRouteRuleID(routeRuleID)
	if err != nil {
		return err
	}
	if bound != nil && bound.ID != collectionID {
		return fmt.Errorf("%w: Proxy rules bound to other collections", ErrProxyCollectionRuleBindingConflict)
	}
	return s.prepareCollectionRuleBinding(req, rule, collectionID)
}

func (s *ProxyCollectionService) prepareCollectionRuleBinding(req *model.ProxyCollectionRequest, rule *model.RouteRule, collectionID int) error {
	if rule.IsSystem || rule.Outbound != "proxy" {
		return fmt.Errorf("%w: Agent pool can only bind non-systemic proxy rules", ErrProxyCollectionRuleBindingInvalid)
	}
	if rule.RuleType == "source_ip_cidr" {
		if err := validateDeviceCollection(req); err != nil {
			return err
		}
		nodes, err := s.store.ListEnabledNodes()
		if err != nil {
			return err
		}
		found := false
		for _, node := range nodes {
			if node.UID == req.NodeUIDs[0] {
				found = true
				break
			}
		}
		if !found {
			return fmt.Errorf("Node selected for the device policy does not exist or is not enabled")
		}
	}
	req.RouteRuleID = rule.ID
	req.RouteRuleIDs = []int64{rule.ID}
	req.Name = rule.Name
	if IsReservedProxyCollectionName(req.Name) {
		return ErrSystemProxyCollectionProtected
	}
	return s.validateBoundCollectionOutboundName(req.Name, collectionID)
}

func (s *ProxyCollectionService) validateBoundCollectionOutboundName(name string, collectionID int) error {
	groups, err := s.store.ListNodeGroups()
	if err != nil {
		return err
	}
	for _, group := range groups {
		if group.Enabled && strings.TrimSpace(group.Name) == strings.TrimSpace(name) {
			return fmt.Errorf("%w: Name of the policy group %q  Conflict with active node group outbound tag", ErrProxyCollectionRuleBindingConflict, name)
		}
	}
	collections, err := s.store.ListProxyCollections()
	if err != nil {
		return err
	}
	for _, collection := range collections {
		if collection.ID != collectionID && collection.Enabled && strings.TrimSpace(collection.Name) == strings.TrimSpace(name) {
			return fmt.Errorf("%w: Name of the policy group %q  Conflict with active policy group outbound tag", ErrProxyCollectionRuleBindingConflict, name)
		}
	}
	return nil
}

func normalizeProxyCollectionRuleBindingError(err error) error {
	message := strings.ToLower(err.Error())
	if strings.Contains(message, "unique constraint") && strings.Contains(message, "proxy_collections.route_rule_id") {
		return fmt.Errorf("%w: Proxy rules bound to other collections", ErrProxyCollectionRuleBindingConflict)
	}
	return err
}

func isSupportedGroupType(groupType string) bool {
	return groupType == "selector" || groupType == "urltest"
}

func normalizeCollectionSourceType(sourceType string) (string, error) {
	sourceType = strings.TrimSpace(sourceType)
	if sourceType == "" {
		return proxyCollectionSourceManual, nil
	}
	switch sourceType {
	case proxyCollectionSourceManual, proxyCollectionSourceNodeGroups, proxyCollectionSourceNodeGroupsAndNodes:
		return sourceType, nil
	default:
		return "", fmt.Errorf("Invalid node source: %s", sourceType)
	}
}

func isCollectionGroupSource(sourceType string) bool {
	return sourceType == proxyCollectionSourceNodeGroups || sourceType == proxyCollectionSourceNodeGroupsAndNodes
}

func validateCollectionMembers(req *model.ProxyCollectionRequest, sourceType string) error {
	hasDirect := len(builtinOutboundTags(req.NodeUIDs)) > 0
	if req.Type == "urltest" && hasDirect {
		return fmt.Errorf("Global Direct supports manual selection only and cannot be used for automatic latency testing")
	}
	if sourceType == proxyCollectionSourceManual && len(req.NodeUIDs) == 0 {
		return fmt.Errorf("You need to choose at least one node or global straight-on.")
	}
	if isCollectionGroupSource(sourceType) && len(req.ReferencedGroupIDs) == 0 && !hasDirect {
		return fmt.Errorf("At least one node group or global direct connection should be cited")
	}
	return nil
}

// Delete 删除代理集合
func (s *ProxyCollectionService) Delete(id int) error {
	defer s.store.HoldConfigUpdate()()
	logging.Info("proxy_collection.delete", "Delete proxy collection: %d", id)
	existing, err := s.store.GetProxyCollection(id)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return ErrProxyCollectionNotFound
		}
		return err
	}
	if IsSystemProxyCollectionName(existing.Name) {
		return ErrSystemProxyCollectionProtected
	}
	if err := s.store.DeleteProxyCollection(id); err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return ErrProxyCollectionNotFound
		}
		return err
	}
	s.removeHealthCheckJob(id)
	return nil
}

// ToggleEnabled 切换启用状态
func (s *ProxyCollectionService) ToggleEnabled(id int) error {
	defer s.store.HoldConfigUpdate()()
	pc, err := s.store.GetProxyCollection(id)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return ErrProxyCollectionNotFound
		}
		return err
	}
	if IsSystemProxyCollectionName(pc.Name) {
		return ErrSystemProxyCollectionProtected
	}

	pc.Enabled = !pc.Enabled
	if err := s.store.UpdateProxyCollection(id, pc); err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return ErrProxyCollectionNotFound
		}
		return err
	}
	s.refreshHealthCheckJob(id)
	return nil
}

func normalizeCollectionHealthSettings(req *model.ProxyCollectionRequest) error {
	if req.TestURL == "" {
		req.TestURL = "https://www.gstatic.com/generate_204"
	}
	parsed, err := url.ParseRequestURI(strings.TrimSpace(req.TestURL))
	if err != nil || (parsed.Scheme != "http" && parsed.Scheme != "https") || parsed.Host == "" {
		return fmt.Errorf("Speed URL must be valid http/https URL")
	}
	req.TestURL = parsed.String()
	if req.TestInterval == 0 {
		req.TestInterval = 300
	}
	if req.TestInterval < 60 || req.TestInterval > 3600 {
		return fmt.Errorf("The speed interval must be between 60 and 3600 seconds.")
	}
	if req.Tolerance < 0 || req.Tolerance > 1000 {
		return fmt.Errorf("The speed tolerance difference must be between 0 and 1000 ms.")
	}
	return nil
}

func IsSystemProxyCollectionName(name string) bool {
	switch strings.TrimSpace(name) {
	case "全球直连":
		return true
	default:
		return false
	}
}

func IsReservedProxyCollectionName(name string) bool {
	return IsSystemProxyCollectionName(name)
}
