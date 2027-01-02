package service

import (
	"context"
	"crypto/sha256"
	"fmt"
	"net/url"
	"os"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/robfig/cron/v3"
)

// One queue per long-lived backend. Tasks own metadata only, never SRS bytes.
type geoRuleTasks struct {
	sync.Mutex
	entries map[string]*geoTask
	running bool
}
type geoTask struct {
	key, path, digest string
	state             model.GeoRuleSetStatus
	force             bool
	attempts          int
	retryAt           time.Time
}
type geoTransferKey struct{}
type geoTransfer struct {
	force, useProxy bool
	path            string
	warning         error
	report          func(int)
}

func geoTransferFor(ctx context.Context) *geoTransfer {
	transfer, _ := ctx.Value(geoTransferKey{}).(*geoTransfer)
	return transfer
}

func (svc *RouteRuleService) useGeoCache(ctx context.Context, tag string, modified time.Time) bool {
	if job := geoTransferFor(ctx); job != nil {
		return !job.force
	}
	// The embedded core also checks its remote references every 24h. For
	// managed tags only the configured schedule should force another fetch.
	q := &svc.geoTasks
	q.Lock()
	managed := q.running && q.entries[tag] != nil
	q.Unlock()
	return managed || time.Since(modified) < generatedGeoRuleSetUpdateInterval
}

func geoTaskKey(a model.GeoAsset) string {
	if a.Source == model.GeoSourceLoyalsoldier {
		return a.Source + "/" + geoAssetVersion(a)
	}
	return a.Source
}

// A changed binary must invalidate the embedded core's remote rule cache,
// including when only the category contents changed and the URL was stable.
func (svc *RouteRuleService) pinGeoRules(sets []map[string]any) {
	q := &svc.geoTasks
	q.Lock()
	defer q.Unlock()
	for _, set := range sets {
		raw, _ := set["url"].(string)
		if !strings.HasPrefix(raw, embeddedRuleSetBaseURL+generatedGeoContentPath) {
			continue
		}
		tag, _ := set["tag"].(string)
		task := q.entries[tag]
		if task == nil || task.digest == "" {
			continue
		}
		parsed, err := url.Parse(raw)
		if err != nil {
			continue
		}
		query := parsed.Query()
		key := model.GeoSourceSagerNet
		if query.Get("source") == model.GeoSourceLoyalsoldier {
			key = model.GeoSourceLoyalsoldier + "/" + query.Get("version")
		}
		if key != task.key {
			continue
		}
		query.Set("content", task.digest)
		parsed.RawQuery = query.Encode()
		set["url"] = parsed.String()
	}
}

func (svc *RouteRuleService) beginGeoJob() bool {
	svc.mu.Lock()
	defer svc.mu.Unlock()
	if svc.geoCtx.Err() != nil {
		return false
	}
	svc.geoJobs.Add(1)
	return true
}

func geoScheduleSpec(a model.GeoAsset) (string, bool) {
	spec, ok := syncScheduleSpec(a.SyncMode, a.SyncTime, a.SyncWeekday)
	if ok && len(a.SyncTime) == 8 && syncTimePattern.MatchString(a.SyncTime) {
		spec = a.SyncTime[6:] + spec[1:]
	}
	return spec, ok
}

func geoSchedule(a model.GeoAsset) cron.Schedule {
	spec, ok := geoScheduleSpec(a)
	if !ok {
		return nil
	}
	plan, _ := cron.NewParser(cron.Second | cron.Minute | cron.Hour | cron.Dom | cron.Month | cron.Dow).Parse(spec)
	return plan
}

func missedGeoUpdate(a model.GeoAsset, now time.Time, location *time.Location) bool {
	plan := geoSchedule(a)
	if !a.CatchUp || plan == nil {
		return false
	}
	// Do not run historical jobs for a new installation or a just-edited plan.
	since := max(a.CreatedAt, a.LastSyncAt, a.UpdatedAt)
	return since > 0 && !plan.Next(time.UnixMilli(since).In(location)).After(now)
}

func (svc *RouteRuleService) syncGeoAndRules(id int64, manual bool) {
	if !svc.beginGeoJob() {
		return
	}
	defer svc.geoJobs.Done()
	if !manual {
		asset, err := svc.store.GetGeoAsset(id)
		if err != nil || asset == nil || asset.SyncMode == "off" {
			return
		}
	}
	svc.runGeoAssetSync(id)
	if svc.geoCtx.Err() != nil {
		return
	}
	// Read the plan again: the user may have changed it during a long transfer.
	asset, err := svc.store.GetGeoAsset(id)
	if err != nil || asset == nil {
		return
	}
	if !manual && (asset.SyncMode == "off" || !asset.SyncRules) {
		svc.ScheduleGeoRules()
		return
	}
	// A database failure should not block independent binary sets.
	if err := svc.queueGeoRules(id, ""); err != nil {
		logging.Error("route_rule_geo.prefetch", "queue categories for %d: %v", id, err)
	}
}

func (svc *RouteRuleService) listGeoStatus() ([]model.GeoAsset, error) {
	assets, err := svc.store.ListGeoAssets()
	if err != nil {
		return nil, err
	}
	refs, err := svc.geoReferences(false)
	if err != nil {
		return nil, err
	}
	for i := range assets {
		a := &assets[i]
		if plan := geoSchedule(*a); plan != nil {
			a.NextSyncAt = plan.Next(time.Now().In(svc.cron.Location())).UnixMilli()
		}
		for tag, ref := range refs {
			if !strings.HasPrefix(tag, a.Type+"-") {
				continue
			}
			ref.Status = "queued"
			q := &svc.geoTasks
			q.Lock()
			if task := q.entries[tag]; task != nil && task.key == geoTaskKey(*a) && task.state.Status != "" {
				ref.Status, ref.Error, ref.Progress, ref.UpdatedAt = task.state.Status, task.state.Error, task.state.Progress, task.state.UpdatedAt
			}
			q.Unlock()
			a.RuleSets = append(a.RuleSets, ref)
		}
		sort.Slice(a.RuleSets, func(i, j int) bool { return a.RuleSets[i].Tag < a.RuleSets[j].Tag })
	}
	return assets, nil
}

func (svc *RouteRuleService) SyncGeoRule(id int64, tag string) (*model.ActionResponse, error) {
	if !isGeneratedGeoRuleSetTag(tag) {
		return nil, fmt.Errorf("invalid Geo rule set")
	}
	if err := svc.queueGeoRules(id, tag); err != nil {
		return nil, err
	}
	return &model.ActionResponse{Success: true, Message: "geo asset sync started"}, nil
}

// Resolve against the current enabled selection, never a caller-supplied URL.
func (svc *RouteRuleService) queueGeoRules(id int64, tag string) error {
	a, err := svc.store.GetGeoAsset(id)
	if err != nil {
		return err
	}
	if a == nil {
		return fmt.Errorf("geo asset not found")
	}
	refs, err := svc.geoReferences(false)
	if err != nil {
		return err
	}
	matched := false
	q := &svc.geoTasks
	q.Lock()
	if q.entries == nil {
		q.entries = make(map[string]*geoTask)
	}
	for name := range refs {
		if !strings.HasPrefix(name, a.Type+"-") || tag != "" && tag != name {
			continue
		}
		matched = true
		task := q.entries[name]
		if task == nil || task.key != geoTaskKey(*a) {
			task = &geoTask{key: geoTaskKey(*a)}
			q.entries[name] = task
		}
		if task.state.Status != "syncing" {
			task.force = true
			task.attempts = 0
			task.retryAt = time.Time{}
			task.state.Status = "queued"
			task.state.Error = ""
			task.state.Progress = -1
		}
	}
	q.Unlock()
	if !matched && tag != "" {
		return fmt.Errorf("Geo rule set is no longer referenced")
	}
	svc.ScheduleGeoRules()
	svc.notifyGeoRule(model.GeoRuleSetStatus{Tag: tag, Status: "queued"})
	return nil
}

func (svc *RouteRuleService) notifyGeoRule(state model.GeoRuleSetStatus) {
	if svc.realtime != nil {
		svc.realtime.Broadcast("geo.rules", state)
	}
}

func (svc *RouteRuleService) prefetchGeoRules() {
	defer svc.geoJobs.Done()
	q := &svc.geoTasks
	q.Lock()
	q.running = true
	if q.entries == nil {
		q.entries = make(map[string]*geoTask)
	}
	q.Unlock()
	var retry <-chan time.Time
	for {
		select {
		case <-svc.geoCtx.Done():
			return
		case <-svc.geoChanges:
		case <-retry:
		}
		retry = nil
		next, err := svc.prepareGeoRules()
		if err != nil {
			logging.Error("route_rule_geo.prefetch", "prepare rules: %v", err)
			next = time.Now().Add(time.Minute)
		}
		if !next.IsZero() {
			retry = time.After(time.Until(next))
		}
	}
}

func (svc *RouteRuleService) prepareGeoRules() (time.Time, error) {
	var next time.Time
	refs, err := svc.geoReferences(false)
	if err != nil {
		return next, err
	}
	assets, err := svc.store.ListGeoAssets()
	if err != nil {
		return next, err
	}
	q := &svc.geoTasks
	q.Lock()
	for tag := range q.entries {
		if _, ok := refs[tag]; !ok {
			delete(q.entries, tag)
		}
	}
	q.Unlock()
	tags := make([]string, 0, len(refs))
	for tag := range refs {
		tags = append(tags, tag)
	}
	sort.Strings(tags)
	changed := false
	for _, tag := range tags {
		if svc.geoCtx.Err() != nil || len(svc.geoChanges) > 0 {
			break
		}
		for _, a := range assets {
			if !strings.HasPrefix(tag, a.Type+"-") {
				continue
			}
			updated, retry := svc.prepareGeoRule(tag, a)
			changed = changed || updated
			if !retry.IsZero() && (next.IsZero() || retry.Before(next)) {
				next = retry
			}
		}
	}
	if changed && svc.reconciler != nil && svc.geoCtx.Err() == nil {
		svc.reconciler.Trigger("geo.rules")
	}
	return next, nil
}

func (svc *RouteRuleService) prepareGeoRule(tag string, a model.GeoAsset) (bool, time.Time) {
	q := &svc.geoTasks
	q.Lock()
	task := q.entries[tag]
	if task == nil || task.key != geoTaskKey(a) {
		task = &geoTask{key: geoTaskKey(a)}
		q.entries[tag] = task
	}
	if !task.force && task.state.Status == "stale" && (a.SyncMode == "off" || !a.SyncRules) {
		q.Unlock()
		return false, time.Time{}
	}
	if !task.force && time.Now().Before(task.retryAt) {
		next := task.retryAt
		q.Unlock()
		return false, next
	}
	if task.state.Status == "ready" && !task.force {
		if fi, e := os.Stat(task.path); e == nil && fi.ModTime().UnixMilli() == task.state.UpdatedAt {
			q.Unlock()
			return false, time.Time{}
		}
	}
	old := task.digest
	retrying := task.attempts > 0
	transfer := &geoTransfer{force: task.force || retrying, useProxy: a.UseProxy}
	task.force = false
	task.state = model.GeoRuleSetStatus{Tag: tag, Status: "syncing"}
	q.Unlock()
	last := -2
	transfer.report = func(percent int) {
		if percent >= 0 && last >= 0 && percent < last+5 && percent != 99 {
			return
		}
		last = percent
		q.Lock()
		task.state.Progress = percent
		state := task.state
		q.Unlock()
		svc.notifyGeoRule(state)
	}
	ctx := context.WithValue(svc.geoCtx, geoTransferKey{}, transfer)
	data, _, err := svc.GeneratedGeoRuleSetContentForSource(ctx, tag, a.Source, "", "binary")
	if svc.geoCtx.Err() != nil {
		return false, time.Time{}
	}
	status := model.GeoRuleSetStatus{Tag: tag, Status: "ready"}
	digest := ""
	if err == nil {
		digest = fmt.Sprintf("%x", sha256.Sum256(data))
		if info, e := os.Stat(transfer.path); e == nil {
			status.UpdatedAt = info.ModTime().UnixMilli()
		}
	}
	if err != nil || transfer.warning != nil {
		status.Status = "failed"
		if err == nil {
			status.Status = "stale"
			err = transfer.warning
		}
		status.Error = geoFailureReason(err)
		logging.Error("route_rule_geo.prefetch", "%s: %s (%s)", tag, status.Error, status.Status)
	}
	q.Lock()
	if q.entries[tag] != task {
		q.Unlock()
		return false, time.Time{}
	}
	task.path, task.digest, task.state = transfer.path, digest, status
	task.retryAt = time.Time{}
	if err == nil {
		task.attempts = 0
	} else {
		task.attempts++
		task.retryAt = time.Now().Add((30 * time.Second) << min(task.attempts-1, 6))
	}
	next := task.retryAt
	q.Unlock()
	if err == nil && last != -2 {
		logging.Info("route_rule_geo.prefetch", "%s ready", tag)
	}
	svc.notifyGeoRule(status)
	return digest != "" && digest != old && (transfer.force || last != -2), next
}

// Limit diagnostics to stable categories. Upstream errors can contain URLs.
func geoFailureReason(err error) string {
	message := strings.ToLower(err.Error())
	switch {
	case strings.Contains(message, "timeout"), strings.Contains(message, "deadline"):
		return "timeout"
	case strings.Contains(message, "http 404"), strings.Contains(message, "category is missing"):
		return "missing"
	case strings.Contains(message, "database is not ready"):
		return "database"
	case strings.Contains(message, "invalid"), strings.Contains(message, "empty"), strings.Contains(message, "verification"), strings.Contains(message, "parse"), strings.Contains(message, "compile"):
		return "invalid"
	case strings.Contains(message, "replace"), strings.Contains(message, "write"), strings.Contains(message, "writing"), strings.Contains(message, "disk"):
		return "storage"
	default:
		return "download"
	}
}
