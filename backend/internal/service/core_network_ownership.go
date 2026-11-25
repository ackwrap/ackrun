package service

import (
	"fmt"

	"github.com/ackwrap/ackrun/internal/logging"
)

func (svc *SingboxService) prepareNetworkOwnership(state activeTUNState) (bool, error) {
	baseline, err := snapshotPlatformPriorityOneTables(state)
	if err != nil {
		logging.Error("core.start", "network ownership preflight failed: %v", err)
		return false, fmt.Errorf("snapshot network state before starting sing-box: %w", err)
	}
	if !baseline.Required {
		return false, nil
	}
	pending, err := pendingSingboxRouteTableState(baseline)
	if err != nil {
		return false, fmt.Errorf("prepare pending sing-box network ownership: %w", err)
	}
	if err := writeSingboxRouteTableState(svc.routeTableStatePath(), pending); err != nil {
		return false, fmt.Errorf("persist pending sing-box network ownership: %w", err)
	}
	return true, nil
}

// The lifecycle caller retains the loaded network state across config edits,
// including edits that remove TUN just before a restart.
func (svc *SingboxService) rememberRunningNetwork(state activeTUNState) {
	svc.runningTUN = state.ManagesRoutes
	svc.runningDeviceIPs = appendUniqueStrings(append([]string(nil), state.DeviceSources...), state.DeviceDNSCIDRs...)
	svc.runningFakeIPCIDRs.Store(&state.FakeIPCIDRs)
}
