//go:build !windows

package main

import (
	"context"
	"errors"
	"os"
	"runtime"
)

func runSystemService(ctx context.Context) error {
	if runtime.GOOS == "linux" && os.Getenv("RUNTIME_DIRECTORY") == linuxPanelRuntimeDir {
		return startManagedBackend(ctx, managedListenAddr, publishUnixPanelConnection)
	}
	return startManagedBackend(ctx, managedListenAddr, nil)
}

func manageSystemService(string) error {
	return errors.New("manage the Ackwrap system service with the system package manager")
}
