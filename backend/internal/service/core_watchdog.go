package service

import (
	"context"
	"os"
	"os/exec"
	"runtime"
	"time"

	"github.com/ackwrap/ackrun/internal/logging"
)

const (
	// The timeout itself is owned by procd; a stopped Go process cannot
	// service its own timer.
	procdFeedInterval = 10 * time.Second
	embeddedCallGrace = 5 * time.Second
)

func (svc *SingboxService) trackEmbeddedCall(timeout time.Duration) func() {
	until := time.Now().Add(timeout + embeddedCallGrace)
	svc.embeddedCallUntil.Store(&until)
	return func() { svc.embeddedCallUntil.CompareAndSwap(&until, nil) }
}

func (svc *SingboxService) canFeedWatchdog(now time.Time) bool {
	until := svc.embeddedCallUntil.Load()
	return until == nil || now.Before(*until)
}

// StartProcdWatchdog is enabled only by the packaged OpenWrt init script.
// A normal validation/readiness error leaves the UI available. A native
// lifecycle call that stops making progress stops heartbeats; procd can
// terminate the process without trying to run two Boxes in one process.
func (svc *SingboxService) StartProcdWatchdog() func() {
	if runtime.GOOS != "linux" || os.Getenv("ACKWRAP_PROCD_WATCHDOG") != "1" {
		return func() {}
	}
	ctx, cancel := context.WithCancel(context.Background())
	go func() {
		ticker := time.NewTicker(procdFeedInterval)
		defer ticker.Stop()
		unhealthy := false
		for ctx.Err() == nil {
			healthy := svc.canFeedWatchdog(time.Now())
			if healthy {
				feedCtx, stop := context.WithTimeout(ctx, 4*time.Second)
				err := exec.CommandContext(feedCtx, "/bin/ubus", "-t", "3", "call", "service", "watchdog",
					`{"name":"ackwrap","instance":"instance1"}`).Run()
				stop()
				healthy = err == nil
				if !healthy && !unhealthy && ctx.Err() == nil {
					logging.Error("core.watchdog", "Unable to send a heartbeat to OpenWrt program: %v", err)
				}
			} else if !unhealthy {
				logging.Error("core.watchdog", "Embedded core life cycle operation has not returned for long periods, stopping procd heart beats")
			}
			if healthy && unhealthy {
				logging.Info("core.watchdog", "Resumed heart beat")
			}
			unhealthy = !healthy
			select {
			case <-ctx.Done():
				return
			case <-ticker.C:
			}
		}
	}()
	return cancel
}
