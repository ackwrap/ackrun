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
		return fmt.Errorf("无法确认已有 sing-box 已退出，保留防泄漏保护: %w", err)
	}
	if err := svc.recoverStoppedState(stoppedStateRecoveryOptions{
		rejectRunning: true, retainDNSMasq: retainDNSMasq,
	}); err != nil {
		return fmt.Errorf("清理 sing-box 网络残留失败，保留防泄漏保护: %w", err)
	}
	logging.Info("core.recover", "启动前检查完成：已有核心已退出，网络残留清理完成")
	return nil
}
