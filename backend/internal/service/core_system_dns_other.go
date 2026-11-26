//go:build !darwin && !windows

package service

import (
	"context"
	"errors"
)

func activateDesktopTUNDNS(context.Context, *desktopTUNDNS) (func(), error) {
	return nil, errors.New("当前平台不支持桌面 TUN DNS")
}

func verifyDesktopTUNDNS(context.Context, *desktopTUNDNS) error {
	return errors.New("当前平台不支持桌面 TUN DNS")
}
