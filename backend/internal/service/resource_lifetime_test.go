package service

import (
	"context"
	"fmt"
	"sync"
	"testing"
	"time"

	"github.com/ackwrap/ackrun/internal/model"
)

func TestRuleDeleteUnschedulesOnlyOwnedHealthJob(t *testing.T) {
	db := openTestStore(t)
	svc := newTestRouteRuleService(t, db)
	jobs := NewProxyCollectionService(db, nil)
	svc.proxyCollectionSvc = jobs
	create := func(index int) (int64, int) {
		c := &model.ProxyCollection{Type: "urltest", SourceType: "nodes", NodeUIDs: "[]", ReferencedGroupIDs: "[]", Enabled: true}
		rule, err := db.CreateRouteRuleWithCollection(&model.RouteRuleRequest{Name: fmt.Sprintf("Synthetic %d", index), Enabled: true, RuleType: "domain", Values: []string{fmt.Sprintf("case%d.invalid", index)}, Outbound: "proxy"}, c)
		if err != nil {
			t.Fatal(err)
		}
		jobs.refreshHealthCheckJob(c.ID)
		return rule.ID, c.ID
	}
	rule, removed := create(1)
	_, kept := create(2)
	before := jobs.entries[kept]
	if before == 0 || jobs.entries[removed] == 0 {
		t.Fatal("missing scheduled fixtures")
	}
	if _, err := svc.Delete(rule); err != nil {
		t.Fatal(err)
	}
	if len(jobs.entries) != 1 || jobs.entries[kept] != before {
		t.Fatal("wrong health jobs after deleting rule")
	}
}

func TestIdleGeoStateReleased(t *testing.T) {
	svc := newTestRouteRuleService(t, openTestStore(t))
	for i := range 100 {
		unlock := svc.lockGeneratedGeoRuleSet(fmt.Sprint(i))
		unlock()
	}
	if len(svc.cacheLocks) != 0 {
		t.Fatal("unused locks retained")
	}
	cache := new(geoDatabaseReadCache)
	key := geoReadCacheKey{path: "synthetic"}
	cache.put(key, nil, geoReadCacheValue{codes: []string{"fixture"}})
	cache.sweep.Stop()
	entry := cache.entries[key]
	entry.expires = time.Now().Add(-time.Minute)
	cache.entries[key] = entry
	cache.expire()
	if len(cache.entries) != 0 || cache.bytes != 0 || cache.sweep != nil {
		t.Fatal("inactive entries retained")
	}
}

func TestConcurrentSSHCommandOutput(t *testing.T) {
	output := new(sshSingboxCommandOutput)
	var writers sync.WaitGroup
	for range 2 {
		writers.Go(func() {
			for range 500 {
				_, _ = output.Write([]byte("test"))
			}
		})
	}
	snapshot, _ := output.result(context.Canceled)
	writers.Wait()
	data, err := output.result(nil)
	if err != nil || len(data) != 4000 || len(snapshot) > len(data) {
		t.Fatal("lost concurrent output")
	}
	_, _ = output.Write(make([]byte, sshSingboxMaximumOutput))
	data, err = output.result(nil)
	if err == nil || len(data) != sshSingboxMaximumOutput {
		t.Fatal("output not bounded")
	}
}

func TestStopTraceroutes(t *testing.T) {
	svc := NewNodeService(openTestStore(t))
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	svc.traces["synthetic"] = nodeTracerouteTask{cancel: cancel}
	svc.StopTraceroutes()
	if ctx.Err() == nil || !svc.tracesClosed {
		t.Fatal("trace work survived shutdown")
	}
}
