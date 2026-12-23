//go:build with_ai

package gateway

// Routing strategies (smooth weighted round-robin, fastest TTFT/TPS with
// unmeasured probing, cheapest cost ordering, and session stickiness)
// adapted from yetone/magpie:
//   - internal/routes/round.go
//   - internal/routes/fastest.go
//   - internal/routes/strategies.go
//   - internal/gateway/affinity.go (concept)
// at commit f1ba51c1bd1151756d1f9b7c79ba2ed0ed2c4335 (MIT, see AI-Gateway-LICENSE.txt).

import (
	"cmp"
	"maps"
	"math"
	"sort"
	"sync"
	"time"
)

const (
	// routeRefTokens is the reply length (in tokens) used by the fastest
	// strategy to combine TTFT and TPS into a single completion estimate.
	routeRefTokens = 200.0
	// routeProbeEvery gives 1 in N requests to an unmeasured seat so newly
	// added or recovered members are not starved.
	routeProbeEvery = 5
	// routeFastAlike groups seats within 10% of the band's fastest estimate.
	routeFastAlike = 1.1
	// routeStickyTTL bounds how long a session key sticks to one member.
	routeStickyTTL = 15 * time.Minute
)

type routeSeat struct {
	key             string
	weight          int
	resting         bool
	expiry          time.Time
	ttftMs          float64
	tps             float64
	priced          bool
	cost            float64
	cacheCost       float64
	quotaKnown      bool
	quotaRemaining  float64
	quotaExhausted  bool
	contextWindow   int
	contextFits     bool
	contextTooSmall bool
}

type routeSpeed struct {
	ttftMs float64
	tps    float64
	at     time.Time
}

type weightedRound struct {
	cur   map[string]int
	total int
	last  string
}

type fastProbe struct {
	n     int
	turns int
}

type stickyBinding struct {
	seatKey string
	expires time.Time
}

type routeState struct {
	mu     sync.Mutex
	turns  map[string]uint64
	rounds map[string]*weightedRound
	probes map[string]fastProbe
	speeds map[string]routeSpeed
	sticky map[string]stickyBinding
}

// Simulation must use the current scheduling position without advancing it.
func (rs *routeState) preview() *routeState {
	rs.mu.Lock()
	defer rs.mu.Unlock()
	out := &routeState{
		turns: maps.Clone(rs.turns), rounds: make(map[string]*weightedRound, len(rs.rounds)),
		probes: maps.Clone(rs.probes), sticky: maps.Clone(rs.sticky),
	}
	for id, round := range rs.rounds {
		copyRound := *round
		copyRound.cur = maps.Clone(round.cur)
		out.rounds[id] = &copyRound
	}
	return out
}

func (rs *routeState) nextTurn(pool string, size int) int {
	rs.mu.Lock()
	defer rs.mu.Unlock()
	if rs.turns == nil {
		rs.turns = make(map[string]uint64)
	}
	pos := rs.turns[pool]
	rs.turns[pool]++
	return int(pos % uint64(size))
}

func (rs *routeState) recordSpeed(seatKey string, ttftMs, tps float64, now time.Time) {
	if seatKey == "" || ttftMs <= 0 {
		return
	}
	rs.mu.Lock()
	defer rs.mu.Unlock()
	if rs.speeds == nil {
		rs.speeds = make(map[string]routeSpeed)
	}
	prev, ok := rs.speeds[seatKey]
	if !ok || now.Sub(prev.at) > time.Hour {
		rs.speeds[seatKey] = routeSpeed{ttftMs: ttftMs, tps: tps, at: now}
		return
	}
	// Exponential moving average with half-life decay over recent observations.
	const alpha = 0.35
	nextTTFT := prev.ttftMs*(1-alpha) + ttftMs*alpha
	nextTPS := prev.tps
	if tps > 0 {
		if prev.tps <= 0 {
			nextTPS = tps
		} else {
			nextTPS = prev.tps*(1-alpha) + tps*alpha
		}
	}
	rs.speeds[seatKey] = routeSpeed{ttftMs: nextTTFT, tps: nextTPS, at: now}
}

func (rs *routeState) speedOf(seatKey string, now time.Time) (ttftMs, tps float64) {
	rs.mu.Lock()
	defer rs.mu.Unlock()
	sp, ok := rs.speeds[seatKey]
	if !ok || now.Sub(sp.at) > time.Hour {
		return 0, 0
	}
	return sp.ttftMs, sp.tps
}

// smoothWeightedPick implements NGINX-style smooth weighted round-robin
// ported directly from yetone/magpie internal/routes/round.go.
func (rs *routeState) smoothWeightedPick(pool string, seats []routeSeat) int {
	rs.mu.Lock()
	defer rs.mu.Unlock()
	if rs.rounds == nil {
		rs.rounds = make(map[string]*weightedRound)
	}
	r := rs.rounds[pool]
	if r == nil {
		r = &weightedRound{cur: make(map[string]int)}
		rs.rounds[pool] = r
	}
	on := make(map[string]bool, len(seats))
	for _, s := range seats {
		on[s.key] = true
	}
	for k := range r.cur {
		if !on[k] {
			delete(r.cur, k)
		}
	}
	best, total := -1, 0
	for i, s := range seats {
		if s.resting {
			continue
		}
		w := max(s.weight, 1)
		r.cur[s.key] += w
		total += w
		if best < 0 || r.cur[s.key] > r.cur[seats[best].key] {
			best = i
		}
	}
	if best < 0 {
		return -1
	}
	r.cur[seats[best].key] -= total
	r.total, r.last = total, seats[best].key
	return best
}

// moveWeightedRound credits the last pick to kept when sticky affinity
// overrides the weighted choice (adapted from upstream routes.MoveRound).
func (rs *routeState) moveWeightedRound(pool, picked, kept string) {
	rs.mu.Lock()
	defer rs.mu.Unlock()
	r := rs.rounds[pool]
	if r == nil || r.last != picked {
		return
	}
	if _, ok := r.cur[kept]; !ok {
		return
	}
	r.cur[picked] += r.total
	r.cur[kept] -= r.total
	r.last = kept
}

// orderFastest orders seats by estimated completion time for RefTokens using
// TTFT and TPS, with 10% bands and ProbeEvery unmeasured probing (ported from
// yetone/magpie internal/routes/fastest.go).
func (rs *routeState) orderFastest(pool string, seats []routeSeat) []int {
	var fast, unmeasured, resting []int
	for i, s := range seats {
		switch {
		case s.resting:
			resting = append(resting, i)
		case s.ttftMs > 0:
			fast = append(fast, i)
		default:
			unmeasured = append(unmeasured, i)
		}
	}
	var paces []float64
	for _, i := range fast {
		if seats[i].tps > 0 {
			paces = append(paces, seats[i].tps)
		}
	}
	mid := 0.0
	if len(paces) > 0 {
		sort.Float64s(paces)
		mid = paces[len(paces)/2]
	}
	est := make(map[int]float64, len(fast))
	for _, i := range fast {
		est[i] = estimateReplyMs(seats[i].ttftMs, seats[i].tps, mid)
	}
	sort.SliceStable(fast, func(a, b int) bool { return est[fast[a]] < est[fast[b]] })
	band := make(map[int]int, len(fast))
	top := 0.0
	for k, i := range fast {
		if k == 0 {
			top = est[i]
		} else if band[i] = band[fast[k-1]]; est[i] > routeFastAlike*top {
			band[i]++
			top = est[i]
		}
	}
	sort.SliceStable(fast, func(a, b int) bool {
		if band[fast[a]] != band[fast[b]] {
			return band[fast[a]] < band[fast[b]]
		}
		return fast[a] < fast[b]
	})

	awake := append(fast, unmeasured...)
	var turns []int
	if len(fast) > 0 {
		turns = unmeasured
	} else if len(unmeasured) > 1 {
		turns = unmeasured[1:]
	}
	if len(turns) > 0 {
		rs.mu.Lock()
		if rs.probes == nil {
			rs.probes = make(map[string]fastProbe)
		}
		p := rs.probes[pool]
		p.n++
		if p.n >= routeProbeEvery {
			k := turns[p.turns%len(turns)]
			p.n, p.turns = 0, p.turns+1
			awake = putIndexFirst(awake, k)
		}
		rs.probes[pool] = p
		rs.mu.Unlock()
	}
	sortCoolingByExpiry(resting, seats)
	return append(awake, resting...)
}

func estimateReplyMs(ttftMs, tps, mid float64) float64 {
	if tps <= 0 {
		tps = mid
	}
	if tps <= 0 {
		return ttftMs
	}
	return ttftMs + routeRefTokens*1000.0/tps
}

// orderCheapest orders awake seats by combined price then cache read price,
// ported from yetone/magpie internal/routes/strategies.go.
func orderCheapest(seats []routeSeat) []int {
	var awake, resting []int
	for i, s := range seats {
		if s.resting {
			resting = append(resting, i)
		} else {
			awake = append(awake, i)
		}
	}
	sort.SliceStable(awake, func(a, b int) bool {
		return compareCheaper(seats[awake[a]], seats[awake[b]]) < 0
	})
	sortCoolingByExpiry(resting, seats)
	return append(awake, resting...)
}

func sameRouteCost(a, b float64) bool {
	diff := math.Abs(a - b)
	return diff <= 1e-6 || diff <= max(math.Abs(a), math.Abs(b))*1e-6
}

func compareCheaper(a, b routeSeat) int {
	switch {
	case a.priced != b.priced:
		if a.priced {
			return -1
		}
		return 1
	case !a.priced:
		return 0
	case !sameRouteCost(a.cost, b.cost):
		return cmp.Compare(a.cost, b.cost)
	case !sameRouteCost(a.cacheCost, b.cacheCost):
		return cmp.Compare(a.cacheCost, b.cacheCost)
	}
	return 0
}

// orderQuota prioritizes awake targets with the highest known remaining quota
// percentage, keeps unknown-quota targets ahead of known-exhausted targets
// (never treating unknown as 0), and puts cooling targets last by earliest expiry.
func orderQuota(seats []routeSeat) []int {
	var knownAvail, unknown, exhausted, resting []int
	for i, s := range seats {
		switch {
		case s.resting:
			resting = append(resting, i)
		case s.quotaKnown && !s.quotaExhausted:
			knownAvail = append(knownAvail, i)
		case !s.quotaKnown:
			unknown = append(unknown, i)
		default:
			exhausted = append(exhausted, i)
		}
	}
	sort.SliceStable(knownAvail, func(a, b int) bool {
		return seats[knownAvail[a]].quotaRemaining > seats[knownAvail[b]].quotaRemaining
	})
	sortCoolingByExpiry(resting, seats)
	out := make([]int, 0, len(seats))
	out = append(out, knownAvail...)
	out = append(out, unknown...)
	out = append(out, exhausted...)
	out = append(out, resting...)
	return out
}

// orderContext prioritizes awake targets whose known context window fits the
// estimated request tokens (best-fit smallest sufficient window first), then
// targets with unknown context window, then insufficient-context targets
// (largest context first), then cooling targets by earliest expiry.
func orderContext(seats []routeSeat) []int {
	var fits, unknown, tooSmall, resting []int
	for i, s := range seats {
		switch {
		case s.resting:
			resting = append(resting, i)
		case s.contextFits:
			fits = append(fits, i)
		case s.contextTooSmall:
			tooSmall = append(tooSmall, i)
		default:
			unknown = append(unknown, i)
		}
	}
	sort.SliceStable(fits, func(a, b int) bool {
		return seats[fits[a]].contextWindow < seats[fits[b]].contextWindow
	})
	sort.SliceStable(tooSmall, func(a, b int) bool {
		return seats[tooSmall[a]].contextWindow > seats[tooSmall[b]].contextWindow
	})
	sortCoolingByExpiry(resting, seats)
	out := make([]int, 0, len(seats))
	out = append(out, fits...)
	out = append(out, unknown...)
	out = append(out, tooSmall...)
	out = append(out, resting...)
	return out
}

func (rs *routeState) stickyLookup(sessionKey string, now time.Time) string {
	if sessionKey == "" {
		return ""
	}
	rs.mu.Lock()
	defer rs.mu.Unlock()
	b, ok := rs.sticky[sessionKey]
	if !ok || !b.expires.After(now) {
		delete(rs.sticky, sessionKey)
		return ""
	}
	return b.seatKey
}

func (rs *routeState) stickyBind(sessionKey, seatKey string, now time.Time) {
	if sessionKey == "" || seatKey == "" {
		return
	}
	rs.mu.Lock()
	defer rs.mu.Unlock()
	if rs.sticky == nil {
		rs.sticky = make(map[string]stickyBinding)
	}
	// Bound table size to avoid unbounded memory growth across many sessions.
	if len(rs.sticky) >= 1024 {
		for k, v := range rs.sticky {
			if !v.expires.After(now) {
				delete(rs.sticky, k)
			}
		}
		if len(rs.sticky) >= 1024 {
			rs.sticky = make(map[string]stickyBinding)
		}
	}
	rs.sticky[sessionKey] = stickyBinding{
		seatKey: seatKey,
		expires: now.Add(routeStickyTTL),
	}
}

func putIndexFirst(order []int, target int) []int {
	out := make([]int, 0, len(order))
	out = append(out, target)
	for _, i := range order {
		if i != target {
			out = append(out, i)
		}
	}
	return out
}

func sortCoolingByExpiry(indices []int, seats []routeSeat) {
	sort.SliceStable(indices, func(a, b int) bool {
		return seats[indices[a]].expiry.Before(seats[indices[b]].expiry)
	})
}
