package service

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"os"
	"path"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"time"
	"unicode"

	"github.com/robfig/cron/v3"

	"github.com/ackwrap/ackrun/internal/geoquery"
	"github.com/ackwrap/ackrun/internal/httpclient"
	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/parser"
	"github.com/ackwrap/ackrun/internal/paths"
	"github.com/ackwrap/ackrun/internal/store"
)

// SystemAdBlockRouteRuleName 系统默认广告拦截规则名称。
// 智能快速配置时自动创建，配置生成时独立转换为 action=reject。
const SystemAdBlockRouteRuleName = "广告拦截"

const SystemGlobalDirectRouteRuleName = "全球直连"

const SystemFinalStrategyDisplayName = "最终策略"

const routeRuleSubscriptionContentMaxSize int64 = 16 * 1024 * 1024
const routeRuleSubscriptionFetchAttempts = 3

// SystemRuleAdBlockKey 系统默认广告拦截规则内部标识。
const SystemRuleAdBlockKey = "ad_block"

const SystemRuleGlobalDirectKey = "global_direct"

// ErrSystemRouteRuleProtected 表示系统默认规则拒绝当前修改。
var (
	ErrSystemRouteRuleProtected = errors.New("System default rules are protected")
	ErrRouteRuleNotFound        = errors.New("Route rule not found")
	ErrRouteRuleNameConflict    = errors.New("A conflict of route rules.")
)

// IsSystemRouteRuleKey 判断规则是否为系统默认规则。
func IsSystemRouteRuleKey(systemKey string) bool {
	switch strings.TrimSpace(systemKey) {
	case SystemRuleAdBlockKey, SystemRuleGlobalDirectKey:
		return true
	default:
		return false
	}
}

// IsSystemRouteRuleName 仅用于阻止用户创建占用系统默认显示名的普通规则。
func IsSystemRouteRuleName(name string) bool {
	switch strings.TrimSpace(name) {
	case SystemAdBlockRouteRuleName, SystemGlobalDirectRouteRuleName, SystemFinalStrategyDisplayName:
		return true
	default:
		return false
	}
}

type RouteRuleService struct {
	reconciler         *ConfigReconcileService
	store              *store.Store
	paths              *paths.Paths
	realtime           *RealtimeService
	cron               *cron.Cron
	ruleEntries        map[int64]cron.EntryID
	geoEntries         map[int64]cron.EntryID
	geoCtx             context.Context
	cancelGeo          context.CancelFunc
	geoJobs            sync.WaitGroup
	geoChanges         chan struct{}
	geoTasks           geoRuleTasks
	mu                 sync.Mutex
	cacheMu            sync.Mutex
	cacheLocks         map[string]*geoCacheLock
	geoValidations     geoRuleSetValidationCache
	ruleSetValidator   func(context.Context, string) error
	ruleSetCompiler    func(context.Context, []byte, string) error
	proxyCollectionSvc *ProxyCollectionService
}

func NewRouteRuleService(s *store.Store, p *paths.Paths, rt *RealtimeService) *RouteRuleService {
	geoCtx, cancelGeo := context.WithCancel(context.Background())
	return &RouteRuleService{
		geoCtx:      geoCtx,
		cancelGeo:   cancelGeo,
		geoChanges:  make(chan struct{}, 1),
		store:       s,
		paths:       p,
		realtime:    rt,
		cron:        newSchedulerCron(),
		ruleEntries: make(map[int64]cron.EntryID),
		geoEntries:  make(map[int64]cron.EntryID),
		cacheLocks:  make(map[string]*geoCacheLock),
	}
}

func (svc *RouteRuleService) SetConfigReconciler(reconciler *ConfigReconcileService) {
	svc.reconciler = reconciler
}

func (svc *RouteRuleService) StartScheduler() {
	if err := svc.store.ResetInterruptedGeoAssetSyncs(); err != nil {
		logging.Error("geo.scheduler", "reset interrupted syncs failed: %v", err)
	}
	if err := svc.store.ResetInterruptedRouteRuleSubscriptionSyncs(); err != nil {
		logging.Error("route_rule_subscription.scheduler", "reset interrupted syncs failed: %v", err)
	}
	items, err := svc.store.ListRouteRuleSubscriptions()
	if err != nil {
		logging.Error("route_rule_subscription.scheduler", "load rule subscriptions failed: %v", err)
	}
	for i := range items {
		svc.scheduleRuleSubscriptionJob(&items[i])
	}
	geoItems, err := svc.store.ListGeoAssets()
	if err != nil {
		logging.Error("geo.scheduler", "load geo assets failed: %v", err)
	}
	for i := range geoItems {
		svc.scheduleGeoAssetJob(&geoItems[i])
		if missedGeoUpdate(geoItems[i], time.Now(), svc.cron.Location()) {
			go svc.syncGeoAndRules(geoItems[i].ID, false)
		}
	}
	svc.cron.Start()
	svc.geoJobs.Add(1)
	go svc.prefetchGeoRules()
	svc.ScheduleGeoRules()
	logging.Info("route_rule.scheduler", "started with %d rule jobs and %d geo jobs", len(items), len(geoItems))
}

func (svc *RouteRuleService) StopScheduler() {
	svc.cron.Stop()
	// The next iOS process may open the same database immediately after Close.
	svc.mu.Lock()
	svc.cancelGeo()
	svc.mu.Unlock()
	svc.geoJobs.Wait()
	logging.Info("route_rule.scheduler", "stopped")
}

func (svc *RouteRuleService) scheduleRuleSubscriptionJob(item *model.RouteRuleSubscription) {
	svc.removeRuleSubscriptionJob(item.ID)
	spec, ok := syncScheduleSpec(item.SyncMode, item.SyncTime, item.SyncWeekday)
	if !ok {
		return
	}
	svc.mu.Lock()
	defer svc.mu.Unlock()
	entryID, err := svc.cron.AddFunc(spec, func() {
		logging.Info("route_rule_subscription.scheduler", "auto updating rule subscription %d (%s)", item.ID, item.Name)
		svc.runRuleSubscriptionSync(item.ID)
	})
	if err != nil {
		logging.Error("route_rule_subscription.scheduler", "add cron job for rule subscription %d: %v", item.ID, err)
		return
	}
	svc.ruleEntries[item.ID] = entryID
}

func (svc *RouteRuleService) removeRuleSubscriptionJob(id int64) {
	svc.mu.Lock()
	entryID, ok := svc.ruleEntries[id]
	if ok {
		delete(svc.ruleEntries, id)
	}
	svc.mu.Unlock()
	if ok {
		svc.cron.Remove(entryID)
	}
}

func (svc *RouteRuleService) refreshRuleSubscriptionJob(id int64) {
	item, err := svc.store.GetRouteRuleSubscription(id)
	if err != nil || item == nil {
		svc.removeRuleSubscriptionJob(id)
		return
	}
	svc.scheduleRuleSubscriptionJob(item)
}

func (svc *RouteRuleService) scheduleGeoAssetJob(item *model.GeoAsset) {
	svc.removeGeoAssetJob(item.ID)
	spec, ok := geoScheduleSpec(*item)
	if !ok {
		return
	}
	svc.mu.Lock()
	defer svc.mu.Unlock()
	entryID, err := svc.cron.AddFunc(spec, func() {
		logging.Info("geo.scheduler", "auto updating geo asset %d (%s)", item.ID, item.Name)
		svc.syncGeoAndRules(item.ID, false)
	})
	if err != nil {
		logging.Error("geo.scheduler", "add cron job for geo asset %d: %v", item.ID, err)
		return
	}
	svc.geoEntries[item.ID] = entryID
}

func (svc *RouteRuleService) removeGeoAssetJob(id int64) {
	svc.mu.Lock()
	entryID, ok := svc.geoEntries[id]
	if ok {
		delete(svc.geoEntries, id)
	}
	svc.mu.Unlock()
	if ok {
		svc.cron.Remove(entryID)
	}
}

func (svc *RouteRuleService) refreshGeoAssetJob(id int64) {
	item, err := svc.store.GetGeoAsset(id)
	if err != nil || item == nil {
		svc.removeGeoAssetJob(id)
		return
	}
	svc.scheduleGeoAssetJob(item)
}

func syncScheduleSpec(mode string, syncTime string, weekday int) (string, bool) {
	mode = strings.TrimSpace(mode)
	if mode == "" || mode == "off" {
		return "", false
	}
	minute, hour, ok := parseSyncTime(syncTime)
	if !ok {
		return "", false
	}
	if mode == "weekly" {
		return fmt.Sprintf("0 %d %d * * %d", minute, hour, weekday%7), true
	}
	if mode == "monthly" {
		day := weekday
		if day < 1 {
			day = 1
		}
		if day > 31 {
			day = 31
		}
		return fmt.Sprintf("0 %d %d %d * *", minute, hour, day), true
	}
	if mode == "daily" {
		return fmt.Sprintf("0 %d %d * * *", minute, hour), true
	}
	return "", false
}

func (svc *RouteRuleService) List() ([]model.RouteRule, error) {
	logging.Info("route_rule.list", "listing route rules")
	items, err := svc.store.ListRouteRules()
	if err != nil {
		return nil, err
	}
	for index := range items {
		if items[index].SystemKey == SystemRuleGlobalDirectKey || items[index].RuleType == "fallback" {
			items[index].Name = SystemFinalStrategyDisplayName
		}
	}
	return items, nil
}

func (svc *RouteRuleService) Strategies() ([]model.RouteStrategyItem, error) {
	logging.Info("route_rule.strategies", "listing route strategies")
	rules, err := svc.store.ListRouteRules()
	if err != nil {
		return nil, err
	}
	collections, err := svc.store.ListProxyCollectionsWithNodes()
	if err != nil {
		return nil, err
	}
	byRuleID := make(map[int64]*model.ProxyCollectionWithNodes, len(collections))
	for _, collection := range collections {
		if collection.RouteRuleID > 0 {
			byRuleID[collection.RouteRuleID] = collection
		}
	}
	items := make([]model.RouteStrategyItem, 0, len(rules))
	for _, rule := range rules {
		item := model.RouteStrategyItem{
			DevicePolicy: rule.RuleType == "source_ip_cidr",
			RuleID:       rule.ID,
			Name:         rule.Name,
			Priority:     rule.Priority,
			Enabled:      rule.Enabled,
		}
		switch {
		case rule.SystemKey == SystemRuleGlobalDirectKey || rule.RuleType == "fallback":
			item.Name = SystemFinalStrategyDisplayName
			item.Kind = "final"
			item.ReadOnly = true
			item.Collection = byRuleID[rule.ID]
			if rule.Outbound == "proxy" {
				item.OutboundTag = "proxy"
			} else {
				item.OutboundTag = SystemGlobalDirectRouteRuleName
			}
		case rule.Outbound == "block" || rule.Outbound == "reject":
			item.Kind = "reject"
			item.ReadOnly = true
		case rule.Outbound == "bypass":
			item.Kind = "bypass"
			item.ReadOnly = true
		case rule.Outbound == "direct":
			item.Kind = "direct"
			item.ReadOnly = true
			item.OutboundTag = rule.Name
		case rule.Outbound == "proxy":
			item.Kind = "proxy"
			item.Collection = byRuleID[rule.ID]
			item.OutboundTag = "proxy"
			if item.Collection != nil && item.Collection.Enabled {
				item.OutboundTag = item.Collection.Name
			}
		default:
			return nil, fmt.Errorf("route rule %d has unsupported outbound %q", rule.ID, rule.Outbound)
		}
		items = append(items, item)
	}
	return items, nil
}

func (svc *RouteRuleService) Create(req *model.RouteRuleRequest) (*model.RouteRule, error) {
	defer svc.store.HoldConfigUpdate()()
	if IsSystemRouteRuleName(req.Name) {
		return nil, ErrSystemRouteRuleProtected
	}
	if err := svc.validateRouteRule(req); err != nil {
		return nil, err
	}
	if err := svc.validateRouteRuleOutboundName(req, 0); err != nil {
		return nil, err
	}
	collection, err := svc.prepareNewRuleStrategy(req)
	if err != nil {
		return nil, err
	}
	logging.Info("route_rule.create", "creating route rule: %s", req.Name)
	item, err := svc.store.CreateRouteRuleWithCollection(req, collection)
	if err != nil {
		return nil, normalizeRouteRuleNameConflict(err)
	}
	if collection != nil {
		svc.proxyCollectionSvc.refreshHealthCheckJob(collection.ID)
		logging.Info("route_rule.strategy.create", "Rules %d  With proxy policy %d  Saved together", item.ID, collection.ID)
	}
	svc.ScheduleGeoRules()
	return item, nil
}

func (svc *RouteRuleService) Update(id int64, req *model.RouteRuleRequest) (*model.RouteRule, error) {
	defer svc.store.HoldConfigUpdate()()
	existing, err := svc.store.GetRouteRule(id)
	if err != nil {
		return nil, err
	}
	if existing == nil {
		return nil, ErrRouteRuleNotFound
	}
	if existing.SystemKey == SystemRuleGlobalDirectKey {
		outbound := strings.TrimSpace(req.Outbound)
		if outbound != "direct" && outbound != "proxy" {
			return nil, fmt.Errorf("Final strategy supports direct or policy only")
		}
		logging.Info("route_rule.update", "updating final strategy outbound: %s", outbound)
		item, err := svc.store.UpdateFinalStrategy(id, outbound)
		if err != nil {
			return nil, err
		}
		if item == nil {
			return nil, ErrRouteRuleNotFound
		}
		item.Name = SystemFinalStrategyDisplayName
		return item, nil
	}
	if IsSystemRouteRuleKey(existing.SystemKey) {
		return nil, ErrSystemRouteRuleProtected
	}
	if IsSystemRouteRuleName(req.Name) {
		return nil, ErrSystemRouteRuleProtected
	}
	if err := svc.validateRouteRule(req); err != nil {
		return nil, err
	}
	if err := svc.validateRouteRuleOutboundName(req, id); err != nil {
		return nil, err
	}
	logging.Info("route_rule.update", "updating route rule: %d", id)
	item, err := svc.store.UpdateRouteRule(id, req)
	if err != nil {
		return nil, normalizeRouteRuleNameConflict(err)
	}
	if item == nil {
		return nil, ErrRouteRuleNotFound
	}
	svc.ScheduleGeoRules()
	return item, nil
}

func (svc *RouteRuleService) Delete(id int64) (*model.ActionResponse, error) {
	defer svc.store.HoldConfigUpdate()()
	logging.Info("route_rule.delete", "deleting route rule: %d", id)
	existing, err := svc.store.GetRouteRule(id)
	if err != nil {
		return nil, err
	}
	if existing != nil && IsSystemRouteRuleKey(existing.SystemKey) {
		return nil, ErrSystemRouteRuleProtected
	}
	if existing == nil {
		return nil, ErrRouteRuleNotFound
	}
	removed, err := svc.store.DeleteRouteRuleWithCollections(id)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return nil, ErrRouteRuleNotFound
		}
		return nil, err
	}
	if svc.proxyCollectionSvc != nil {
		for _, collectionID := range removed {
			svc.proxyCollectionSvc.removeHealthCheckJob(collectionID)
		}
	}
	svc.ScheduleGeoRules()
	logging.Info("route_rule.delete", "route rule and its bound strategy deleted: %d", id)
	return &model.ActionResponse{Success: true, Message: "route rule deleted"}, nil
}

func (svc *RouteRuleService) Reorder(req *model.RouteRuleReorderRequest) (*model.ActionResponse, error) {
	defer svc.store.HoldConfigUpdate()()
	if len(req.IDs) == 0 {
		return nil, fmt.Errorf("rule ids are required")
	}
	logging.Info("route_rule.reorder", "reordering %d route rules", len(req.IDs))
	if err := svc.store.ReorderRouteRules(req.IDs); err != nil {
		return nil, err
	}
	return &model.ActionResponse{Success: true, Message: "route rules reordered"}, nil
}

func (svc *RouteRuleService) Preview() (*model.RouteRulePreviewResponse, error) {
	return svc.PreviewWithBaseURL("")
}

func (svc *RouteRuleService) PreviewWithBaseURL(baseURL string) (*model.RouteRulePreviewResponse, error) {
	logging.Info("route_rule.preview", "previewing route rules")
	items, err := svc.store.ListRouteRules()
	if err != nil {
		return nil, err
	}
	subscriptions, err := svc.store.ListRouteRuleSubscriptions()
	if err != nil {
		return nil, err
	}
	ruleSets := make([]map[string]any, 0)
	ruleSetTags := make(map[string]bool)
	for _, item := range subscriptions {
		if !item.Enabled {
			continue
		}
		if ruleSetTags[item.Tag] {
			continue
		}
		format := item.Format
		ruleURL := routeRuleSubscriptionContentURL(baseURL, item.ID)
		if item.Format == "clash" {
			format = "source"
		}
		ruleSet := map[string]any{
			"tag":    item.Tag,
			"type":   "remote",
			"format": format,
			"url":    ruleURL,
		}
		ruleSetTags[item.Tag] = true
		ruleSets = append(ruleSets, ruleSet)
	}
	rules := make([]map[string]any, 0)
	deviceRules := make([]map[string]any, 0)
	bypassRules := make([]map[string]any, 0)
	finalOutbound := SystemGlobalDirectRouteRuleName
	ruleOutboundOverrides, err := svc.routeRuleOutboundOverrides(items)
	if err != nil {
		return nil, err
	}
	for _, item := range items {
		if !item.Enabled {
			continue
		}
		if item.RuleType == "fallback" || item.SystemKey == SystemRuleGlobalDirectKey {
			if item.Outbound == "proxy" {
				finalOutbound = "proxy"
			}
			continue
		}
		outbound := item.Outbound
		if outbound == "direct" {
			outbound = item.Name
		} else if override, ok := ruleOutboundOverrides[item.ID]; ok && outbound == "proxy" {
			outbound = override
		}
		if item.RuleType == "mixed" {
			mixedRules, err := mixedSingboxRouteRules(item.Values, outbound, item.Invert)
			if err != nil {
				return nil, err
			}
			if item.Outbound == "bypass" {
				bypassRules = append(bypassRules, mixedRules...)
			} else {
				rules = append(rules, mixedRules...)
			}
			ruleSets = addMixedGeneratedRuleSets(ruleSets, ruleSetTags, item.Values, baseURL)
			continue
		}
		if item.RuleType == "geoip" || item.RuleType == "geosite" {
			ruleSets = appendGeneratedGeoRuleSets(ruleSets, ruleSetTags, item.RuleType, item.Values, baseURL)
		}
		generatedRule := singboxRouteRule(item.RuleType, item.Values, outbound, item.Invert)
		if item.RuleType == "source_ip_cidr" {
			generatedRule = deviceSourceRule(item.Values, map[string]interface{}{"action": "route", "outbound": outbound})
			if len(item.DirectDomains) > 0 {
				deviceRules = append(deviceRules, deviceSourceRule(item.Values, map[string]any{
					"domain_suffix": item.DirectDomains, "action": "route", "outbound": "direct",
				}))
			}
			deviceRules = append(deviceRules, generatedRule)
		} else if item.Outbound == "bypass" {
			bypassRules = append(bypassRules, generatedRule)
		} else {
			rules = append(rules, generatedRule)
		}
	}
	rules = append(deviceRules, append(bypassRules, rules...)...)
	if err := applyGeneratedGeoSource(svc.store, svc.paths, ruleSets); err != nil {
		return nil, err
	}
	return &model.RouteRulePreviewResponse{Rules: rules, RuleSets: ruleSets, Final: finalOutbound}, nil
}

func (svc *RouteRuleService) routeRuleOutboundOverrides(rules []model.RouteRule) (map[int64]string, error) {
	overrides := make(map[int64]string)
	collections, err := svc.store.ListProxyCollectionsWithNodes()
	if err != nil {
		return nil, fmt.Errorf("Reading the policy group rule binding failed: %w", err)
	}
	collections, err = effectiveRouteStrategyCollections(collections, rules, false)
	if err != nil {
		return nil, err
	}
	for _, collection := range collections {
		if collection.Enabled && collection.RouteRuleID > 0 {
			overrides[collection.RouteRuleID] = collection.Name
		}
	}
	return overrides, nil
}

func (svc *RouteRuleService) ListSubscriptions() ([]model.RouteRuleSubscription, error) {
	logging.Info("route_rule_subscription.list", "listing route rule subscriptions")
	return svc.store.ListRouteRuleSubscriptions()
}

func (svc *RouteRuleService) CreateSubscription(req *model.RouteRuleSubscriptionRequest) (*model.RouteRuleSubscription, error) {
	defer svc.store.HoldConfigUpdate()()
	if err := validateRouteRuleSubscription(req); err != nil {
		return nil, err
	}
	if err := svc.ensureRouteRuleSubscriptionTagUnique(0, req.Tag); err != nil {
		return nil, err
	}
	logging.Info("route_rule_subscription.create", "creating route rule subscription: %s", req.Name)
	item, err := svc.store.CreateRouteRuleSubscription(req)
	if err != nil {
		return nil, err
	}
	svc.ScheduleGeoRules()
	svc.scheduleRuleSubscriptionJob(item)
	go svc.runRuleSubscriptionSync(item.ID)
	return item, nil
}

func (svc *RouteRuleService) UpdateSubscription(id int64, req *model.RouteRuleSubscriptionRequest) (*model.RouteRuleSubscription, error) {
	defer svc.store.HoldConfigUpdate()()
	if err := validateRouteRuleSubscription(req); err != nil {
		return nil, err
	}
	if err := svc.ensureRouteRuleSubscriptionTagUnique(id, req.Tag); err != nil {
		return nil, err
	}
	logging.Info("route_rule_subscription.update", "updating route rule subscription: %d", id)
	item, err := svc.store.UpdateRouteRuleSubscription(id, req)
	if err != nil {
		return nil, err
	}
	if item == nil {
		return nil, fmt.Errorf("route rule subscription not found")
	}
	svc.ScheduleGeoRules()
	svc.refreshRuleSubscriptionJob(id)
	go svc.runRuleSubscriptionSync(id)
	return item, nil
}

func (svc *RouteRuleService) DeleteSubscription(id int64) (*model.ActionResponse, error) {
	defer svc.store.HoldConfigUpdate()()
	logging.Info("route_rule_subscription.delete", "deleting route rule subscription: %d", id)
	svc.removeRuleSubscriptionJob(id)
	if err := svc.store.DeleteRouteRuleSubscription(id); err != nil {
		return nil, err
	}
	svc.ScheduleGeoRules()
	return &model.ActionResponse{Success: true, Message: "route rule subscription deleted"}, nil
}

func (svc *RouteRuleService) SyncSubscription(id int64) (*model.ActionResponse, error) {
	item, started, err := svc.prepareRuleSubscriptionSync(id)
	if err != nil {
		return nil, err
	}
	if item == nil {
		return nil, fmt.Errorf("route rule subscription not found")
	}
	logging.Info("route_rule_subscription.sync", "syncing route rule subscription: %d", id)
	if started {
		go svc.executeRuleSubscriptionSync(item)
	}
	return &model.ActionResponse{Success: true, Message: "route rule subscription sync started"}, nil
}

func (svc *RouteRuleService) SyncAllSubscriptions() (*model.ActionResponse, error) {
	items, err := svc.store.ListRouteRuleSubscriptions()
	if err != nil {
		return nil, err
	}
	go func() {
		failed := 0
		for _, item := range items {
			svc.runRuleSubscriptionSync(item.ID)
			updated, getErr := svc.store.GetRouteRuleSubscription(item.ID)
			if getErr != nil || updated == nil || updated.SyncStatus != "updated" {
				failed++
			}
		}
		if svc.realtime != nil {
			svc.realtime.Broadcast("route_rule_subscription.sync_all", map[string]any{
				"status": "completed",
				"total":  len(items),
				"failed": failed,
			})
		}
	}()
	return &model.ActionResponse{Success: true, Message: "route rule subscriptions sync started"}, nil
}

func (svc *RouteRuleService) ListGeoAssets() ([]model.GeoAsset, error) {
	return svc.listGeoStatus()
}

func (svc *RouteRuleService) UpdateGeoAsset(id int64, req *model.GeoAssetRequest) (*model.GeoAsset, error) {
	old, err := svc.store.GetGeoAsset(id)
	if err != nil {
		return nil, err
	}
	if old == nil {
		return nil, fmt.Errorf("geo asset not found")
	}
	normalized := *req
	preserveURL := strings.TrimSpace(normalized.URL) == ""
	if preserveURL {
		normalized.URL = old.URL
	}
	if err := validateGeoAssetRequest(&normalized); err != nil {
		return nil, err
	}
	if preserveURL {
		// Leave the address untouched in SQL, even if the source changed after
		// this read while an older settings dialog was being saved.
		normalized.URL = ""
	}
	logging.Info("geo.update", "updating geo asset: %d", id)
	item, err := svc.store.UpdateGeoAsset(id, &normalized)
	if err != nil {
		return nil, err
	}
	if item == nil {
		return nil, fmt.Errorf("geo asset not found")
	}
	if normalized.ApplyToAll {
		assets, err := svc.store.ListGeoAssets()
		if err != nil {
			return nil, err
		}
		for i := range assets {
			svc.scheduleGeoAssetJob(&assets[i])
		}
	} else {
		svc.refreshGeoAssetJob(id)
	}
	if old.URL != item.URL || old.UseProxy != item.UseProxy {
		go svc.syncGeoAndRules(id, true)
	} else {
		svc.ScheduleGeoRules()
	}
	return item, nil
}

func (svc *RouteRuleService) SyncGeoAsset(id int64) (*model.ActionResponse, error) {
	item, err := svc.store.GetGeoAsset(id)
	if err != nil {
		return nil, err
	}
	if item == nil {
		return nil, fmt.Errorf("geo asset not found")
	}
	logging.Info("geo.sync", "syncing geo asset: %d", id)
	go svc.syncGeoAndRules(id, true)
	return &model.ActionResponse{Success: true, Message: "geo asset sync started"}, nil
}

func (svc *RouteRuleService) SyncAllGeoAssets() (*model.ActionResponse, error) {
	items, err := svc.store.ListGeoAssets()
	if err != nil {
		return nil, err
	}
	go func() {
		if !svc.beginGeoJob() {
			return
		}
		defer svc.geoJobs.Done()
		failed := 0
		for _, item := range items {
			svc.syncGeoAndRules(item.ID, true)
			if svc.geoCtx.Err() != nil {
				return
			}
			updated, getErr := svc.store.GetGeoAsset(item.ID)
			if getErr != nil || updated == nil || updated.SyncStatus != "updated" {
				failed++
			}
		}
		if svc.realtime != nil {
			svc.realtime.Broadcast("geo.sync_all", map[string]any{
				"status": "completed",
				"total":  len(items),
				"failed": failed,
			})
		}
	}()
	return &model.ActionResponse{Success: true, Message: "geo assets sync started"}, nil
}

func (svc *RouteRuleService) GeoLookup(target string, dnsServer string) (*model.GeoLookupResponse, error) {
	target = normalizeGeoLookupTarget(target)
	dnsServer = strings.TrimSpace(dnsServer)
	if target == "" {
		return nil, fmt.Errorf("Query destination cannot be empty")
	}

	resp := &model.GeoLookupResponse{
		Target:         target,
		DNSServer:      dnsServer,
		ResolvedIPs:    []string{},
		GeoAssets:      []model.GeoLookupAssetStatus{},
		Capabilities:   []string{"geoip", "geosite"},
		GeoIPMatches:   []string{},
		GeositeMatches: []string{},
	}
	assets, err := svc.store.ListGeoAssets()
	if err != nil {
		return nil, err
	}

	var geoipPath, geositePath string
	for _, asset := range assets {
		ready := asset.LocalPath != ""
		if ready {
			if _, err := os.Stat(asset.LocalPath); err != nil {
				ready = false
			}
		}
		status := model.GeoLookupAssetStatus{Type: asset.Type, Name: asset.Name, Ready: ready, LocalPath: asset.LocalPath, UpdatedAt: asset.CachedUpdatedAt, Error: asset.SyncError}
		resp.GeoAssets = append(resp.GeoAssets, status)
		if ready && asset.Type == "geoip" {
			geoipPath = asset.LocalPath
		}
		if ready && asset.Type == "geosite" {
			geositePath = asset.LocalPath
		}
	}

	if addr, err := netip.ParseAddr(target); err == nil {
		resp.TargetType = "ip"
		resp.ResolvedIPs = []string{addr.String()}
	} else {
		resp.TargetType = "domain"
		host := strings.TrimSuffix(strings.ToLower(target), ".")
		ips, err := lookupIPsWithDNSServer(host, dnsServer)
		if err == nil {
			for _, ip := range ips {
				if addr, ok := netIPToAddr(ip); ok {
					resp.ResolvedIPs = append(resp.ResolvedIPs, addr.String())
				}
			}
		}
		if geositePath != "" && isQualifiedDomain(host) {
			matches, err := lookupGeositeCodes(geositePath, host)
			if err != nil {
				resp.Message = appendLookupMessage(resp.Message, "Geosite lookup failed: "+err.Error())
			} else {
				resp.GeositeMatches = matches
			}
		}
	}

	if geoipPath != "" && len(resp.ResolvedIPs) > 0 {
		reader, err := geoquery.OpenGeoIP(geoipPath)
		if err != nil {
			resp.Message = appendLookupMessage(resp.Message, "GeoIP lookup failed: "+err.Error())
		} else {
			defer reader.Close()
			seen := make(map[string]bool)
			for _, ip := range resp.ResolvedIPs {
				addr, err := netip.ParseAddr(ip)
				if err != nil {
					continue
				}
				addr = addr.Unmap()
				codes := reader.LookupCodes(addr)
				if len(codes) == 0 {
					codes = []string{"unknown"}
				}
				entry := ip + " => " + strings.Join(codes, ", ")
				if !seen[entry] {
					seen[entry] = true
					resp.GeoIPMatches = append(resp.GeoIPMatches, entry)
				}
			}
		}
	}

	svc.appendFallbackGeoLookup(resp, assets)
	if resp.Message == "" {
		resp.Message = "Query complete"
	}
	return resp, nil
}

func normalizeGeoLookupTarget(target string) string {
	target = strings.TrimSpace(target)
	if target == "" {
		return ""
	}
	trimmedHost := strings.Trim(target, "[]")
	if addr, err := netip.ParseAddr(trimmedHost); err == nil {
		return addr.Unmap().String()
	}
	if strings.Contains(target, "://") {
		if parsed, err := url.Parse(target); err == nil && parsed.Hostname() != "" {
			return strings.TrimSuffix(strings.ToLower(parsed.Hostname()), ".")
		}
	}
	if host, _, err := net.SplitHostPort(target); err == nil {
		host = strings.Trim(host, "[]")
		if addr, err := netip.ParseAddr(host); err == nil {
			return addr.Unmap().String()
		}
		return strings.TrimSuffix(strings.ToLower(host), ".")
	}
	if strings.ContainsAny(target, "/?#") {
		if parsed, err := url.Parse("https://" + target); err == nil && parsed.Hostname() != "" {
			return strings.TrimSuffix(strings.ToLower(parsed.Hostname()), ".")
		}
	}
	target = strings.SplitN(target, "/", 2)[0]
	target = strings.SplitN(target, "?", 2)[0]
	target = strings.SplitN(target, "#", 2)[0]
	if host, _, err := net.SplitHostPort(target); err == nil {
		target = host
	}
	return strings.TrimSuffix(strings.ToLower(strings.Trim(target, "[]")), ".")
}

func isQualifiedDomain(host string) bool {
	host = strings.TrimSuffix(strings.TrimSpace(host), ".")
	return strings.Contains(host, ".")
}

func (svc *RouteRuleService) GeoTags(assetType string, query string, limit int) (*model.GeoTagsResponse, error) {
	assetType = strings.ToLower(strings.TrimSpace(assetType))
	query = strings.ToLower(strings.TrimSpace(query))
	if assetType == "" {
		assetType = "geosite"
	}
	if assetType != "geosite" && assetType != "geoip" {
		return nil, fmt.Errorf("unsupported geo tag type: %s", assetType)
	}
	if limit <= 0 || limit > 500 {
		limit = 100
	}

	tags, ready, err := svc.loadGeoTags(assetType)
	if err != nil && !ready {
		return nil, err
	}
	resp := &model.GeoTagsResponse{Type: assetType, Tags: []string{}, Ready: ready}
	if !ready {
		resp.Message = assetType + "Database not ready"
		return resp, nil
	}
	resp.Total = len(tags)
	for _, tag := range tags {
		if query != "" && !strings.Contains(strings.ToLower(tag), query) {
			continue
		}
		resp.Tags = append(resp.Tags, tag)
		if len(resp.Tags) >= limit {
			break
		}
	}
	resp.Message = "Query complete"
	if err != nil {
		resp.Message = "Loyalsoldier categories are loaded. SagerNet fallback categories are temporarily unavailable: " + err.Error()
		return resp, nil
	}
	if asset, err := svc.selectedGeoAsset(assetType); err == nil && asset.Source == model.GeoSourceLoyalsoldier {
		resp.Message = "Loyalsoldier categories take priority. SagerNet supplies missing categories"
	}
	return resp, nil
}

func (svc *RouteRuleService) GeoDomains(tag string, limit int, offset int) (*model.GeoDomainsResponse, error) {
	tag = strings.ToLower(strings.TrimSpace(tag))
	if tag == "" {
		return nil, fmt.Errorf("Gesellschaft cannot be empty.")
	}
	if limit <= 0 || limit > 500 {
		limit = 100
	}
	if offset < 0 {
		offset = 0
	}

	geositePath, ready, err := svc.geositePath()
	if err != nil {
		return nil, err
	}
	resp := &model.GeoDomainsResponse{Tag: tag, Items: []model.GeoDomainItem{}, Suggestions: []string{}, Limit: limit, Offset: offset, Ready: ready}
	if !ready {
		resp.Message = "The geosite database is not ready"
		return resp, nil
	}
	fallback := false
	asset, err := svc.selectedGeoAsset("geosite")
	if err != nil {
		return nil, err
	}
	if asset.Source == model.GeoSourceLoyalsoldier {
		catalog, err := svc.geoCategoryCatalog([]model.GeoAsset{asset})
		if err != nil {
			return nil, err
		}
		selected, err := catalog.resolve(generatedGeoRuleSetTag("geosite", tag))
		if err != nil {
			return nil, err
		}
		geositePath = selected.path
		fallback = selected.source == model.GeoSourceSagerNet
	}

	codes, err := cachedGeoAssetCodes("geosite", geositePath)
	if err != nil {
		return nil, err
	}

	codeExists := false
	for _, code := range codes {
		if code == tag {
			codeExists = true
		}
		if strings.Contains(code, tag) && len(resp.Suggestions) < 30 {
			resp.Suggestions = append(resp.Suggestions, code)
		}
	}
	if !codeExists {
		sort.Strings(resp.Suggestions)
		resp.Message = "No exact geosite tag was found"
		return resp, nil
	}
	resp.Suggestions = []string{}

	items, err := cachedGeositeItems(geositePath, tag)
	if err != nil {
		resp.Message = "No exact geosite tag was found"
		return resp, nil
	}
	resp.Total = len(items)
	if offset > len(items) {
		offset = len(items)
		resp.Offset = offset
	}
	end := offset + limit
	if end > len(items) {
		end = len(items)
	}
	for _, item := range items[offset:end] {
		resp.Items = append(resp.Items, model.GeoDomainItem{Type: geositeItemTypeLabel(item.Type), Value: item.Value})
	}
	resp.Message = "Query complete"
	if fallback {
		resp.Message = "This category is missing from Loyalsoldier, so the matching SagerNet category is used"
	}
	return resp, nil
}

func geositeItemTypeLabel(itemType geoquery.GeositeItemType) string {
	switch itemType {
	case geoquery.GeositeRuleTypeDomain:
		return "domain"
	case geoquery.GeositeRuleTypeDomainSuffix:
		return "domain_suffix"
	case geoquery.GeositeRuleTypeDomainKeyword:
		return "domain_keyword"
	case geoquery.GeositeRuleTypeDomainRegex:
		return "domain_regex"
	default:
		return "unknown"
	}
}

func (svc *RouteRuleService) geositePath() (string, bool, error) {
	assets, err := svc.store.ListGeoAssets()
	if err != nil {
		return "", false, err
	}
	for _, asset := range assets {
		if asset.Type != "geosite" || asset.LocalPath == "" {
			continue
		}
		if _, err := os.Stat(asset.LocalPath); err != nil {
			continue
		}
		return asset.LocalPath, true, nil
	}
	return "", false, nil
}

func (svc *RouteRuleService) loadGeoTags(assetType string) ([]string, bool, error) {
	asset, err := svc.selectedGeoAsset(assetType)
	if err != nil {
		return nil, false, err
	}
	if asset.Source == model.GeoSourceLoyalsoldier {
		return svc.loyalsoldierGeoTags(assetType)
	}
	if assetType == "geoip" {
		codes := make([]string, 0, len(geoIPCodeSet))
		for code := range geoIPCodeSet {
			codes = append(codes, code)
		}
		sort.Strings(codes)
		return codes, true, nil
	}
	geositePath, ready, err := svc.geositePath()
	if err != nil {
		return nil, false, err
	}
	if !ready {
		return []string{}, false, nil
	}
	codes, err := cachedGeoAssetCodes("geosite", geositePath)
	if err != nil {
		return nil, false, err
	}
	sort.Strings(codes)
	return codes, true, nil
}

func netIPToAddr(ip net.IP) (netip.Addr, bool) {
	if ip4 := ip.To4(); ip4 != nil {
		return netip.AddrFrom4([4]byte{ip4[0], ip4[1], ip4[2], ip4[3]}), true
	}
	addr, ok := netip.AddrFromSlice(ip)
	if !ok {
		return netip.Addr{}, false
	}
	return addr.Unmap(), true
}

func lookupIPsWithDNSServer(host string, dnsServer string) ([]net.IP, error) {
	if dnsServer == "" || dnsServer == "system" {
		return net.LookupIP(host)
	}
	if _, ok := dohEndpointForServer(dnsServer); ok {
		return lookupIPsWithDoH(host, dnsServer)
	}
	server := dnsServer
	if _, _, err := net.SplitHostPort(server); err != nil {
		server = net.JoinHostPort(server, "53")
	}
	dialer := net.Dialer{Timeout: 5 * time.Second}
	resolver := &net.Resolver{
		PreferGo: true,
		Dial: func(ctx context.Context, network, address string) (net.Conn, error) {
			return dialer.DialContext(ctx, "udp", server)
		},
	}
	ctx, cancel := context.WithTimeout(context.Background(), 6*time.Second)
	defer cancel()
	return resolver.LookupIP(ctx, "ip", host)
}

func lookupIPsWithDoH(host string, dnsServer string) ([]net.IP, error) {
	endpoint, ok := dohEndpointForServer(dnsServer)
	if !ok {
		return nil, fmt.Errorf("unsupported doh server: %s", dnsServer)
	}
	result := make([]net.IP, 0)
	for _, qtype := range []string{"A", "AAAA"} {
		ips, err := lookupDoHType(endpoint, host, qtype)
		if err != nil {
			continue
		}
		result = append(result, ips...)
	}
	if len(result) == 0 {
		return nil, fmt.Errorf("doh returned no records")
	}
	return result, nil
}

func dohEndpointForServer(dnsServer string) (string, bool) {
	switch strings.TrimSpace(dnsServer) {
	case "cloudflare-doh":
		return "https://cloudflare-dns.com/dns-query", true
	case "google-doh":
		return "https://dns.google/resolve", true
	case "aliyun-doh":
		return "https://dns.alidns.com/resolve", true
	case "tencent-doh":
		return "https://doh.pub/resolve", true
	case "1.1.1.1", "1.0.0.1":
		return "https://cloudflare-dns.com/dns-query", true
	case "8.8.8.8", "8.8.4.4":
		return "https://dns.google/resolve", true
	case "223.5.5.5", "223.6.6.6":
		return "https://dns.alidns.com/resolve", true
	case "119.29.29.29", "182.254.116.116":
		return "https://doh.pub/resolve", true
	default:
		return "", false
	}
}

func lookupDoHType(endpoint string, host string, qtype string) ([]net.IP, error) {
	ctx, cancel := context.WithTimeout(context.Background(), 8*time.Second)
	defer cancel()
	query := url.Values{}
	query.Set("name", host)
	query.Set("type", qtype)
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, endpoint+"?"+query.Encode(), nil)
	if err != nil {
		return nil, err
	}
	httpclient.SetBrowserUserAgent(req)
	req.Header.Set("Accept", "application/dns-json")
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("doh status: %d", resp.StatusCode)
	}
	var body struct {
		Answer []struct {
			Data string `json:"data"`
			Type int    `json:"type"`
		} `json:"Answer"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&body); err != nil {
		return nil, err
	}
	ips := make([]net.IP, 0, len(body.Answer))
	for _, answer := range body.Answer {
		if qtype == "A" && answer.Type != 1 {
			continue
		}
		if qtype == "AAAA" && answer.Type != 28 {
			continue
		}
		ip := net.ParseIP(answer.Data)
		if ip != nil {
			ips = append(ips, ip)
		}
	}
	return ips, nil
}

func lookupGeositeCodes(path string, domain string) ([]string, error) {
	reader, codes, err := geoquery.OpenGeosite(path)
	if err != nil {
		return nil, err
	}
	defer reader.Close()
	matches := make([]string, 0)
	for _, code := range codes {
		items, err := reader.Read(code)
		if err != nil {
			continue
		}
		if rule := geoquery.NewGeositeMatcher(items).Match(domain); rule != "" {
			matches = append(matches, code+" ("+rule+")")
		}
	}
	return matches, nil
}

func appendLookupMessage(current string, next string) string {
	if current == "" {
		return next
	}
	return current + "; " + next
}

func (svc *RouteRuleService) runGeoAssetSync(id int64) {
	unlock := svc.lockGeneratedGeoRuleSet(fmt.Sprintf("asset/%d", id))
	defer unlock()
	if svc.geoCtx.Err() != nil {
		return
	}
	item, err := svc.store.GetGeoAsset(id)
	if err != nil || item == nil {
		logging.Error("geo.sync", "get geo asset %d failed: %v", id, err)
		return
	}
	if applied, err := svc.store.SetGeoAssetSyncStateIfCurrent(item, "syncing", ""); err != nil || !applied {
		logging.Error("geo.sync", "set geo sync state failed: %v", err)
		return
	}
	svc.broadcastGeoSync(id, "syncing", 0, "")
	localPath, err := svc.fetchAndCacheGeoAsset(item, func(progress float64) {
		svc.broadcastGeoSync(id, "syncing", progress, "")
	})
	if svc.geoCtx.Err() != nil {
		_, _ = svc.store.SetGeoAssetSyncStateIfCurrent(item, "failed", "Sync interrupted by a service restart")
		return
	}
	if err == nil && item.Source == model.GeoSourceLoyalsoldier {
		var assets []model.GeoAsset
		assets, err = svc.store.ListGeoAssets()
		if err == nil {
			for i := range assets {
				if assets[i].ID == item.ID {
					assets[i].LocalPath = localPath
				}
			}
			err = svc.validateGeoSourceCategories(assets)
		}
	}
	if err != nil {
		logging.Error("geo.sync", "sync geo asset %d failed: %v", id, err)
		if applied, _ := svc.store.SetGeoAssetSyncStateIfCurrent(item, "failed", err.Error()); applied {
			svc.broadcastGeoSync(id, "failed", 0, err.Error())
		}
		return
	}
	if applied, err := svc.store.UpdateGeoAssetSyncResultIfCurrent(item, localPath); err != nil {
		logging.Error("geo.sync", "update geo sync result failed: %v", err)
		_, _ = svc.store.SetGeoAssetSyncStateIfCurrent(item, "failed", err.Error())
		svc.broadcastGeoSync(id, "failed", 0, err.Error())
		return
	} else if !applied {
		logging.Info("geo.sync", "Geo source or download settings changed to ignore old download results: %d", id)
		return
	}
	if svc.reconciler != nil {
		svc.reconciler.Trigger("geo.sync")
	}
	svc.broadcastGeoSync(id, "updated", 100, "")
}

func (svc *RouteRuleService) broadcastGeoSync(id int64, status string, progress float64, syncError string) {
	if svc.realtime == nil {
		return
	}
	svc.realtime.Broadcast("geo.sync", map[string]any{
		"id":       id,
		"status":   status,
		"progress": progress,
		"error":    syncError,
	})
}

func (svc *RouteRuleService) fetchAndCacheGeoAsset(item *model.GeoAsset, reportProgress func(float64)) (string, error) {
	if svc.paths == nil {
		return "", fmt.Errorf("geo directory is not configured")
	}
	settings, err := svc.store.GetUpdateSettings()
	if err != nil {
		return "", fmt.Errorf("Reading download acceleration settings failed: %w", err)
	}
	attempts, err := geoAssetDownloadAttempts(settings, item.URL)
	if err != nil {
		return "", err
	}
	return svc.downloadGeoAsset(item, attempts, reportProgress)
}

func (svc *RouteRuleService) downloadGeoAsset(item *model.GeoAsset, attempts []updateRequestAttempt, reportProgress func(float64)) (string, error) {
	var body []byte
	var err error
	lastProgress := -1
	for index, attempt := range attempts {
		if err := svc.geoCtx.Err(); err != nil {
			return "", err
		}
		client := geoDownloadClient(attempt.client, item.UseProxy)
		logging.Info("geo.sync", "download attempt: %s", attempt.name)
		if reportProgress != nil {
			reportProgress(float64(5 + index*5))
		}
		body, _, err = fetchRouteRuleContentWithLimit(svc.geoCtx, client, attempt.url, func(read, total int64) {
			progress := 20
			if total > 0 {
				progress = 10 + int(float64(read)*75/float64(total))
				if progress > 85 {
					progress = 85
				}
			}
			if reportProgress != nil && progress >= lastProgress+2 {
				lastProgress = progress
				reportProgress(float64(progress))
			}
		}, geoDatabaseMaxSize)
		if err == nil {
			break
		}
		if svc.geoCtx.Err() != nil {
			return "", svc.geoCtx.Err()
		}
		logging.Info("geo.sync", "download attempt failed: %s: %v", attempt.name, err)
	}
	if err != nil {
		return "", err
	}
	if reportProgress != nil {
		reportProgress(90)
	}
	localPath, err := svc.cacheGeoDatabase(item, body)
	if err != nil {
		return "", err
	}
	if reportProgress != nil {
		reportProgress(95)
	}
	return localPath, nil
}

// A mirror selects the download URL. The proxy preference applies to every
// attempt, including the official fallback, without replacing Android's dialer.
func geoDownloadClient(client *http.Client, useProxy bool) *http.Client {
	if !useProxy {
		return client
	}
	clientCopy := *client
	if transport, ok := client.Transport.(*http.Transport); ok {
		proxied := transport.Clone()
		proxied.Proxy = http.ProxyFromEnvironment
		clientCopy.Transport = proxied
	}
	return &clientCopy
}

func geoAssetDownloadAttempts(settings *model.UpdateSettingsResponse, upstream string) ([]updateRequestAttempt, error) {
	// Only the built-in public databases may be sent to additional mirrors.
	// Preserve an explicit direct selection and private/custom download URLs.
	if !isGitHubFileURL(upstream) {
		return buildUpdateRequestAttempts(nil, upstream)
	}
	if settings == nil || settings.Acceleration == "" {
		return buildUpdateRequestAttempts(settings, upstream)
	}
	for _, source := range []string{model.GeoSourceSagerNet, model.GeoSourceLoyalsoldier} {
		if upstream != model.GeoSourceAssetURL(source, "geoip") && upstream != model.GeoSourceAssetURL(source, "geosite") {
			continue
		}
		attempts := buildGitHubDownloadAttempts(settings, upstream)
		// Allow large bodies to finish, but don't spend the entire transfer
		// budget waiting for a stalled mirror to send its first headers.
		for _, attempt := range attempts {
			attempt.client.Timeout = 30 * time.Second
			transport := attempt.client.Transport.(*http.Transport)
			transport.ResponseHeaderTimeout = 5 * time.Second
			transport.TLSHandshakeTimeout = 5 * time.Second
			dialer := controlPlaneDialer(5 * time.Second)
			transport.DialContext = dialer.DialContext
		}
		return attempts, nil
	}
	return buildUpdateRequestAttempts(settings, upstream)
}

func (svc *RouteRuleService) SubscriptionContent(ctx context.Context, id int64) ([]byte, string, error) {
	item, data, err := svc.cachedRuleSubscription(ctx, id)
	if err != nil {
		return nil, "", err
	}
	if len(data) > 0 {
		return data, routeRuleSubscriptionContentType(item.Format), nil
	}
	return svc.loadRuleSubscription(ctx, item)
}

// Separate local reads from downloads so startup can check the core's last
// verified rules before attempting to reach an unavailable upstream.
func (svc *RouteRuleService) cachedRuleSubscription(ctx context.Context, id int64) (*model.RouteRuleSubscription, []byte, error) {
	if err := ctx.Err(); err != nil {
		return nil, nil, err
	}
	item, err := svc.store.GetRouteRuleSubscription(id)
	if err != nil {
		return nil, nil, err
	}
	if item == nil {
		return nil, nil, fmt.Errorf("route rule subscription not found")
	}
	if item.CachedPath != "" {
		if data, err := os.ReadFile(item.CachedPath); err == nil && len(data) > 0 {
			return item, data, nil
		}
	}
	return item, nil, nil
}

func (svc *RouteRuleService) loadRuleSubscription(ctx context.Context, item *model.RouteRuleSubscription) ([]byte, string, error) {
	id := item.ID
	logging.Info("route_rule_subscription.convert", "loading route rule subscription content: %d", id)
	data, contentType, cachedPath, err := svc.fetchAndCacheRouteRuleSubscription(ctx, item)
	if err != nil {
		return nil, "", err
	}
	if err := ctx.Err(); err != nil {
		_ = os.Remove(cachedPath)
		return nil, "", err
	}
	updated, applied, err := svc.store.UpdateRouteRuleSubscriptionSyncResultIfCurrent(id, item.UpdatedAt, cachedPath)
	if err != nil {
		logging.Error("route_rule_subscription.sync", "update sync result failed: %v", err)
		_ = os.Remove(cachedPath)
		return nil, "", err
	}
	if !applied {
		_ = os.Remove(cachedPath)
		if updated != nil && updated.URL == item.URL && updated.Format == item.Format && updated.UseProxy == item.UseProxy && updated.Tag == item.Tag {
			return data, contentType, nil
		}
		return nil, "", fmt.Errorf("route rule subscription changed while content was loading")
	}
	if item.CachedPath != "" && updated != nil && item.CachedPath != updated.CachedPath {
		_ = os.Remove(item.CachedPath)
	}
	return data, contentType, nil
}

func (svc *RouteRuleService) runRuleSubscriptionSync(id int64) {
	item, started, err := svc.prepareRuleSubscriptionSync(id)
	if err != nil {
		logging.Error("route_rule_subscription.sync", "get route rule subscription %d failed: %v", id, err)
		return
	}
	if item == nil || !started {
		return
	}
	svc.executeRuleSubscriptionSync(item)
}

func (svc *RouteRuleService) prepareRuleSubscriptionSync(id int64) (*model.RouteRuleSubscription, bool, error) {
	item, claimed, err := svc.store.ClaimRouteRuleSubscriptionSync(id, 30)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, false, nil
	}
	if err != nil || !claimed {
		return item, false, err
	}
	svc.broadcastRuleSubscriptionSync(id, "syncing", 30, "")
	return item, true, nil
}

func (svc *RouteRuleService) executeRuleSubscriptionSync(item *model.RouteRuleSubscription) {
	id := item.ID
	_, _, cachedPath, err := svc.fetchAndCacheRouteRuleSubscription(context.Background(), item)
	if err != nil {
		logging.Error("route_rule_subscription.sync", "sync rule subscription %d failed: %v", id, err)
		applied, stateErr := svc.store.SetRouteRuleSubscriptionSyncStateIfCurrent(id, item.UpdatedAt, "failed", 0, err.Error())
		if stateErr != nil {
			logging.Error("route_rule_subscription.sync", "set failed state failed: %v", stateErr)
		} else if applied {
			svc.broadcastRuleSubscriptionSync(id, "failed", 0, err.Error())
		}
		return
	}
	updated, applied, err := svc.store.UpdateRouteRuleSubscriptionSyncResultIfCurrent(id, item.UpdatedAt, cachedPath)
	if err != nil {
		logging.Error("route_rule_subscription.sync", "update sync result failed: %v", err)
		_ = os.Remove(cachedPath)
		return
	}
	if !applied {
		_ = os.Remove(cachedPath)
		logging.Info("route_rule_subscription.sync", "discarded stale sync result for rule subscription %d", id)
		return
	}
	if item.CachedPath != "" && updated != nil && item.CachedPath != updated.CachedPath {
		_ = os.Remove(item.CachedPath)
	}
	if svc.reconciler != nil {
		svc.reconciler.Trigger("route_rule_subscription.sync")
	}
	svc.broadcastRuleSubscriptionSync(id, "updated", 100, "")
}

func (svc *RouteRuleService) broadcastRuleSubscriptionSync(id int64, status string, progress float64, syncError string) {
	if svc.realtime == nil {
		return
	}
	svc.realtime.Broadcast("route_rule_subscription.sync", map[string]any{
		"id":       id,
		"status":   status,
		"progress": progress,
		"error":    syncError,
	})
}

// Match public upstream rule files, never an arbitrary subscription just
// because its user-selected tag starts with "geoip-" or "geosite-".
func publicGeoRuleURL(raw string) bool {
	name, ok := strings.CutSuffix(path.Base(raw), ".srs")
	if !ok {
		return false
	}
	if isGeneratedGeoRuleSetTag(name) && raw == generatedGeoRuleSetURL(name) {
		return true
	}
	return geoIPCodePattern.MatchString(name) && raw == "https://raw.githubusercontent.com/Loyalsoldier/geoip/release/srs/"+name+".srs"
}

func (svc *RouteRuleService) fetchAndCacheRouteRuleSubscription(ctx context.Context, item *model.RouteRuleSubscription) ([]byte, string, string, error) {
	if svc.paths == nil || svc.paths.RulesDir == "" {
		return nil, "", "", fmt.Errorf("rules directory is not configured")
	}
	var body []byte
	var err error
	if item.Format == "binary" && publicGeoRuleURL(item.URL) {
		body, err = svc.fetchGeneratedGeoRuleSetContent(ctx, item.URL, item.UseProxy)
		if err == nil {
			err = validateGeneratedGeoRuleSet(body)
		}
	} else {
		body, err = fetchRouteRuleSubscriptionContent(ctx, item.URL, item.UseProxy)
	}
	if err != nil {
		return nil, "", "", err
	}
	data := body
	if item.Format == "source" {
		if !json.Valid(body) {
			return nil, "", "", fmt.Errorf("source rule subscription is not valid json")
		}
	} else if item.Format == "clash" {
		ruleSet, err := parser.ParseClashRuleSetYAML(body)
		if err != nil {
			return nil, "", "", err
		}
		data, err = json.Marshal(ruleSet)
		if err != nil {
			return nil, "", "", fmt.Errorf("marshal converted rule set: %w", err)
		}
	}
	if err := ctx.Err(); err != nil {
		return nil, "", "", err
	}
	cacheDir := svc.paths.RulesDir
	if err := os.MkdirAll(cacheDir, 0755); err != nil {
		return nil, "", "", fmt.Errorf("create rules cache dir: %w", err)
	}
	// Content reads and a sync can fetch the same revision concurrently.
	// Only the winner publishes its file; canceling a read must not delete it.
	file, err := os.CreateTemp(cacheDir, ruleSubscriptionCachePattern(item))
	if err != nil {
		return nil, "", "", fmt.Errorf("create rule subscription cache: %w", err)
	}
	_, writeErr := file.Write(data)
	if err := errors.Join(writeErr, file.Close()); err != nil {
		_ = os.Remove(file.Name())
		return nil, "", "", fmt.Errorf("write rule subscription cache: %w", err)
	}
	return data, routeRuleSubscriptionContentType(item.Format), file.Name(), nil
}

func ruleSubscriptionCachePattern(item *model.RouteRuleSubscription) string {
	ext := ".srs"
	if item.Format == "source" || item.Format == "clash" {
		ext = ".json"
	}
	name := slugRouteRuleSubscriptionTag(item.Tag)
	if name == "" {
		name = fmt.Sprintf("rule-%d", item.ID)
	}
	return fmt.Sprintf("%d-%s-*%s", item.ID, name, ext)
}

func (svc *RouteRuleService) GeneratedGeoRuleSetContent(tag string) ([]byte, string, error) {
	return svc.GeneratedGeoRuleSetContentContext(context.Background(), tag)
}

func (svc *RouteRuleService) GeneratedGeoRuleSetContentContext(ctx context.Context, tag string) ([]byte, string, error) {
	return svc.generatedGeoRuleSetContentContext(ctx, tag, generatedGeoRuleSetURL(tag))
}

func (svc *RouteRuleService) generatedGeoRuleSetContent(tag, upstreamURL string) ([]byte, string, error) {
	return svc.generatedGeoRuleSetContentContext(context.Background(), tag, upstreamURL)
}

func (svc *RouteRuleService) generatedGeoRuleSetContentContext(ctx context.Context, tag, upstreamURL string) ([]byte, string, error) {
	if svc.paths == nil || svc.paths.RulesDir == "" {
		return nil, "", fmt.Errorf("rules directory is not configured")
	}
	return svc.cachedGeneratedGeoRuleSetContentContext(ctx, tag, upstreamURL, filepath.Join(svc.paths.RulesDir, "geo"))
}

// cacheDir is chosen by the source-specific caller, never by a request parameter.
func (svc *RouteRuleService) cachedGeneratedGeoRuleSetContentContext(ctx context.Context, tag, upstreamURL, cacheDir string) ([]byte, string, error) {
	tag = strings.ToLower(strings.TrimSpace(tag))
	if !isGeneratedGeoRuleSetTag(tag) {
		return nil, "", fmt.Errorf("invalid generated geo rule set tag")
	}
	if strings.TrimSpace(cacheDir) == "" {
		return nil, "", fmt.Errorf("rules directory is not configured")
	}

	cachePath := filepath.Join(cacheDir, tag+".srs")
	if task := geoTransferFor(ctx); task != nil {
		task.path = cachePath
	}
	unlock := svc.lockGeneratedGeoRuleSet(cachePath)
	defer unlock()

	cachedData, cacheErr := os.ReadFile(cachePath)
	if cacheErr != nil && !os.IsNotExist(cacheErr) {
		return nil, "", fmt.Errorf("read generated geo rule set cache: %w", cacheErr)
	}
	hasValidCache := cacheErr == nil
	if hasValidCache {
		if err := svc.validateCachedGeoRuleSet(ctx, cachedData, cachePath); err != nil {
			hasValidCache = false
			logging.Error("route_rule_geo.cache", "Ignore invalid GeoCache %s: %v", tag, err)
		}
	}
	useCachedOnRefreshError := func(action string, refreshErr error) ([]byte, string, error) {
		if hasValidCache {
			if task := geoTransferFor(ctx); task != nil {
				task.warning = fmt.Errorf("%s: %w", action, refreshErr)
			}
			logging.Error("route_rule_geo.cache", "%s Continue with old caches %s: %v", action, tag, refreshErr)
			return cachedData, "application/octet-stream", nil
		}
		return nil, "", fmt.Errorf("%s: %w", action, refreshErr)
	}
	if hasValidCache {
		info, err := os.Stat(cachePath)
		if err != nil {
			return nil, "", fmt.Errorf("stat generated geo rule set cache: %w", err)
		}

		if svc.useGeoCache(ctx, tag, info.ModTime()) {
			logging.Info("route_rule_geo.cache", "Use the Geo rule to collect caches: %s", tag)
			return cachedData, "application/octet-stream", nil
		}
		logging.Info("route_rule_geo.cache", "Geo Cache has expired and is about to be refreshed: %s", tag)
	}

	useProxy := false
	if task := geoTransferFor(ctx); task != nil {
		useProxy = task.useProxy
		task.report(-1)
	}
	data, err := svc.fetchGeneratedGeoRuleSetContent(ctx, upstreamURL, useProxy)
	if err != nil {
		return useCachedOnRefreshError("Failed to download Geo ruleset"+tag, err)
	}
	if len(data) == 0 {
		return useCachedOnRefreshError("Downloaded Geo ruleset is empty"+tag, fmt.Errorf("empty response"))
	}
	if err := validateGeneratedGeoRuleSet(data); err != nil {
		return useCachedOnRefreshError("Geo ruleset verification failed"+tag, err)
	}
	if err := os.MkdirAll(cacheDir, 0755); err != nil {
		return useCachedOnRefreshError("Failed to create the Geo rule cache directory", err)
	}
	tmpFile, err := os.CreateTemp(cacheDir, "."+tag+"-*.tmp")
	if err != nil {
		return useCachedOnRefreshError("Could not create a temporary Geo rule set file", err)
	}
	tmpPath := tmpFile.Name()
	defer os.Remove(tmpPath)
	if _, err := tmpFile.Write(data); err != nil {
		_ = tmpFile.Close()
		return useCachedOnRefreshError("Writing to the Geo ruleset cache failed", err)
	}
	if err := tmpFile.Close(); err != nil {
		return useCachedOnRefreshError("Close GeoCache failed", err)
	}
	if err := svc.validateCachedGeoRuleSet(ctx, data, tmpPath); err != nil {
		return useCachedOnRefreshError("sing-box could not parse Geo ruleset"+tag, err)
	}
	if err := atomicReplaceFile(tmpPath, cachePath); err != nil {
		return useCachedOnRefreshError("Failed to replace the Geo rule cache", err)
	}

	logging.Info("route_rule_geo.cache", "Geo ruleset Cache: %s", tag)
	return data, "application/octet-stream", nil
}

type geoCacheLock struct {
	sync.RWMutex
	users int
}

func (svc *RouteRuleService) lockGeneratedGeoRuleSet(tag string) func() {
	return svc.acquireGeoLock(tag, false)
}

func (svc *RouteRuleService) readLockGeneratedGeoRuleSet(tag string) func() {
	return svc.acquireGeoLock(tag, true)
}

// Count waiters before blocking so a lock cannot be replaced underneath them.
func (svc *RouteRuleService) acquireGeoLock(tag string, read bool) func() {
	svc.cacheMu.Lock()
	lock := svc.cacheLocks[tag]
	if lock == nil {
		lock = &geoCacheLock{}
		svc.cacheLocks[tag] = lock
	}
	lock.users++
	svc.cacheMu.Unlock()
	var guard sync.Locker = lock
	if read {
		guard = lock.RLocker()
	}
	guard.Lock()
	return func() {
		guard.Unlock()
		svc.cacheMu.Lock()
		lock.users--
		if lock.users == 0 {
			delete(svc.cacheLocks, tag)
		}
		svc.cacheMu.Unlock()
	}
}

func (svc *RouteRuleService) fetchGeneratedGeoRuleSetContent(ctx context.Context, upstreamURL string, useProxy bool) ([]byte, error) {
	settings, err := svc.store.GetUpdateSettings()
	if err != nil {
		return nil, fmt.Errorf("read update acceleration settings: %w", err)
	}
	attempts := buildGitHubDownloadAttempts(settings, upstreamURL)
	downloadCtx, cancel := context.WithTimeout(ctx, generatedGeoRuleSetDownloadTimeout)
	defer cancel()
	var lastErr error
	for _, attempt := range attempts {
		logging.Info("route_rule_geo.download", "download attempt: %s", attempt.name)
		client := geoDownloadClient(attempt.client, useProxy)
		var progress func(int64, int64)
		if task := geoTransferFor(ctx); task != nil {
			progress = func(read, total int64) {
				if total > 0 {
					task.report(min(99, int(read*100/total)))
				}
			}
		}
		data, err := fetchRouteRuleSubscriptionContentWithClientContextProgress(downloadCtx, client, attempt.url, progress)
		if err == nil {
			return data, nil
		}
		lastErr = err
		logging.Info("route_rule_geo.download", "download attempt failed: %s: %v", attempt.name, err)
		if downloadCtx.Err() != nil {
			break
		}
	}
	return nil, lastErr
}

func routeRuleSubscriptionContentType(format string) string {
	if format == "binary" {
		return "application/octet-stream"
	}
	return "application/json; charset=utf-8"
}

func (svc *RouteRuleService) validateRouteRule(req *model.RouteRuleRequest) error {
	if err := validateRouteRule(req); err != nil {
		return err
	}
	if err := svc.validateGeoIPRuleValues(req.RuleType, req.Values); err != nil {
		return err
	}
	return svc.validateGeoSiteRuleValues(req.RuleType, req.Values)
}

func (svc *RouteRuleService) validateRouteRuleOutboundName(req *model.RouteRuleRequest, currentRuleID int64) error {
	name := strings.TrimSpace(req.Name)
	switch strings.ToLower(name) {
	case "direct", "proxy", "block", "reject", "bypass":
		return fmt.Errorf("Route rule name %q uses a reserved outbound tag", name)
	}

	rules, err := svc.store.ListRouteRules()
	if err != nil {
		return err
	}
	for _, rule := range rules {
		if rule.ID != currentRuleID && strings.TrimSpace(rule.Name) == name {
			return fmt.Errorf("%w: Route rule name %q already exists", ErrRouteRuleNameConflict, name)
		}
	}
	if req.Outbound != "direct" && req.Outbound != "proxy" {
		return nil
	}

	groups, err := svc.store.ListNodeGroups()
	if err != nil {
		return err
	}
	for _, group := range groups {
		if group.Enabled && strings.TrimSpace(group.Name) == name {
			return fmt.Errorf("%w: Route rule name %q conflicts with an active node group outbound tag", ErrRouteRuleNameConflict, name)
		}
	}
	collections, err := svc.store.ListProxyCollections()
	if err != nil {
		return err
	}
	for _, collection := range collections {
		if !collection.Enabled || (currentRuleID > 0 && collection.RouteRuleID == currentRuleID) {
			continue
		}
		if strings.TrimSpace(collection.Name) == name {
			return fmt.Errorf("%w: Route rule name %q conflicts with an active policy group outbound tag", ErrRouteRuleNameConflict, name)
		}
	}
	return nil
}

func normalizeRouteRuleNameConflict(err error) error {
	message := strings.ToLower(err.Error())
	if strings.Contains(message, "unique constraint") && strings.Contains(message, "route_rules.name") {
		return fmt.Errorf("%w: The router name already exists", ErrRouteRuleNameConflict)
	}
	return err
}

func validateRouteRule(req *model.RouteRuleRequest) error {
	req.Name = strings.TrimSpace(req.Name)
	req.RuleType = strings.TrimSpace(req.RuleType)
	req.Outbound = strings.TrimSpace(req.Outbound)
	req.Values = store.NormalizeRouteRuleValues(req.Values)
	if req.Name == "" {
		return fmt.Errorf("route rule name is required")
	}
	if !isRouteRuleType(req.RuleType) {
		return fmt.Errorf("unsupported route rule type")
	}
	if len(req.Values) == 0 {
		return fmt.Errorf("route rule values are required")
	}
	if req.RuleType == "source_ip_cidr" {
		return normalizeDeviceRule(req)
	}
	if len(req.DirectDomains) > 0 {
		return fmt.Errorf("The direct domain white list only supports the equipment rules")
	}
	switch req.Outbound {
	case "proxy", "direct", "block", "bypass":
	default:
		return fmt.Errorf("outbound must be proxy, direct, bypass, or block")
	}
	if req.RuleType == "mixed" {
		if _, err := parseMixedRouteRuleValues(req.Values); err != nil {
			return err
		}
		return validateMixedRouteRuleValues(req.Values)
	}
	if req.RuleType == "ip_cidr" {
		return validateIPCidrValues(req.Values)
	}
	if req.RuleType == "geoip" {
		return validateGeoIPValues(req.Values)
	}
	if req.Priority <= 0 {
		req.Priority = 0
	}
	return nil
}

func (svc *RouteRuleService) validateGeoSiteRuleValues(ruleType string, values []string) error {
	geositeValues := make([]string, 0)
	if ruleType == "geosite" {
		geositeValues = append(geositeValues, values...)
	}
	if ruleType == "mixed" {
		items, err := parseMixedRouteRuleValues(values)
		if err != nil {
			return err
		}
		for _, item := range items {
			if item.RuleType == "geosite" {
				geositeValues = append(geositeValues, item.Value)
			}
		}
	}
	if len(geositeValues) == 0 {
		return nil
	}
	if handled, err := svc.validateLoyalsoldierCategories("geosite", geositeValues); handled {
		return err
	}
	codes, ready, err := svc.loadGeoTags("geosite")
	if err != nil {
		return err
	}
	if !ready {
		return nil
	}
	codeSet := make(map[string]bool, len(codes))
	for _, code := range codes {
		codeSet[strings.ToLower(code)] = true
	}
	for _, value := range geositeValues {
		trimmed := strings.ToLower(strings.TrimSpace(value))
		if strings.HasPrefix(trimmed, "geosite-") {
			trimmed = strings.TrimPrefix(trimmed, "geosite-")
		}
		if trimmed == "" {
			continue
		}
		if !codeSet[trimmed] {
			return fmt.Errorf("Geosite tag does not exist: %s", value)
		}
	}
	return nil
}

func routeRuleSingboxKey(ruleType string) string {
	return ruleType
}

func validateRouteRuleSubscription(req *model.RouteRuleSubscriptionRequest) error {
	req.Name = strings.TrimSpace(req.Name)
	req.Tag = strings.TrimSpace(req.Tag)
	req.URL = strings.TrimSpace(req.URL)
	req.Format = strings.TrimSpace(req.Format)
	req.SyncMode = strings.TrimSpace(req.SyncMode)
	req.SyncTime = strings.TrimSpace(req.SyncTime)
	if req.Name == "" {
		return fmt.Errorf("route rule subscription name is required")
	}
	if req.URL == "" {
		return fmt.Errorf("route rule subscription url is required")
	}
	parsed, err := url.Parse(req.URL)
	if err != nil || parsed.Host == "" || (parsed.Scheme != "http" && parsed.Scheme != "https") {
		return fmt.Errorf("route rule subscription url must be http or https")
	}
	if req.Tag == "" {
		req.Tag = defaultRouteRuleSubscriptionTag(req.Name, req.URL)
	}
	if req.Tag == "" {
		return fmt.Errorf("route rule subscription tag is required")
	}
	if !isRouteRuleSubscriptionTag(req.Tag) {
		return fmt.Errorf("route rule subscription tag can only contain letters, numbers, dash, and underscore")
	}
	if req.Format == "" || req.Format == "auto" {
		req.Format = detectRouteRuleSubscriptionFormat(req.URL)
	}
	switch req.Format {
	case "binary", "source", "clash":
	default:
		return fmt.Errorf("route rule subscription format must be auto, binary, source, or clash")
	}
	if req.SyncMode == "" {
		req.SyncMode = "daily"
	}
	switch req.SyncMode {
	case "off", "daily", "weekly", "monthly":
	default:
		return fmt.Errorf("route rule subscription sync mode must be off, daily, weekly, or monthly")
	}
	if req.SyncMode != "off" {
		if req.SyncTime == "" {
			req.SyncTime = "04:00:00"
		}
		if !syncTimePattern.MatchString(req.SyncTime) {
			return fmt.Errorf("route rule subscription sync time must be HH:MM:SS")
		}
	}
	if req.SyncMode == "weekly" && (req.SyncWeekday < 0 || req.SyncWeekday > 6) {
		return fmt.Errorf("route rule subscription sync weekday must be 0-6")
	}
	if req.SyncMode == "monthly" && (req.SyncWeekday < 1 || req.SyncWeekday > 31) {
		return fmt.Errorf("route rule subscription sync day of month must be 1-31")
	}
	return nil
}

func validateGeoAssetRequest(req *model.GeoAssetRequest) error {
	req.URL = strings.TrimSpace(req.URL)
	req.SyncMode = strings.TrimSpace(req.SyncMode)
	req.SyncTime = strings.TrimSpace(req.SyncTime)
	if req.URL == "" {
		return fmt.Errorf("geo asset url is required")
	}
	parsed, err := url.Parse(req.URL)
	if err != nil || parsed.Host == "" || (parsed.Scheme != "http" && parsed.Scheme != "https") {
		return fmt.Errorf("geo asset url must be http or https")
	}
	if req.SyncMode == "" {
		req.SyncMode = "daily"
	}
	switch req.SyncMode {
	case "off", "daily", "weekly", "monthly":
	default:
		return fmt.Errorf("geo asset sync mode must be off, daily, weekly, or monthly")
	}
	if req.SyncMode != "off" {
		if req.SyncTime == "" {
			req.SyncTime = "03:30:00"
		}
		if !syncTimePattern.MatchString(req.SyncTime) {
			return fmt.Errorf("geo asset sync time must be HH:MM:SS")
		}
	}
	if req.SyncMode == "weekly" && (req.SyncWeekday < 0 || req.SyncWeekday > 6) {
		return fmt.Errorf("geo asset sync weekday must be 0-6")
	}
	if req.SyncMode == "monthly" && (req.SyncWeekday < 1 || req.SyncWeekday > 31) {
		return fmt.Errorf("geo asset sync day of month must be 1-31")
	}
	return nil
}

func fetchRouteRuleSubscriptionContent(ctx context.Context, rawURL string, useProxy bool) ([]byte, error) {
	transport := directHTTPTransport()
	if useProxy {
		transport.Proxy = http.ProxyFromEnvironment
	}
	client := &http.Client{Timeout: 60 * time.Second, Transport: transport}
	defer client.CloseIdleConnections()
	return fetchRouteRuleSubscriptionContentWithClient(ctx, client, rawURL)
}

func fetchRouteRuleSubscriptionContentWithClient(ctx context.Context, client *http.Client, rawURL string) ([]byte, error) {
	var lastErr error
	for attempt := 1; attempt <= routeRuleSubscriptionFetchAttempts; attempt++ {
		data, retry, err := fetchRouteRuleSubscriptionContentOnce(ctx, client, rawURL, nil)
		if err == nil {
			return data, nil
		}
		lastErr = err
		if !retry || attempt == routeRuleSubscriptionFetchAttempts {
			return nil, err
		}
		client.CloseIdleConnections()
		logging.Info("route_rule_subscription.sync", "retrying interrupted download, attempt=%d/%d", attempt+1, routeRuleSubscriptionFetchAttempts)
	}
	return nil, lastErr
}

func fetchRouteRuleSubscriptionContentWithClientProgress(client *http.Client, rawURL string, progress func(read, total int64)) ([]byte, error) {
	return fetchRouteRuleSubscriptionContentWithClientContextProgress(context.Background(), client, rawURL, progress)
}

func fetchRouteRuleSubscriptionContentWithClientContext(ctx context.Context, client *http.Client, rawURL string) ([]byte, error) {
	return fetchRouteRuleSubscriptionContentWithClientContextProgress(ctx, client, rawURL, nil)
}

func fetchRouteRuleSubscriptionContentWithClientContextProgress(ctx context.Context, client *http.Client, rawURL string, progress func(read, total int64)) ([]byte, error) {
	data, _, err := fetchRouteRuleSubscriptionContentOnce(ctx, client, rawURL, progress)
	return data, err
}

func fetchRouteRuleSubscriptionContentOnce(ctx context.Context, client *http.Client, rawURL string, progress func(read, total int64)) ([]byte, bool, error) {
	return fetchRouteRuleContentWithLimit(ctx, client, rawURL, progress, routeRuleSubscriptionContentMaxSize)
}

func fetchRouteRuleContentWithLimit(ctx context.Context, client *http.Client, rawURL string, progress func(read, total int64), maxSize int64) ([]byte, bool, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, rawURL, nil)
	if err != nil {
		return nil, false, fmt.Errorf("create rule subscription request: %w", err)
	}
	httpclient.SetBrowserUserAgent(req)
	resp, err := client.Do(req)
	if err != nil {
		return nil, ctx.Err() == nil, fmt.Errorf("fetch rule subscription: %w", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		retry := resp.StatusCode == http.StatusRequestTimeout || resp.StatusCode == http.StatusTooManyRequests || resp.StatusCode >= 500
		return nil, retry, fmt.Errorf("fetch rule subscription failed: http %d", resp.StatusCode)
	}
	reader := io.Reader(io.LimitReader(resp.Body, maxSize+1))
	if progress != nil {
		reader = &downloadProgressReader{Reader: reader, total: resp.ContentLength, report: progress}
	}
	data, err := io.ReadAll(reader)
	if err != nil {
		return nil, ctx.Err() == nil, fmt.Errorf("read rule subscription: %w", err)
	}
	if len(data) == 0 {
		return nil, true, fmt.Errorf("rule subscription response is empty")
	}
	if int64(len(data)) > maxSize {
		return nil, false, fmt.Errorf("rule subscription response exceeds %d bytes", maxSize)
	}
	return data, false, nil
}

type downloadProgressReader struct {
	io.Reader
	total  int64
	read   int64
	report func(read, total int64)
}

func (reader *downloadProgressReader) Read(buffer []byte) (int, error) {
	count, err := reader.Reader.Read(buffer)
	if count > 0 {
		reader.read += int64(count)
		reader.report(reader.read, reader.total)
	}
	return count, err
}

func detectRouteRuleSubscriptionFormat(rawURL string) string {
	parsed, err := url.Parse(rawURL)
	path := strings.ToLower(rawURL)
	if err == nil {
		path = strings.ToLower(parsed.Path)
	}
	switch {
	case strings.HasSuffix(path, ".yaml"), strings.HasSuffix(path, ".yml"):
		return "clash"
	case strings.HasSuffix(path, ".json"):
		return "source"
	default:
		return "binary"
	}
}

func routeRuleSubscriptionContentURL(baseURL string, id int64) string {
	return strings.TrimRight(strings.TrimSpace(baseURL), "/") +
		fmt.Sprintf("%s%d%s", subscriptionContentPath, id, ruleSetContentSuffix)
}

func (svc *RouteRuleService) ensureRouteRuleSubscriptionTagUnique(id int64, tag string) error {
	items, err := svc.store.ListRouteRuleSubscriptions()
	if err != nil {
		return err
	}
	for _, item := range items {
		if item.Tag == tag && item.ID != id {
			return fmt.Errorf("route rule subscription tag already exists")
		}
	}
	return nil
}

func defaultRouteRuleSubscriptionTag(name string, rawURL string) string {
	if tag := slugRouteRuleSubscriptionTag(name); tag != "" {
		return tag
	}
	parsed, err := url.Parse(rawURL)
	if err != nil {
		return ""
	}
	path := strings.Trim(parsed.Path, "/")
	if tag := slugRouteRuleSubscriptionTag(path); tag != "" {
		return tag
	}
	return slugRouteRuleSubscriptionTag(parsed.Host)
}

func slugRouteRuleSubscriptionTag(value string) string {
	value = strings.ToLower(strings.TrimSpace(value))
	var b strings.Builder
	lastDash := false
	for _, r := range value {
		if r > unicode.MaxASCII {
			continue
		}
		if (r >= 'a' && r <= 'z') || (r >= '0' && r <= '9') || r == '_' {
			b.WriteRune(r)
			lastDash = false
			continue
		}
		if r == '-' || r == '.' || r == '/' || unicode.IsSpace(r) {
			if b.Len() > 0 && !lastDash {
				b.WriteByte('-')
				lastDash = true
			}
		}
	}
	return strings.Trim(b.String(), "-")
}

func isRouteRuleSubscriptionTag(value string) bool {
	for _, r := range value {
		if (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || (r >= '0' && r <= '9') || r == '-' || r == '_' {
			continue
		}
		return false
	}
	return value != ""
}

func isGeneratedGeoRuleSetTag(value string) bool {
	if !strings.HasPrefix(value, "geoip-") && !strings.HasPrefix(value, "geosite-") {
		return false
	}
	for _, r := range value {
		if (r >= 'a' && r <= 'z') || (r >= '0' && r <= '9') || r == '-' || r == '_' || r == '@' || r == '!' {
			continue
		}
		return false
	}
	return true
}
