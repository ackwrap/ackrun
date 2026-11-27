package service

import (
	"fmt"

	"github.com/ackwrap/ackrun/internal/logging"
)

// The caller has validated the replacement configuration and holds the core
// lifecycle and network locks. Keep protection in place until markStarted has
// verified the new core; a failed stop or cleanup must never launch a second one.
func (svc *SingboxService) recoverBeforeStart(candidate activeTUNState, retainDNSMasq bool, verifyStopped func() error) error {
	if err := svc.protectCoreTransition(candidate); err != nil {
		return err
	}
	if err := verifyStopped(); err != nil {
		return fmt.Errorf("Could not verify that the existing sing-box instance exited. Traffic protection remains enabled: %w", err)
	}
	if err := svc.recoverStoppedState(stoppedStateRecoveryOptions{
		rejectRunning: true, retainDNSMasq: retainDNSMasq,
	}); err != nil {
		return fmt.Errorf("Could not clean up sing-box network changes. Traffic protection remains enabled: %w", err)
	}
	logging.Info("core.recover", "Pre-start check complete: core has been withdrawn and network residual clean-up completed")
	return nil
}
