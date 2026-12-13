//go:build !linux || android

package service

import (
	"fmt"

	"github.com/ackwrap/ackrun/internal/paths"
)

func resetPlatformDeviceDNS(*paths.Paths) error {
	return fmt.Errorf("Force network reset only to support Linux/OpenWrt")
}

func resetPlatformTransitionGuard(*paths.Paths) error {
	return fmt.Errorf("Force network reset only to support Linux/OpenWrt")
}

func forceCleanupPlatformSingboxState(string) (platformCleanupResult, error) {
	return platformCleanupResult{}, fmt.Errorf("Force network repair only to support Linux/OpenWrt")
}

func stopPlatformSingboxForRepair() error {
	return fmt.Errorf("Force network repair only to support Linux/OpenWrt")
}
