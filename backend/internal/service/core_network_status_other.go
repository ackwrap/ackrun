//go:build !linux

package service

import "github.com/ackwrap/ackrun/internal/model"

func verifyCoreTUNOwnership(string, string) model.RuntimeNetworkCheck {
	return model.RuntimeNetworkCheck{Status: "unknown", Message: "当前平台不能核验 OpenWrt TUN 接管"}
}
