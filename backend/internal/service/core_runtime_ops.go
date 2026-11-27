package service

import (
	"context"
	"errors"
	"fmt"
	"strings"
	"time"

	"github.com/ackwrap/ackrun/internal/store"
	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/common/trafficcontrol"
	"github.com/sagernet/sing-box/common/urltest"
	"github.com/sagernet/sing-box/protocol/group"
	N "github.com/sagernet/sing/common/network"
	singservice "github.com/sagernet/sing/service"
)

const coreDefaultProbeURL = "https://www.gstatic.com/generate_204"
const coreProbeTimeout = 10 * time.Second

var (
	ErrCoreNotReady            = errors.New("Embedded core is either not operational or not ready")
	ErrCoreOutboundNotFound    = errors.New("The node is not loaded in the running configuration. Reload the configuration and try again")
	ErrCoreOutboundNotSelector = errors.New("Must be a Selector")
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
	probeOutboundDelay(tag, testURL string) (int, error)
	trafficTotals() (upload, download int64, err error)
}

var _ embeddedRuntimeOps = (*embeddedLibraryInstance)(nil)

func (svc *SingboxService) SelectProxy(group, member string) error {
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
	delay, err := core.probeOutboundDelay(tag, testURL)
	svc.mu.Lock()
	defer svc.mu.Unlock()
	if svc.readyEmbeddedRunLocked() != run {
		return 0, ErrCoreNotReady
	}
	return delay, err
}

func (svc *SingboxService) sampleCoreTraffic() (store.TrafficSample, error) {
	svc.mu.Lock()
	defer svc.mu.Unlock()
	run := svc.readyEmbeddedRunLocked()
	if run == nil {
		return store.TrafficSample{}, nil
	}
	core, ok := run.instance.(embeddedRuntimeOps)
	if !ok {
		return store.TrafficSample{}, errCoreRuntimeUnavailable
	}
	upload, download, err := core.trafficTotals()
	if err != nil {
		return store.TrafficSample{}, err
	}
	if upload < 0 || download < 0 {
		return store.TrafficSample{}, errors.New("Core returns invalid flow count")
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
	if !selector.SelectOutbound(member) {
		return ErrCoreSelectorMember
	}
	return nil
}

func (core *embeddedLibraryInstance) probeOutboundDelay(tag, testURL string) (int, error) {
	manager := core.Outbound()
	outbound, ok := manager.Outbound(tag)
	if !ok {
		return 0, ErrCoreOutboundNotFound
	}
	// Match /proxies/{name}/delay: a plain HTTP URL selects the default
	// HTTPS test, rather than changing the established probe policy.
	if strings.HasPrefix(testURL, "http://") {
		testURL = coreDefaultProbeURL
	}
	ctx, cancel := context.WithTimeout(core.ctx, coreProbeTimeout)
	defer cancel()
	delay, err := urltest.URLTest(ctx, testURL, outbound)
	timedOut := ctx.Err() != nil
	if core.ctx.Err() != nil {
		return 0, ErrCoreNotReady
	}
	recordCoreProbe(manager, singservice.PtrFromContext[urltest.HistoryStorage](core.ctx), outbound, delay, err)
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

// Keep the same history and group recalculation as the Clash delay endpoint.
func recordCoreProbe(manager adapter.OutboundManager, history *urltest.HistoryStorage, outbound adapter.Outbound, delay uint16, probeErr error) {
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
