package service

import (
	"context"
	"errors"
	"fmt"
	"strings"
	"sync"
	"time"

	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/store"
	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/common/trafficcontrol"
	"github.com/sagernet/sing-box/common/urltest"
	C "github.com/sagernet/sing-box/constant"
	"github.com/sagernet/sing-box/protocol/group"
	N "github.com/sagernet/sing/common/network"
	singservice "github.com/sagernet/sing/service"
)

const (
	coreDefaultProbeURL   = "https://www.gstatic.com/generate_204"
	coreProbeTimeout      = 10 * time.Second
	coreMaxProbeTimeout   = 15 * time.Second
	coreGroupProbeWorkers = 10
)

var (
	ErrCoreNotReady            = errors.New("Embedded core is either not operational or not ready")
	ErrCoreOutboundNotFound    = errors.New("The node is not loaded in the running configuration. Reload the configuration and try again")
	ErrCoreOutboundNotSelector = errors.New("Must be a Selector")
	ErrCoreOutboundNotGroup    = errors.New("Must be an OutboundGroup")
	ErrCoreSelectorMember      = errors.New("Selector update error: not found")
	errCoreRuntimeUnavailable  = errors.New("Unable to run embedded cores")
)

type coreDelayProbe func(outboundTag, testURL string) (int, error)

func (probe coreDelayProbe) test(tag, testURL string) (int, error) {
	if probe == nil {
		return 0, errCoreRuntimeUnavailable
	}
	return probe(tag, testURL)
}

type embeddedRuntimeOps interface {
	selectProxy(group, member string) error
	probeProxyDelay(ctx context.Context, tag, testURL string, timeout time.Duration) (int, error)
	probeGroupDelay(ctx context.Context, groupTag, testURL string, timeout time.Duration) (map[string]int, error)
	trafficTotals() (upload, download int64, err error)
}

var _ embeddedRuntimeOps = (*embeddedLibraryInstance)(nil)

func (svc *SingboxService) SelectProxy(group, member string) error {
	svc.lifecycleMu.Lock()
	defer svc.lifecycleMu.Unlock()
	svc.mu.Lock()
	defer svc.mu.Unlock()
	run := svc.readyEmbeddedRunLocked()
	if svc.closing.Load() || run == nil {
		return ErrCoreNotReady
	}
	core, ok := run.instance.(embeddedRuntimeOps)
	if !ok {
		return errCoreRuntimeUnavailable
	}
	return core.selectProxy(group, member)
}

func (svc *SingboxService) ProbeOutboundDelay(tag, testURL string) (int, error) {
	return svc.ProbeProxyDelay(context.Background(), tag, testURL, coreProbeTimeout)
}

func (svc *SingboxService) ProbeProxyDelay(ctx context.Context, tag, testURL string, timeout time.Duration) (int, error) {
	svc.mu.Lock()
	run := svc.readyEmbeddedRunLocked()
	if svc.closing.Load() || run == nil {
		svc.mu.Unlock()
		return 0, ErrCoreNotReady
	}
	core, ok := run.instance.(embeddedRuntimeOps)
	svc.mu.Unlock()
	if !ok {
		return 0, errCoreRuntimeUnavailable
	}

	// Do not hold mu while dialing a node. The probe inherits
	// this instance's context, and a replaced instance cannot publish a result.
	delay, err := core.probeProxyDelay(ctx, tag, testURL, timeout)
	svc.mu.Lock()
	defer svc.mu.Unlock()
	if svc.readyEmbeddedRunLocked() != run {
		return 0, ErrCoreNotReady
	}
	return delay, err
}

func (svc *SingboxService) ProbeGroupDelay(ctx context.Context, groupTag, testURL string, timeout time.Duration) (map[string]int, error) {
	svc.mu.Lock()
	run := svc.readyEmbeddedRunLocked()
	if svc.closing.Load() || run == nil {
		svc.mu.Unlock()
		return nil, ErrCoreNotReady
	}
	core, ok := run.instance.(embeddedRuntimeOps)
	svc.mu.Unlock()
	if !ok {
		return nil, errCoreRuntimeUnavailable
	}

	delays, err := core.probeGroupDelay(ctx, groupTag, testURL, timeout)
	svc.mu.Lock()
	defer svc.mu.Unlock()
	if svc.readyEmbeddedRunLocked() != run {
		return nil, ErrCoreNotReady
	}
	return delays, err
}

func readCoreTrafficTotals(run *embeddedRun) (int64, int64, error) {
	core, ok := run.instance.(embeddedRuntimeOps)
	if !ok {
		return 0, 0, errCoreRuntimeUnavailable
	}
	upload, download, err := core.trafficTotals()
	if err != nil {
		return 0, 0, err
	}
	if upload < 0 || download < 0 {
		return 0, 0, errors.New("Core returns invalid flow count")
	}
	return upload, download, nil
}

// TrafficTotals reads the current session without updating monthly accounting.
// A running core with zero traffic is distinct from an unavailable core.
func (svc *SingboxService) TrafficTotals() (upload, download int64, ok bool) {
	svc.mu.Lock()
	defer svc.mu.Unlock()
	run := svc.readyEmbeddedRunLocked()
	if run == nil || svc.closing.Load() {
		return 0, 0, false
	}
	upload, download, err := readCoreTrafficTotals(run)
	return upload, download, err == nil
}

func (svc *SingboxService) sampleCoreTraffic() (store.TrafficSample, error) {
	svc.mu.Lock()
	defer svc.mu.Unlock()
	run := svc.readyEmbeddedRunLocked()
	if run == nil {
		return store.TrafficSample{}, nil
	}
	upload, download, err := readCoreTrafficTotals(run)
	if err != nil {
		return store.TrafficSample{}, err
	}
	// Counters and session ID are captured under the same instance lock.
	return store.TrafficSample{
		Session:       fmt.Sprintf("embedded:%d", svc.coreStartedAt.UnixNano()),
		StartedAt:     svc.coreStartedAt.Unix(),
		UploadTotal:   upload,
		DownloadTotal: download,
	}, nil
}

func (core *embeddedLibraryInstance) trafficTotals() (int64, int64, error) {
	traffic := singservice.PtrFromContext[trafficcontrol.Manager](core.ctx)
	if traffic == nil {
		return 0, 0, errors.New("Core flow counts are not available")
	}
	upload, download := traffic.Total()
	return upload, download, nil
}

func (core *embeddedLibraryInstance) selectProxy(tag, member string) error {
	outbound, ok := core.Outbound().Outbound(tag)
	if !ok {
		return ErrCoreOutboundNotFound
	}
	selector, ok := outbound.(*group.Selector)
	if !ok {
		return ErrCoreOutboundNotSelector
	}
	previousTag := ""
	if selected := selector.Selected(N.NetworkTCP); selected != nil {
		previousTag = selected.Tag()
	}
	if !selector.SelectOutbound(member) {
		return ErrCoreSelectorMember
	}
	if previousTag == "" || previousTag == member {
		return nil
	}
	closedCount := closeRetiredSelectorConnections(
		singservice.PtrFromContext[trafficcontrol.Manager](core.ctx),
		tag,
		previousTag,
	)
	if router := singservice.FromContext[adapter.Router](core.ctx); router != nil {
		router.ResetNetwork()
	}
	dnsCleared := false
	if dnsRouter := singservice.FromContext[adapter.DNSRouter](core.ctx); dnsRouter != nil {
		dnsRouter.ClearCache()
		dnsCleared = true
	}
	logging.Info("core.proxy_selection", "Switched policy group: closed_connections=%d dns_cache_cleared=%t", closedCount, dnsCleared)
	return nil
}

func closeRetiredSelectorConnections(traffic *trafficcontrol.Manager, groupTag, previousTag string) int {
	if traffic == nil || groupTag == "" || previousTag == "" {
		return 0
	}
	closed := 0
	for _, meta := range traffic.Connections() {
		if meta == nil || !connectionMatchesRetiredSelection(meta.Chain, groupTag, previousTag) {
			continue
		}
		if tracker := traffic.Connection(meta.ID); tracker != nil {
			_ = tracker.Close()
			closed++
		}
	}
	return closed
}

// trafficcontrol stores OutboundChain in reverse order (leaf -> ... -> outer group).
// A connection routed through groupTag via previousTag has previousTag immediately
// preceding groupTag in Chain, so sibling selectors sharing previousTag are left alone.
func connectionMatchesRetiredSelection(chain []string, groupTag, previousTag string) bool {
	if groupTag == "" || previousTag == "" || len(chain) < 2 {
		return false
	}
	for i := 0; i+1 < len(chain); i++ {
		if chain[i] == previousTag && chain[i+1] == groupTag {
			return true
		}
	}
	return false
}

func normalizeCoreProbeParams(testURL string, timeout time.Duration) (string, time.Duration) {
	trimmed := strings.TrimSpace(testURL)
	// Match /proxies/{name}/delay: empty or plain HTTP URL falls back to the
	// default HTTPS connectivity probe.
	if trimmed == "" || strings.HasPrefix(trimmed, "http://") {
		trimmed = coreDefaultProbeURL
	}
	if timeout <= 0 {
		timeout = coreProbeTimeout
	} else if timeout > coreMaxProbeTimeout {
		timeout = coreMaxProbeTimeout
	}
	return trimmed, timeout
}

func (core *embeddedLibraryInstance) lookupProbeOutbound(manager adapter.OutboundManager, tag string) (adapter.Outbound, bool) {
	if tag == "GLOBAL" {
		if def := manager.Default(); def != nil {
			return def, true
		}
		return nil, false
	}
	if outbound, ok := manager.Outbound(tag); ok {
		return outbound, true
	}
	if endpoints := core.Endpoint(); endpoints != nil {
		if endpoint, ok := endpoints.Get(tag); ok {
			return endpoint, true
		}
	}
	return nil, false
}

func (core *embeddedLibraryInstance) probeProxyDelay(parent context.Context, tag, testURL string, timeout time.Duration) (int, error) {
	manager, release, commit := core.PinProbeOutbounds()
	defer release()
	outbound, ok := core.lookupProbeOutbound(manager, tag)
	if !ok {
		return 0, ErrCoreOutboundNotFound
	}
	testURL, timeout = normalizeCoreProbeParams(testURL, timeout)
	if parent == nil {
		parent = context.Background()
	}
	probeCtx, stopCancel := mergeProbeContext(core.ctx, parent)
	defer stopCancel()
	ctx, cancel := context.WithTimeout(probeCtx, timeout)
	defer cancel()

	delay, err := urltest.URLTest(ctx, testURL, outbound)
	if core.ctx.Err() != nil {
		return 0, ErrCoreNotReady
	}
	if parent.Err() != nil {
		return 0, parent.Err()
	}
	timedOut := ctx.Err() != nil
	if !commit(func() {
		recordCoreProbe(manager, singservice.PtrFromContext[urltest.HistoryStorage](core.ctx), outbound, delay, err)
	}) {
		return 0, ErrCoreNotReady
	}
	if timedOut {
		return 0, errors.New("Core protocol speed measurement timeout")
	}
	if err != nil {
		return 0, errors.New("Core protocol speed measurement failed")
	}
	if delay == 0 {
		return 0, errors.New("Core protocol speed measurement did not return valid delay")
	}
	return int(delay), nil
}

func (core *embeddedLibraryInstance) probeGroupDelay(parent context.Context, groupTag, testURL string, timeout time.Duration) (map[string]int, error) {
	manager, release, commit := core.PinProbeOutbounds()
	defer release()
	history := singservice.PtrFromContext[urltest.HistoryStorage](core.ctx)
	var memberTags []string
	if groupTag == "GLOBAL" {
		for _, detour := range manager.Outbounds() {
			tag := detour.Tag()
			if tag == "" {
				continue
			}
			switch detour.Type() {
			case C.TypeDirect, C.TypeBlock, C.TypeDNS:
				continue
			}
			memberTags = append(memberTags, tag)
		}
		if endpoints := core.Endpoint(); endpoints != nil {
			for _, ep := range endpoints.Endpoints() {
				if tag := ep.Tag(); tag != "" {
					memberTags = append(memberTags, tag)
				}
			}
		}
	} else {
		outbound, ok := manager.Outbound(groupTag)
		if !ok {
			return nil, ErrCoreOutboundNotFound
		}
		outboundGroup, isGroup := outbound.(adapter.OutboundGroup)
		if !isGroup {
			return nil, ErrCoreOutboundNotGroup
		}
		memberTags = outboundGroup.All()
	}

	testURL, timeout = normalizeCoreProbeParams(testURL, timeout)
	if parent == nil {
		parent = context.Background()
	}
	probeCtx, stopCancel := mergeProbeContext(core.ctx, parent)
	defer stopCancel()
	ctx, cancel := context.WithTimeout(probeCtx, timeout)
	defer cancel()

	type probeTarget struct {
		realTag  string
		outbound adapter.Outbound
	}
	memberRealTags := make(map[string]string, len(memberTags))
	targets := make([]probeTarget, 0, len(memberTags))
	seenRealTags := make(map[string]struct{}, len(memberTags))
	for _, memberTag := range memberTags {
		member, ok := core.lookupProbeOutbound(manager, memberTag)
		if !ok {
			continue
		}
		switch member.Type() {
		case C.TypeBlock, C.TypeDNS:
			continue
		}
		realTag := group.RealTag(member, N.NetworkTCP)
		if realTag == "" {
			realTag = memberTag
		}
		memberRealTags[memberTag] = realTag
		if _, exists := seenRealTags[realTag]; !exists {
			seenRealTags[realTag] = struct{}{}
			targets = append(targets, probeTarget{realTag: realTag, outbound: member})
		}
	}

	resultsByReal := make(map[string]int, len(targets))
	if len(targets) > 0 {
		workerCount := min(len(targets), coreGroupProbeWorkers)
		jobs := make(chan probeTarget)
		var mu sync.Mutex
		var wg sync.WaitGroup
		for range workerCount {
			wg.Add(1)
			go func() {
				defer wg.Done()
				for target := range jobs {
					if ctx.Err() != nil {
						return
					}
					delay, err := urltest.URLTest(ctx, testURL, target.outbound)
					if core.ctx.Err() != nil || parent.Err() != nil {
						continue
					}
					if err != nil || delay > 0 {
						mu.Lock()
						if err != nil {
							resultsByReal[target.realTag] = 0
						} else {
							resultsByReal[target.realTag] = int(delay)
						}
						mu.Unlock()
					}
				}
			}()
		}
		for _, target := range targets {
			if ctx.Err() != nil {
				break
			}
			select {
			case jobs <- target:
			case <-ctx.Done():
			}
		}
		close(jobs)
		wg.Wait()
	}

	if core.ctx.Err() != nil {
		return nil, ErrCoreNotReady
	}
	if parent.Err() != nil {
		return nil, parent.Err()
	}

	if !commit(func() {
		if history != nil {
			for tag, delay := range resultsByReal {
				if delay == 0 {
					history.DeleteURLTestHistory(tag)
				} else {
					history.StoreURLTestHistory(tag, &adapter.URLTestHistory{Time: time.Now(), Delay: uint16(delay)})
				}
			}
		}
		for _, candidate := range manager.Outbounds() {
			if test, ok := candidate.(adapter.URLTestGroup); ok {
				for realTag := range seenRealTags {
					if coreGroupContains(manager, test, realTag, map[string]bool{test.Tag(): true}) {
						test.PerformUpdateCheck()
						break
					}
				}
			}
		}

	}) {
		return nil, ErrCoreNotReady
	}
	delays := make(map[string]int, len(memberRealTags))
	for _, memberTag := range memberTags {
		realTag, ok := memberRealTags[memberTag]
		if !ok {
			continue
		}
		if delay, ok := resultsByReal[realTag]; ok && delay > 0 {
			delays[memberTag] = delay
		}
	}
	return delays, nil
}

func mergeProbeContext(coreCtx, callerCtx context.Context) (context.Context, func()) {
	merged, cancel := context.WithCancel(coreCtx)
	stopWatcher := context.AfterFunc(callerCtx, cancel)
	return merged, func() {
		stopWatcher()
		cancel()
	}
}

// Keep the same history and group recalculation as the Clash delay endpoint.
func recordCoreProbe(manager adapter.OutboundManager, history *urltest.HistoryStorage, outbound adapter.Outbound, delay uint16, probeErr error) {
	if history == nil {
		return
	}
	tag := group.RealTag(outbound, N.NetworkTCP)
	if probeErr != nil {
		history.DeleteURLTestHistory(tag)
	} else {
		history.StoreURLTestHistory(tag, &adapter.URLTestHistory{Time: time.Now(), Delay: delay})
	}
	for _, candidate := range manager.Outbounds() {
		if test, ok := candidate.(adapter.URLTestGroup); ok &&
			coreGroupContains(manager, test, tag, map[string]bool{test.Tag(): true}) {
			test.PerformUpdateCheck()
		}
	}
}

func coreGroupContains(manager adapter.OutboundManager, groupOutbound adapter.OutboundGroup, tag string, visited map[string]bool) bool {
	for _, memberTag := range groupOutbound.All() {
		if memberTag == tag {
			return true
		}
		member, ok := manager.Outbound(memberTag)
		if !ok {
			continue
		}
		if group.RealTag(member, N.NetworkTCP) == tag {
			return true
		}
		if nested, ok := member.(adapter.OutboundGroup); ok && !visited[memberTag] {
			visited[memberTag] = true
			if coreGroupContains(manager, nested, tag, visited) {
				return true
			}
		}
	}
	return false
}
