//go:build !linux || android

package service

import "github.com/ackwrap/ackrun/internal/model"

func checkAckTierExit() error { return nil }

func (*SingboxService) releaseExitGuard() error { return nil }

func (*SingboxService) watchAckTierExit(bool) {}

func verifyCoreTUNOwnership(string, string) model.RuntimeNetworkCheck {
	return model.RuntimeNetworkCheck{Status: "unknown", Message: "The current platform cannot verify OpenWrt TUN takeover"}
}
