package service

import (
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/gofrs/uuid/v5"
	"github.com/sagernet/sing-box/common/trafficcontrol"
	C "github.com/sagernet/sing-box/constant"
	F "github.com/sagernet/sing/common/format"
	"github.com/sagernet/sing/common/observable"
)

const (
	trafficInsightsMaxBuckets      = 500
	trafficInsightsMaxExitsPerRow  = 16
	trafficInsightsSeenClosedLimit = 2048
	trafficInsightsDefaultLimit    = 100
	trafficInsightsMaxLimit        = 200
)

type embeddedTrafficInsightsProvider interface {
	trafficInsights(query model.TrafficInsightsQuery) model.TrafficInsightsResponse
	resetTrafficInsights() bool
}

var _ embeddedTrafficInsightsProvider = (*embeddedLibraryInstance)(nil)

func (svc *SingboxService) TrafficInsights(query model.TrafficInsightsQuery) model.TrafficInsightsResponse {
	normalized := normalizeTrafficInsightsQuery(query)
	svc.mu.Lock()
	run := svc.readyEmbeddedRunLocked()
	var provider embeddedTrafficInsightsProvider
	if !svc.closing.Load() && run != nil {
		provider, _ = run.instance.(embeddedTrafficInsightsProvider)
	}
	svc.mu.Unlock()
	if provider == nil {
		return model.TrafficInsightsResponse{
			CoreRunning: false,
			Dimension:   normalized.Dimension,
			Direction:   normalized.Direction,
			Rows:        []model.TrafficInsightsRow{},
		}
	}
	return provider.trafficInsights(normalized)
}

func (svc *SingboxService) ResetTrafficInsights() bool {
	svc.mu.Lock()
	run := svc.readyEmbeddedRunLocked()
	var provider embeddedTrafficInsightsProvider
	if !svc.closing.Load() && run != nil {
		provider, _ = run.instance.(embeddedTrafficInsightsProvider)
	}
	svc.mu.Unlock()
	if provider == nil {
		return false
	}
	return provider.resetTrafficInsights()
}

func (core *embeddedLibraryInstance) trafficInsights(query model.TrafficInsightsQuery) model.TrafficInsightsResponse {
	normalized := normalizeTrafficInsightsQuery(query)
	recorder := core.insightsRecorder.Load()
	if recorder == nil {
		return model.TrafficInsightsResponse{
			CoreRunning: true,
			Dimension:   normalized.Dimension,
			Direction:   normalized.Direction,
			Rows:        []model.TrafficInsightsRow{},
		}
	}
	return recorder.Query(normalized)
}

func (core *embeddedLibraryInstance) resetTrafficInsights() bool {
	if recorder := core.insightsRecorder.Load(); recorder != nil {
		recorder.Reset()
		return true
	}
	return false
}

type trafficConnectionRecord struct {
	ID            uuid.UUID
	Domain        string
	DestIP        string
	SourceIP      string
	Process       string
	Inbound       string
	Outbound      string
	OutboundType  string
	Direction     string
	Rule          string
	Chain         []string
	UploadBytes   int64
	DownloadBytes int64
	SeenAt        int64
	Active        bool
}

type trafficExitBucket struct {
	Outbound      string
	Direction     string
	UploadBytes   int64
	DownloadBytes int64
	Connections   int64
}

type trafficRowBucket struct {
	Key           string
	Label         string
	Dimension     string
	UploadBytes   int64
	DownloadBytes int64
	LastSeenAt    int64
	Exits         map[string]*trafficExitBucket
	Directions    map[string]*trafficDirectionBucket
}

// Keep totals and the latest matching sample even when the exit list is full.
type trafficDirectionBucket struct {
	UploadBytes, DownloadBytes     int64
	Connections, ActiveConnections int64
	Latest                         *trafficConnectionRecord
}

type trafficInsightsAggregator struct {
	maxBuckets int
	startedAt  int64
	evicted    bool
	summary    model.TrafficInsightsSummary
	buckets    map[string]map[string]*trafficRowBucket
}

func newTrafficInsightsAggregator(maxBuckets int, now time.Time) *trafficInsightsAggregator {
	if maxBuckets <= 0 {
		maxBuckets = trafficInsightsMaxBuckets
	}
	startedAt := now.UnixMilli()
	return &trafficInsightsAggregator{
		maxBuckets: maxBuckets,
		startedAt:  startedAt,
		summary: model.TrafficInsightsSummary{
			StartedAt: startedAt,
		},
		buckets: newTrafficDimensionBuckets(),
	}
}

func newTrafficDimensionBuckets() map[string]map[string]*trafficRowBucket {
	return map[string]map[string]*trafficRowBucket{
		model.TrafficDimensionDomain:   make(map[string]*trafficRowBucket),
		model.TrafficDimensionSource:   make(map[string]*trafficRowBucket),
		model.TrafficDimensionIP:       make(map[string]*trafficRowBucket),
		model.TrafficDimensionOutbound: make(map[string]*trafficRowBucket),
	}
}

func (agg *trafficInsightsAggregator) Reset(now time.Time) {
	startedAt := now.UnixMilli()
	agg.startedAt = startedAt
	agg.evicted = false
	agg.summary = model.TrafficInsightsSummary{StartedAt: startedAt}
	agg.buckets = newTrafficDimensionBuckets()
}

func (agg *trafficInsightsAggregator) Record(rec trafficConnectionRecord) {
	agg.addToSummary(&agg.summary, rec)
	agg.addToDimension(agg.buckets[model.TrafficDimensionDomain], model.TrafficDimensionDomain, rec, true)
	agg.addToDimension(agg.buckets[model.TrafficDimensionSource], model.TrafficDimensionSource, rec, true)
	agg.addToDimension(agg.buckets[model.TrafficDimensionIP], model.TrafficDimensionIP, rec, true)
	agg.addToDimension(agg.buckets[model.TrafficDimensionOutbound], model.TrafficDimensionOutbound, rec, true)
}

func (agg *trafficInsightsAggregator) addToSummary(summary *model.TrafficInsightsSummary, rec trafficConnectionRecord) {
	summary.TotalUploadBytes += rec.UploadBytes
	summary.TotalDownloadBytes += rec.DownloadBytes
	summary.TotalConnections++
	if rec.Active {
		summary.ActiveConnections++
	}
	totalBytes := rec.UploadBytes + rec.DownloadBytes
	switch rec.Direction {
	case model.TrafficDirectionBlock:
		summary.BlockedConnections++
	case model.TrafficDirectionDirect:
		summary.DirectBytes += totalBytes
	default:
		summary.ProxyBytes += totalBytes
	}
}

func (agg *trafficInsightsAggregator) addToDimension(dimMap map[string]*trafficRowBucket, dimension string, rec trafficConnectionRecord, enforceCap bool) {
	key, label := trafficDimensionKey(dimension, rec)
	if key == "" {
		return
	}
	bucket, exists := dimMap[key]
	if !exists {
		if enforceCap && len(dimMap) >= agg.maxBuckets {
			evictTrafficBucket(dimMap)
			agg.evicted = true
		}
		bucket = &trafficRowBucket{
			Key:        key,
			Label:      label,
			Dimension:  dimension,
			Exits:      make(map[string]*trafficExitBucket),
			Directions: make(map[string]*trafficDirectionBucket),
		}
		dimMap[key] = bucket
	}
	mergeTrafficRecord(bucket, rec)
}

func mergeTrafficRecord(bucket *trafficRowBucket, rec trafficConnectionRecord) {
	bucket.UploadBytes += rec.UploadBytes
	bucket.DownloadBytes += rec.DownloadBytes
	stats := bucket.Directions[rec.Direction]
	if stats == nil {
		stats = &trafficDirectionBucket{}
		bucket.Directions[rec.Direction] = stats
	}
	stats.UploadBytes += rec.UploadBytes
	stats.DownloadBytes += rec.DownloadBytes
	stats.Connections++
	if rec.Active {
		stats.ActiveConnections++
	}
	if stats.Latest == nil || rec.SeenAt >= stats.Latest.SeenAt {
		stats.Latest = &rec
	}
	if rec.SeenAt > bucket.LastSeenAt {
		bucket.LastSeenAt = rec.SeenAt
	}

	exitKey := rec.Direction + "\x00" + rec.Outbound
	exitBucket, ok := bucket.Exits[exitKey]
	if !ok {
		if len(bucket.Exits) < trafficInsightsMaxExitsPerRow {
			exitBucket = &trafficExitBucket{
				Outbound:  rec.Outbound,
				Direction: rec.Direction,
			}
			bucket.Exits[exitKey] = exitBucket
		}
	}
	if exitBucket != nil {
		exitBucket.UploadBytes += rec.UploadBytes
		exitBucket.DownloadBytes += rec.DownloadBytes
		exitBucket.Connections++
	}

}

func evictTrafficBucket(dimMap map[string]*trafficRowBucket) {
	var victimKey string
	var victim *trafficRowBucket
	for key, candidate := range dimMap {
		if victim == nil || isTrafficEvictionCandidate(candidate, victim) {
			victimKey = key
			victim = candidate
		}
	}
	if victimKey != "" {
		delete(dimMap, victimKey)
	}
}

func isTrafficEvictionCandidate(a, b *trafficRowBucket) bool {
	if a.LastSeenAt != b.LastSeenAt {
		return a.LastSeenAt < b.LastSeenAt
	}
	aBytes := a.UploadBytes + a.DownloadBytes
	bBytes := b.UploadBytes + b.DownloadBytes
	if aBytes != bBytes {
		return aBytes < bBytes
	}
	return a.Key < b.Key
}

func (agg *trafficInsightsAggregator) Query(query model.TrafficInsightsQuery, active []trafficConnectionRecord) model.TrafficInsightsResponse {
	normalized := normalizeTrafficInsightsQuery(query)
	summary := agg.summary
	summary.Evicted = agg.evicted

	baseMap := agg.buckets[normalized.Dimension]
	merged := make(map[string]*trafficRowBucket, len(baseMap)+len(active))
	for key, bucket := range baseMap {
		merged[key] = cloneTrafficBucket(bucket)
	}

	for _, rec := range active {
		rec.Active = true
		agg.addToSummary(&summary, rec)
		agg.addToDimension(merged, normalized.Dimension, rec, false)
	}

	search := strings.ToLower(strings.TrimSpace(normalized.Search))
	rows := make([]model.TrafficInsightsRow, 0, len(merged))
	for _, bucket := range merged {
		row, ok := buildTrafficInsightsRow(bucket, normalized.Direction, search)
		if !ok {
			continue
		}
		rows = append(rows, row)
	}

	sort.Slice(rows, func(i, j int) bool {
		iBytes := rows[i].UploadBytes + rows[i].DownloadBytes
		jBytes := rows[j].UploadBytes + rows[j].DownloadBytes
		if iBytes != jBytes {
			return iBytes > jBytes
		}
		if rows[i].Connections != rows[j].Connections {
			return rows[i].Connections > rows[j].Connections
		}
		if rows[i].LastSeenAt != rows[j].LastSeenAt {
			return rows[i].LastSeenAt > rows[j].LastSeenAt
		}
		return rows[i].Key < rows[j].Key
	})

	if len(rows) > normalized.Limit {
		rows = rows[:normalized.Limit]
	}

	return model.TrafficInsightsResponse{
		CoreRunning: true,
		Dimension:   normalized.Dimension,
		Direction:   normalized.Direction,
		Summary:     summary,
		Rows:        rows,
	}
}

func cloneTrafficBucket(src *trafficRowBucket) *trafficRowBucket {
	cloned := &trafficRowBucket{
		Key:           src.Key,
		Label:         src.Label,
		Dimension:     src.Dimension,
		UploadBytes:   src.UploadBytes,
		DownloadBytes: src.DownloadBytes,
		LastSeenAt:    src.LastSeenAt,
		Exits:         make(map[string]*trafficExitBucket, len(src.Exits)),
		Directions:    make(map[string]*trafficDirectionBucket, len(src.Directions)),
	}
	for k, exit := range src.Exits {
		exitCopy := *exit
		cloned.Exits[k] = &exitCopy
	}
	for direction, stats := range src.Directions {
		statsCopy := *stats
		cloned.Directions[direction] = &statsCopy
	}
	return cloned
}

func buildTrafficInsightsRow(bucket *trafficRowBucket, directionFilter, search string) (model.TrafficInsightsRow, bool) {
	exits := make([]model.TrafficInsightsExit, 0, len(bucket.Exits))
	row := model.TrafficInsightsRow{Key: bucket.Key, Label: bucket.Label, Dimension: bucket.Dimension}
	var latest *trafficConnectionRecord
	for direction, stats := range bucket.Directions {
		if directionFilter != model.TrafficDirectionAll && direction != directionFilter {
			continue
		}
		row.UploadBytes += stats.UploadBytes
		row.DownloadBytes += stats.DownloadBytes
		row.Connections += stats.Connections
		row.ActiveConnections += stats.ActiveConnections
		if direction == model.TrafficDirectionBlock {
			row.BlockedCount = stats.Connections
		}
		if latest == nil || stats.Latest.SeenAt > latest.SeenAt ||
			stats.Latest.SeenAt == latest.SeenAt && direction < latest.Direction {
			latest = stats.Latest
		}
	}
	if latest == nil {
		return model.TrafficInsightsRow{}, false
	}
	row.LastSeenAt = latest.SeenAt
	row.LatestMatch = &model.TrafficInsightsMatch{
		Rule: latest.Rule, Outbound: latest.Outbound, Direction: latest.Direction,
		Chain: append([]string(nil), latest.Chain...), At: latest.SeenAt,
	}
	row.SampleDomain, row.SampleIP = latest.Domain, latest.DestIP
	row.SampleProcess, row.SampleSourceIP = latest.Process, latest.SourceIP
	for _, exit := range bucket.Exits {
		if directionFilter != model.TrafficDirectionAll && exit.Direction != directionFilter {
			continue
		}
		exits = append(exits, model.TrafficInsightsExit{
			Outbound:      exit.Outbound,
			Direction:     exit.Direction,
			UploadBytes:   exit.UploadBytes,
			DownloadBytes: exit.DownloadBytes,
			Connections:   exit.Connections,
		})
	}

	sort.Slice(exits, func(i, j int) bool {
		iBytes := exits[i].UploadBytes + exits[i].DownloadBytes
		jBytes := exits[j].UploadBytes + exits[j].DownloadBytes
		if iBytes != jBytes {
			return iBytes > jBytes
		}
		if exits[i].Connections != exits[j].Connections {
			return exits[i].Connections > exits[j].Connections
		}
		return exits[i].Outbound < exits[j].Outbound
	})

	row.Exits = exits

	if search != "" && !trafficRowMatchesSearch(row, search) {
		return model.TrafficInsightsRow{}, false
	}
	return row, true
}

func trafficRowMatchesSearch(row model.TrafficInsightsRow, search string) bool {
	if strings.Contains(strings.ToLower(row.Label), search) ||
		strings.Contains(strings.ToLower(row.Key), search) ||
		strings.Contains(strings.ToLower(row.SampleDomain), search) ||
		strings.Contains(strings.ToLower(row.SampleIP), search) ||
		strings.Contains(strings.ToLower(row.SampleProcess), search) ||
		strings.Contains(strings.ToLower(row.SampleSourceIP), search) {
		return true
	}
	if row.LatestMatch != nil {
		if strings.Contains(strings.ToLower(row.LatestMatch.Rule), search) ||
			strings.Contains(strings.ToLower(row.LatestMatch.Outbound), search) {
			return true
		}
	}
	for _, exit := range row.Exits {
		if strings.Contains(strings.ToLower(exit.Outbound), search) {
			return true
		}
	}
	return false
}

func normalizeTrafficInsightsQuery(query model.TrafficInsightsQuery) model.TrafficInsightsQuery {
	switch strings.ToLower(strings.TrimSpace(query.Dimension)) {
	case model.TrafficDimensionSource:
		query.Dimension = model.TrafficDimensionSource
	case model.TrafficDimensionIP:
		query.Dimension = model.TrafficDimensionIP
	case model.TrafficDimensionOutbound:
		query.Dimension = model.TrafficDimensionOutbound
	default:
		query.Dimension = model.TrafficDimensionDomain
	}

	switch strings.ToLower(strings.TrimSpace(query.Direction)) {
	case model.TrafficDirectionProxy:
		query.Direction = model.TrafficDirectionProxy
	case model.TrafficDirectionDirect:
		query.Direction = model.TrafficDirectionDirect
	case model.TrafficDirectionBlock:
		query.Direction = model.TrafficDirectionBlock
	default:
		query.Direction = model.TrafficDirectionAll
	}

	query.Search = strings.TrimSpace(query.Search)
	if query.Limit <= 0 {
		query.Limit = trafficInsightsDefaultLimit
	} else if query.Limit > trafficInsightsMaxLimit {
		query.Limit = trafficInsightsMaxLimit
	}
	return query
}

func trafficDimensionKey(dimension string, rec trafficConnectionRecord) (string, string) {
	switch dimension {
	case model.TrafficDimensionDomain:
		if rec.Domain != "" {
			return rec.Domain, rec.Domain
		}
		if rec.DestIP != "" {
			return rec.DestIP, rec.DestIP
		}
		return "", ""
	case model.TrafficDimensionSource:
		if rec.Process != "" {
			return "proc:" + strings.ToLower(rec.Process), rec.Process
		}
		if rec.SourceIP != "" {
			return "ip:" + rec.SourceIP, rec.SourceIP
		}
		if rec.Inbound != "" {
			return "in:" + rec.Inbound, rec.Inbound
		}
		return "", ""
	case model.TrafficDimensionIP:
		if rec.DestIP != "" {
			return rec.DestIP, rec.DestIP
		}
		return "", ""
	case model.TrafficDimensionOutbound:
		if rec.Outbound != "" {
			return rec.Outbound, rec.Outbound
		}
		return "", ""
	default:
		return "", ""
	}
}

func classifyTrafficDirection(outbound, outboundType, ruleText string) string {
	switch strings.ToLower(strings.TrimSpace(outboundType)) {
	case C.TypeBlock, "reject":
		return model.TrafficDirectionBlock
	case C.TypeDirect:
		return model.TrafficDirectionDirect
	case "":
		// Fall back to legacy tags only when there is no resolved type.
	default:
		return model.TrafficDirectionProxy
	}
	switch strings.ToLower(strings.TrimSpace(outbound)) {
	case "block", "reject":
		return model.TrafficDirectionBlock
	case "direct", "bypass", SystemGlobalDirectRouteRuleName:
		return model.TrafficDirectionDirect
	}
	if strings.Contains(strings.ToLower(ruleText), "=> reject") {
		return model.TrafficDirectionBlock
	}
	return model.TrafficDirectionProxy
}

func extractTrafficRecord(meta *trafficcontrol.TrackerMetadata, active bool) (trafficConnectionRecord, bool) {
	if meta == nil || meta.OutboundType == C.TypeDNS {
		return trafficConnectionRecord{}, false
	}

	domain := strings.TrimSpace(meta.Metadata.Domain)
	if domain == "" {
		domain = strings.TrimSpace(meta.Metadata.Destination.Fqdn)
	}
	domain = strings.TrimSuffix(strings.ToLower(domain), ".")

	var destIP string
	if meta.Metadata.Destination.Addr.IsValid() {
		destIP = meta.Metadata.Destination.Addr.Unmap().String()
	}

	var sourceIP string
	if meta.Metadata.Source.Addr.IsValid() {
		sourceIP = meta.Metadata.Source.Addr.Unmap().String()
	}

	var process string
	if meta.Metadata.ProcessInfo != nil {
		if rawPath := strings.TrimSpace(meta.Metadata.ProcessInfo.ProcessPath); rawPath != "" {
			process = cleanProcessName(rawPath)
		} else if len(meta.Metadata.ProcessInfo.AndroidPackageNames) > 0 {
			process = strings.TrimSpace(meta.Metadata.ProcessInfo.AndroidPackageNames[0])
		}
	}

	var inbound string
	if meta.Metadata.Inbound != "" {
		inbound = meta.Metadata.Inbound
	} else {
		inbound = meta.Metadata.InboundType
	}

	ruleText := "final"
	if meta.Rule != nil {
		ruleText = F.ToString(meta.Rule, " => ", meta.Rule.Action())
	}

	outbound := strings.TrimSpace(meta.Outbound)
	if outbound == "" && len(meta.Chain) > 0 {
		outbound = strings.TrimSpace(meta.Chain[0])
	}
	if outbound == "" {
		outbound = strings.TrimSpace(meta.OutboundType)
	}

	var uploadBytes, downloadBytes int64
	if meta.Upload != nil {
		uploadBytes = meta.Upload.Load()
	}
	if meta.Download != nil {
		downloadBytes = meta.Download.Load()
	}

	// The manager writes ClosedAt on leave. Only read it on closed copies.
	seenAt := meta.CreatedAt
	if !active && !meta.ClosedAt.IsZero() {
		seenAt = meta.ClosedAt
	}
	if seenAt.IsZero() {
		seenAt = time.Now()
	}

	var chainCopy []string
	if len(meta.Chain) > 0 {
		chainCopy = append([]string(nil), meta.Chain...)
	}

	return trafficConnectionRecord{
		ID:            meta.ID,
		Domain:        domain,
		DestIP:        destIP,
		SourceIP:      sourceIP,
		Process:       process,
		Inbound:       inbound,
		Outbound:      outbound,
		OutboundType:  meta.OutboundType,
		Direction:     classifyTrafficDirection(outbound, meta.OutboundType, ruleText),
		Rule:          ruleText,
		Chain:         chainCopy,
		UploadBytes:   uploadBytes,
		DownloadBytes: downloadBytes,
		SeenAt:        seenAt.UnixMilli(),
		Active:        active,
	}, true
}

func cleanProcessName(rawPath string) string {
	normalized := strings.ReplaceAll(strings.TrimSpace(rawPath), "\\", "/")
	base := filepath.Base(normalized)
	if base == "." || base == "/" {
		return strings.TrimSpace(rawPath)
	}
	return base
}

type trafficInsightsRecorder struct {
	manager *trafficcontrol.Manager

	mu         sync.Mutex
	agg        *trafficInsightsAggregator
	resetAt    time.Time
	baseline   map[uuid.UUID]trafficBaseline
	seenClosed map[uuid.UUID]struct{}
	seenOrder  []uuid.UUID
	seenNext   int

	sub    observable.Subscription[trafficcontrol.ConnectionEvent]
	stopCh chan struct{}
	doneCh chan struct{}
	once   sync.Once
}

type trafficBaseline struct{ upload, download int64 }

func newTrafficInsightsRecorder(manager *trafficcontrol.Manager) *trafficInsightsRecorder {
	now := time.Now()
	return &trafficInsightsRecorder{
		manager:    manager,
		agg:        newTrafficInsightsAggregator(trafficInsightsMaxBuckets, now),
		resetAt:    now,
		seenClosed: make(map[uuid.UUID]struct{}),
		stopCh:     make(chan struct{}),
		doneCh:     make(chan struct{}),
	}
}

func (r *trafficInsightsRecorder) Start() error {
	sub, done, err := r.manager.SubscribeEvents()
	if err != nil {
		return err
	}
	r.sub = sub
	go r.run(sub, done)
	return nil
}

func (r *trafficInsightsRecorder) run(sub observable.Subscription[trafficcontrol.ConnectionEvent], done <-chan struct{}) {
	defer close(r.doneCh)
	var backlog bool
	var drained int
	for {
		select {
		case <-r.stopCh:
			return
		case <-done:
			return
		case event, ok := <-sub:
			if !ok {
				return
			}
			// The observer drops events when its bounded buffer is full.
			// Reconcile each burst against the manager's recent history before
			// it rolls over, even if the dashboard is not being queried.
			if cap(sub) > 0 && len(sub)+1 >= cap(sub) {
				backlog = true
			}
			reconcile := false
			if backlog {
				drained++
				reconcile = len(sub) == 0 || drained >= cap(sub)
			}
			closed := event.Type == trafficcontrol.ConnectionEventClosed && event.Metadata != nil
			if !closed && !reconcile {
				continue
			}
			r.mu.Lock()
			if closed {
				r.recordClosedLocked(event.Metadata)
			}
			if reconcile {
				r.reconcileClosedLocked()
				backlog, drained = false, 0
			}
			r.mu.Unlock()
		}
	}
}

func (r *trafficInsightsRecorder) Close() {
	r.once.Do(func() {
		close(r.stopCh)
		if r.sub != nil && r.manager != nil {
			r.manager.UnSubscribeEvents(r.sub)
			<-r.doneCh
		}
	})
}

func (r *trafficInsightsRecorder) Reset() {
	r.mu.Lock()
	defer r.mu.Unlock()
	var active []*trafficcontrol.TrackerMetadata
	if r.manager != nil {
		// Snapshot active connections before recording resetAt so any
		// connection entering leave() concurrently is either captured in
		// baseline or carries ClosedAt <= resetAt.
		active = r.manager.Connections()
	}
	now := time.Now()
	r.resetAt = now
	r.agg.Reset(now)
	r.seenClosed = make(map[uuid.UUID]struct{})
	r.seenOrder = nil
	r.seenNext = 0
	r.baseline = make(map[uuid.UUID]trafficBaseline, len(active))
	for _, meta := range active {
		if meta != nil && meta.Upload != nil && meta.Download != nil {
			r.baseline[meta.ID] = trafficBaseline{meta.Upload.Load(), meta.Download.Load()}
		}
	}
	logging.Info("traffic_insights.reset", "cleared in-memory traffic insights")
}

func (r *trafficInsightsRecorder) reconcileClosedLocked() {
	if r.manager != nil {
		for _, meta := range r.manager.ClosedConnections() {
			r.recordClosedLocked(meta)
		}
	}
}

func (r *trafficInsightsRecorder) Query(query model.TrafficInsightsQuery) model.TrafficInsightsResponse {
	r.mu.Lock()
	defer r.mu.Unlock()
	var activeSnapshot []*trafficcontrol.TrackerMetadata
	if r.manager != nil {
		activeSnapshot = r.manager.Connections()
	}
	r.reconcileClosedLocked()

	activeRecords := make([]trafficConnectionRecord, 0, len(activeSnapshot))
	for _, meta := range activeSnapshot {
		if meta == nil {
			continue
		}
		if _, alreadyClosed := r.seenClosed[meta.ID]; alreadyClosed {
			continue
		}
		rec, ok := r.recordSinceReset(meta, true)
		if ok {
			activeRecords = append(activeRecords, rec)
		}
	}

	return r.agg.Query(query, activeRecords)
}

func (r *trafficInsightsRecorder) recordSinceReset(meta *trafficcontrol.TrackerMetadata, active bool) (trafficConnectionRecord, bool) {
	rec, ok := extractTrafficRecord(meta, active)
	base, existed := r.baseline[meta.ID]
	if !ok || !existed {
		return rec, ok
	}
	rec.UploadBytes = max(0, rec.UploadBytes-base.upload)
	rec.DownloadBytes = max(0, rec.DownloadBytes-base.download)
	rec.SeenAt = max(rec.SeenAt, r.resetAt.UnixMilli())
	return rec, rec.UploadBytes != 0 || rec.DownloadBytes != 0
}

func (r *trafficInsightsRecorder) recordClosedLocked(meta *trafficcontrol.TrackerMetadata) {
	if meta == nil {
		return
	}
	if _, seen := r.seenClosed[meta.ID]; seen {
		return
	}
	// A baselined connection can close within the same clock tick as Reset.
	// Its counters, unlike the timestamp, can prove a post-reset delta.
	_, baselined := r.baseline[meta.ID]
	if !meta.ClosedAt.IsZero() && (meta.ClosedAt.Before(r.resetAt) || (meta.ClosedAt.Equal(r.resetAt) && !baselined)) {
		delete(r.baseline, meta.ID)
		r.markSeenLocked(meta.ID)
		return
	}
	rec, ok := r.recordSinceReset(meta, false)
	delete(r.baseline, meta.ID)
	r.markSeenLocked(meta.ID)
	if !ok {
		return
	}
	r.agg.Record(rec)
}

func (r *trafficInsightsRecorder) markSeenLocked(id uuid.UUID) {
	if _, exists := r.seenClosed[id]; exists {
		return
	}
	if len(r.seenOrder) == trafficInsightsSeenClosedLimit {
		delete(r.seenClosed, r.seenOrder[r.seenNext])
		r.seenOrder[r.seenNext] = id
		r.seenNext = (r.seenNext + 1) % trafficInsightsSeenClosedLimit
	} else {
		r.seenOrder = append(r.seenOrder, id)
	}
	r.seenClosed[id] = struct{}{}
}
