//go:build !(darwin && !ios) && !windows

package service

import (
	"context"
	"errors"
)

func activateDesktopTUNDNS(context.Context, *desktopTUNDNS) (func(), error) {
	return nil, errors.New("The current platform does not support desktop TUN DNS")
}

func verifyDesktopTUNDNS(context.Context, *desktopTUNDNS) error {
	return errors.New("The current platform does not support desktop TUN DNS")
}
