package service

import (
	"context"
	"errors"
	"fmt"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/robfig/cron/v3"
)

func (s *ProxyCollectionService) StartScheduler() {
	s.healthJobsMu.Lock()
	defer s.healthJobsMu.Unlock()

	collections, err := s.store.ListProxyCollections()
	if err != nil {
		logging.Error("proxy_collection.scheduler", "Loading strategy group failed: %v", err)
		return
	}
	for _, collection := range collections {
		s.scheduleHealthCheckJobLocked(collection)
	}
	s.cron.Start()
	s.mu.Lock()
	taskCount := len(s.entries)
	s.mu.Unlock()
	logging.Info("proxy_collection.scheduler", "Health check scheduler started with %d tasks", taskCount)
}

func (s *ProxyCollectionService) StopScheduler() {
	s.healthJobsMu.Lock()
	defer s.healthJobsMu.Unlock()

	ctx := s.cron.Stop()
	<-ctx.Done()
	logging.Info("proxy_collection.scheduler", "Health check scheduler stopped.")
}

func (s *ProxyCollectionService) scheduleHealthCheckJobLocked(collection *model.ProxyCollection) {
	if collection == nil || !collection.Enabled || collection.Type != "urltest" {
		return
	}
	settings, err := s.store.GetConnectivitySettings()
	if err != nil {
		logging.Error("proxy_collection.scheduler", "Reading connectivity speedset failed %d: %v", collection.ID, err)
		return
	}
	entryID, err := s.cron.AddFunc(fmt.Sprintf("@every %ds", settings.IntervalSeconds), func() {
		if _, err := s.Test(collection.ID); err != nil {
			logging.Error("proxy_collection.test", "Time health check failed %d: %v", collection.ID, err)
			if s.realtime != nil {
				s.realtime.Broadcast("collection.test", &model.CollectionTestResponse{CollectionID: collection.ID, Error: err.Error(), Results: []model.CollectionTestNodeResult{}})
			}
		}
	})
	if err != nil {
		logging.Error("proxy_collection.scheduler", "Add health check job failed %d: %v", collection.ID, err)
		return
	}
	s.mu.Lock()
	s.entries[collection.ID] = entryID
	s.mu.Unlock()
}

func (s *ProxyCollectionService) RefreshHealthCheckJobs() {
	s.healthJobsMu.Lock()
	defer s.healthJobsMu.Unlock()

	s.mu.Lock()
	entryIDs := make([]cron.EntryID, 0, len(s.entries))
	for _, entryID := range s.entries {
		entryIDs = append(entryIDs, entryID)
	}
	s.entries = make(map[int]cron.EntryID)
	s.mu.Unlock()
	for _, entryID := range entryIDs {
		s.cron.Remove(entryID)
	}

	collections, err := s.store.ListProxyCollections()
	if err != nil {
		logging.Error("proxy_collection.scheduler", "This post is part of our special coverage Syria Protests 2011. %v", err)
		return
	}
	for _, collection := range collections {
		s.scheduleHealthCheckJobLocked(collection)
	}
	s.mu.Lock()
	taskCount := len(s.entries)
	s.mu.Unlock()
	logging.Info("proxy_collection.scheduler", "Health check-ups have been updated. Number of tasks: %d", taskCount)
}

func (s *ProxyCollectionService) removeHealthCheckJob(id int) {
	s.healthJobsMu.Lock()
	defer s.healthJobsMu.Unlock()
	s.removeHealthCheckJobLocked(id)
}

func (s *ProxyCollectionService) removeHealthCheckJobLocked(id int) {
	s.mu.Lock()
	entryID, ok := s.entries[id]
	if ok {
		delete(s.entries, id)
	}
	s.mu.Unlock()
	if ok {
		s.cron.Remove(entryID)
	}
}

func (s *ProxyCollectionService) refreshHealthCheckJob(id int) {
	s.healthJobsMu.Lock()
	defer s.healthJobsMu.Unlock()

	s.removeHealthCheckJobLocked(id)
	collection, err := s.store.GetProxyCollection(id)
	if err == nil {
		s.scheduleHealthCheckJobLocked(collection)
	}
}

func (s *ProxyCollectionService) Test(id int) (*model.CollectionTestResponse, error) {
	s.mu.Lock()
	if s.runningTests[id] {
		s.mu.Unlock()
		return nil, fmt.Errorf("The strategy team is measuring speed.")
	}
	s.runningTests[id] = true
	s.mu.Unlock()
	defer func() {
		s.mu.Lock()
		delete(s.runningTests, id)
		s.mu.Unlock()
	}()

	collection, err := s.store.GetProxyCollectionWithNodes(id)
	if err != nil {
		return nil, err
	}
	nodes, err := s.collectionNodes(collection)
	if err != nil {
		return nil, err
	}
	if len(nodes) == 0 {
		return nil, fmt.Errorf("Policy group has no active nodes to measure speed")
	}
	settings, err := s.store.GetConnectivitySettings()
	if err != nil {
		return nil, fmt.Errorf("Failed to read connectivity speedset: %w", err)
	}

	logging.Info("proxy_collection.test", "Commencing strategic group health checkup =%d nodes=%d", id, len(nodes))
	testedAt := time.Now().UnixMilli()
	results, err := s.measureNodes(nodes, settings.TestURL)
	if err != nil {
		return nil, err
	}
	for _, result := range results {
		if err := s.store.UpdateNodeHealthCheck(result.UID, result.LatencyMS, result.Success, testedAt); err != nil {
			logging.Error("proxy_collection.test", "Failed to save health checkup uid =%s: %v", result.UID, err)
		}
	}

	sort.SliceStable(results, func(i, j int) bool {
		if results[i].Success != results[j].Success {
			return results[i].Success
		}
		return results[i].LatencyMS < results[j].LatencyMS
	})
	response := &model.CollectionTestResponse{CollectionID: id, Tested: len(results), Results: results}
	for _, result := range results {
		if result.Success {
			response.Available++
			if response.FastestUID == "" {
				response.FastestUID = result.UID
				response.FastestLatency = result.LatencyMS
			}
		} else if response.Error == "" {
			response.Error = result.Error
		}
	}
	if response.Available > 0 {
		response.Error = ""
	}
	if s.realtime != nil {
		s.realtime.Broadcast("collection.test", response)
	}
	logging.Info("proxy_collection.test", "Strategy group health check complete.%d tested=%d available=%d", id, response.Tested, response.Available)
	return response, nil
}

func (s *ProxyCollectionService) collectionNodes(collection *model.ProxyCollectionWithNodes) ([]model.Node, error) {
	seen := make(map[string]bool)
	nodes := make([]model.Node, 0)
	appendNodes := func(items []model.Node) {
		for _, node := range items {
			if node.Enabled && node.UID != "" && !seen[node.UID] {
				seen[node.UID] = true
				nodes = append(nodes, node)
			}
		}
	}
	if !isCollectionGroupSource(collection.SourceType) {
		items, err := s.store.ListNodesByUIDs(collection.NodeUIDs)
		if err != nil {
			return nil, err
		}
		appendNodes(items)
		return nodes, nil
	}
	for _, group := range collection.ReferencedGroups {
		var items []model.Node
		var err error
		if strings.TrimSpace(group.NodeUIDs) != "" && strings.TrimSpace(group.NodeUIDs) != "[]" {
			items, err = s.store.PreviewNodeGroupManualMatches(group.NodeUIDs)
		} else {
			items, err = s.store.PreviewNodeGroupMatches(group.FilterProtocols, group.FilterSubscriptions, group.FilterInclude, group.FilterExclude)
		}
		if err != nil {
			return nil, err
		}
		appendNodes(items)
	}
	return nodes, nil
}

// Stop scheduling as soon as the core invalidates the batch. Wait for
// in-flight probes to release their policy pins before accepting a retry.
func (s *ProxyCollectionService) measureNodes(nodes []model.Node, testURL string) ([]model.CollectionTestNodeResult, error) {
	ctx, cancel := context.WithCancelCause(context.Background())
	defer cancel(nil)
	results := make([]model.CollectionTestNodeResult, len(nodes))
	tags := buildNodeOutboundTags(nodes)
	jobs := make(chan int)
	var workers sync.WaitGroup
	for range min(len(nodes), 8) {
		workers.Add(1)
		go func() {
			defer workers.Done()
			for i := range jobs {
				if ctx.Err() != nil {
					return
				}
				uid := nodes[i].UID
				result, err := s.testNode(ctx, uid, tags[uid], testURL)
				if err != nil {
					cancel(err)
					return
				}
				results[i] = result
			}
		}()
	}
dispatch:
	for i := range nodes {
		select {
		case jobs <- i:
		case <-ctx.Done():
			break dispatch
		}
	}
	close(jobs)
	workers.Wait()
	if err := context.Cause(ctx); err != nil {
		return nil, err
	}
	return results, nil
}

func (s *ProxyCollectionService) testNode(ctx context.Context, uid, outboundTag, testURL string) (model.CollectionTestNodeResult, error) {
	if s.probeDelay == nil {
		return model.CollectionTestNodeResult{}, errCoreRuntimeUnavailable
	}
	delay, err := s.probeDelay(ctx, outboundTag, testURL, coreProbeTimeout)
	if err != nil {
		if errors.Is(err, ErrCoreNotReady) {
			return model.CollectionTestNodeResult{}, err
		}
		return model.CollectionTestNodeResult{UID: uid, Error: err.Error()}, nil
	}
	return model.CollectionTestNodeResult{UID: uid, Success: true, LatencyMS: delay}, nil
}
