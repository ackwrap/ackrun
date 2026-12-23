//go:build with_ai

package gateway

import (
	"fmt"
	"math"
	"slices"
	"sync"
	"sync/atomic"
	"time"

	"github.com/ackwrap/ackrun/internal/model"
)

type memberStat struct {
	hits           int64
	failed         int64
	latencySumMs   int64
	firstByteSumMs int64
	firstByteCount int64
	inFlight       int
}

type routeTelemetry struct {
	mu          sync.Mutex
	seq         atomic.Uint64
	inFlight    map[string]model.AIInFlightRequest
	memberStats map[string]*memberStat
	pausedSeats map[string]bool
	decisions   []model.AIRouteDecision
	onEvent     func(eventType string, data any)
}

func (s *Server) SetLiveEventHook(fn func(eventType string, data any)) {
	s.telemetry.mu.Lock()
	s.telemetry.onEvent = fn
	s.telemetry.mu.Unlock()
}

func (s *Server) emitLive(eventType string, data any) {
	s.telemetry.mu.Lock()
	fn := s.telemetry.onEvent
	s.telemetry.mu.Unlock()
	if fn != nil {
		fn(eventType, data)
	}
}

func (s *Server) SetSeatPaused(seatKey string, paused bool) {
	if seatKey == "" {
		return
	}
	s.telemetry.mu.Lock()
	if s.telemetry.pausedSeats == nil {
		s.telemetry.pausedSeats = make(map[string]bool)
	}
	if paused {
		s.telemetry.pausedSeats[seatKey] = true
	} else {
		delete(s.telemetry.pausedSeats, seatKey)
	}
	s.telemetry.mu.Unlock()
	s.emitLive("ai.route", map[string]any{"seat_key": seatKey, "paused": paused})
}

func (s *Server) isSeatPaused(seatKey string) bool {
	if seatKey == "" {
		return false
	}
	s.telemetry.mu.Lock()
	v := s.telemetry.pausedSeats[seatKey]
	s.telemetry.mu.Unlock()
	return v
}

func (s *Server) startInFlight(client, routeName string, e Entry, modelID string, attempt int) string {
	id := fmt.Sprintf("req-%d", s.telemetry.seq.Add(1))
	nowMs := s.currentTime().UnixMilli()
	seatKey := entryTargetSeatKey(e.Provider.ID, e.AccountID, modelID)
	req := model.AIInFlightRequest{
		ID:           id,
		Client:       client,
		Route:        routeName,
		ProviderID:   e.Provider.ID,
		ProviderName: e.Provider.Name,
		Model:        modelID,
		StartedAt:    nowMs,
		Attempt:      attempt,
	}
	s.telemetry.mu.Lock()
	if s.telemetry.inFlight == nil {
		s.telemetry.inFlight = make(map[string]model.AIInFlightRequest)
	}
	if s.telemetry.memberStats == nil {
		s.telemetry.memberStats = make(map[string]*memberStat)
	}
	s.telemetry.inFlight[id] = req
	st := s.telemetry.memberStats[seatKey]
	if st == nil {
		st = &memberStat{}
		s.telemetry.memberStats[seatKey] = st
	}
	st.inFlight++
	s.telemetry.mu.Unlock()
	s.emitLive("ai.inflight", map[string]any{"active": true, "id": id, "client": client, "provider": e.Provider.Name, "model": modelID})
	return id
}

func (s *Server) updateInFlight(id string, prevSeatKey string, e Entry, modelID string, attempt int) {
	if id == "" {
		return
	}
	nextSeatKey := entryTargetSeatKey(e.Provider.ID, e.AccountID, modelID)
	s.telemetry.mu.Lock()
	if req, ok := s.telemetry.inFlight[id]; ok {
		req.ProviderID = e.Provider.ID
		req.ProviderName = e.Provider.Name
		req.Model = modelID
		req.Attempt = attempt
		s.telemetry.inFlight[id] = req
	}
	if prevSeatKey != nextSeatKey {
		if prev := s.telemetry.memberStats[prevSeatKey]; prev != nil && prev.inFlight > 0 {
			prev.inFlight--
		}
		if s.telemetry.memberStats == nil {
			s.telemetry.memberStats = make(map[string]*memberStat)
		}
		next := s.telemetry.memberStats[nextSeatKey]
		if next == nil {
			next = &memberStat{}
			s.telemetry.memberStats[nextSeatKey] = next
		}
		next.inFlight++
	}
	s.telemetry.mu.Unlock()
}

func (s *Server) finishInFlight(id, seatKey string, status int, durationMs, firstByteMs int64, dec model.AIRouteDecision) {
	s.telemetry.mu.Lock()
	if id != "" {
		delete(s.telemetry.inFlight, id)
	}
	if seatKey != "" {
		if s.telemetry.memberStats == nil {
			s.telemetry.memberStats = make(map[string]*memberStat)
		}
		st := s.telemetry.memberStats[seatKey]
		if st == nil {
			st = &memberStat{}
			s.telemetry.memberStats[seatKey] = st
		}
		if st.inFlight > 0 {
			st.inFlight--
		}
		st.hits++
		if status >= 400 {
			st.failed++
		}
		if durationMs > 0 {
			st.latencySumMs += durationMs
		}
		if firstByteMs > 0 {
			st.firstByteSumMs += firstByteMs
			st.firstByteCount++
		}
	}
	if dec.SelectedProvider != "" || len(dec.Steps) > 0 {
		s.telemetry.decisions = append([]model.AIRouteDecision{dec}, s.telemetry.decisions...)
		if len(s.telemetry.decisions) > 24 {
			s.telemetry.decisions = s.telemetry.decisions[:24]
		}
	}
	s.telemetry.mu.Unlock()
	if id != "" {
		s.emitLive("ai.inflight", map[string]any{"active": false, "id": id, "status": status})
	}
}

func (s *Server) TelemetrySnapshot() *model.AIRouteTelemetry {
	now := s.currentTime()
	nowMs := now.UnixMilli()
	p := s.plan.Load()
	if p == nil {
		return nil
	}

	// Gather unique seats from default plan, condition plans, intent plans, and bound client plans.
	type seatEntry struct {
		entry     Entry
		routeName string
	}
	seenSeats := map[string]bool{}
	var allSeats []seatEntry
	addPlan := func(pl *Plan) {
		if pl == nil {
			return
		}
		for _, leaf := range pl.AllLeafEntries() {
			accts := leaf.ActiveAccounts(now)
			if len(accts) == 0 {
				accts = []Entry{leaf}
			}
			for _, e := range accts {
				k := entryTargetSeatKey(e.Provider.ID, e.AccountID, e.Model)
				if seenSeats[k] {
					continue
				}
				seenSeats[k] = true
				allSeats = append(allSeats, seatEntry{entry: e, routeName: pl.Name})
			}
		}
	}
	addPlan(p)
	if rules := s.conditionPlans.Load(); rules != nil {
		for _, item := range *rules {
			addPlan(item.plan)
		}
	}
	if cp := s.clientPlans.Load(); cp != nil {
		for _, pl := range *cp {
			addPlan(pl)
		}
	}
	_, intentTargets, _ := s.intentConfigSnapshot()
	for _, pl := range intentTargets {
		addPlan(pl)
	}

	s.telemetry.mu.Lock()
	inFlight := make([]model.AIInFlightRequest, 0, len(s.telemetry.inFlight))
	for _, r := range s.telemetry.inFlight {
		r.ElapsedMs = max(nowMs-r.StartedAt, 0)
		inFlight = append(inFlight, r)
	}
	slices.SortFunc(inFlight, func(a, b model.AIInFlightRequest) int {
		if a.StartedAt < b.StartedAt {
			return -1
		}
		if a.StartedAt > b.StartedAt {
			return 1
		}
		return 0
	})

	buildMember := func(e Entry, routeName string) model.AIMemberHealth {
		seatKey := entryTargetSeatKey(e.Provider.ID, e.AccountID, e.Model)
		legacyKey := entrySeatKey(e)
		st := s.telemetry.memberStats[seatKey]
		if st == nil && legacyKey != seatKey {
			st = s.telemetry.memberStats[legacyKey]
		}
		paused := s.telemetry.pausedSeats[seatKey] || s.telemetry.pausedSeats[legacyKey]
		exp := s.targetCooldownExpiry(e.Provider.ID, e.AccountID, e.Model)
		coolSec := 0
		if exp.After(now) {
			coolSec = int(math.Ceil(exp.Sub(now).Seconds()))
		}
		q := s.quotaOf(e, now)
		var qPct *float64
		if q.known {
			v := q.remainingPct
			qPct = &v
		}
		ctxWin := 0
		if _, spec, _ := resolveEntryModel(e, e.Model); spec != nil && spec.ContextWindow > 0 {
			ctxWin = spec.ContextWindow
		}
		m := model.AIMemberHealth{
			SeatKey:           seatKey,
			ProviderID:        e.Provider.ID,
			ProviderName:      e.Provider.Name,
			AccountID:         e.AccountID,
			AccountName:       e.AccountName,
			Model:             e.Model,
			RouteName:         routeName,
			RoutePath:         e.RoutePath,
			CooldownSec:       coolSec,
			Paused:            paused,
			QuotaRemainingPct: qPct,
			QuotaSummary:      q.summary,
			ContextWindow:     ctxWin,
		}
		if st != nil {
			m.InFlight = st.inFlight
			m.Hits = st.hits
			m.Failed = st.failed
			if st.hits > 0 {
				m.AvgLatencyMs = st.latencySumMs / st.hits
			}
			if st.firstByteCount > 0 {
				m.AvgFirstByteMs = st.firstByteSumMs / st.firstByteCount
			}
		}
		switch {
		case paused:
			m.State = "paused"
		case m.InFlight > 0:
			m.State = "responding"
		case coolSec > 0:
			m.State = "cooldown"
		case q.known && q.exhausted:
			m.State = "exhausted"
		default:
			m.State = "ready"
		}
		return m
	}

	members := make([]model.AIMemberHealth, 0, len(allSeats))
	for _, se := range allSeats {
		members = append(members, buildMember(se.entry, se.routeName))
	}

	var buildTree func(pl *Plan, depth int) model.AIRouteTopologyNode
	buildTree = func(pl *Plan, depth int) model.AIRouteTopologyNode {
		node := model.AIRouteTopologyNode{
			ID:       pl.ID,
			Kind:     "route",
			Name:     pl.Name,
			Strategy: pl.effectiveStrategy(),
		}
		if node.Name == "" {
			if leaf, ok := pl.FirstLeaf(); ok {
				node.Name = leaf.Provider.Name
			}
		}
		if depth > 8 {
			return node
		}
		for _, e := range pl.Entries {
			if e.SubPlan != nil {
				node.Children = append(node.Children, buildTree(e.SubPlan, depth+1))
				continue
			}
			accts := e.ActiveAccounts(now)
			if len(accts) == 0 {
				node.Children = append(node.Children, model.AIRouteTopologyNode{
					ID:         e.Provider.ID + "|" + e.Model,
					Kind:       "target",
					Name:       e.Provider.Name,
					ProviderID: e.Provider.ID,
					Model:      e.Model,
					State:      "unavailable",
				})
				continue
			}
			for _, ae := range accts {
				mh := buildMember(ae, pl.Name)
				node.Children = append(node.Children, model.AIRouteTopologyNode{
					ID:                mh.SeatKey,
					Kind:              "target",
					Name:              mh.ProviderName,
					ProviderID:        mh.ProviderID,
					AccountID:         mh.AccountID,
					AccountName:       mh.AccountName,
					Model:             mh.Model,
					SeatKey:           mh.SeatKey,
					State:             mh.State,
					CooldownSec:       mh.CooldownSec,
					Paused:            mh.Paused,
					InFlight:          mh.InFlight,
					Hits:              mh.Hits,
					QuotaRemainingPct: mh.QuotaRemainingPct,
					QuotaSummary:      mh.QuotaSummary,
					ContextWindow:     mh.ContextWindow,
				})
			}
		}
		return node
	}
	tree := []model.AIRouteTopologyNode{buildTree(p, 0)}

	decisions := make([]model.AIRouteDecision, len(s.telemetry.decisions))
	copy(decisions, s.telemetry.decisions)
	s.telemetry.mu.Unlock()

	return &model.AIRouteTelemetry{
		Strategy:  p.effectiveStrategy(),
		RouteName: p.Name,
		InFlight:  inFlight,
		Members:   members,
		Decisions: decisions,
		Tree:      tree,
		Privacy:   s.privacyStatsSnapshot(),
	}
}

// Keep time imported cleanly.
var _ = time.Second
