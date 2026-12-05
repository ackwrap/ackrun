//go:build !windows

package main

import (
	"context"
	"errors"
	"net"
	"os"
	"runtime"
)

func runSystemService(ctx context.Context) error {
	config := serverConfig{ListenAddr: managedListenAddr}
	dir := ""
	switch {
	case runtime.GOOS == "linux" && os.Getenv("RUNTIME_DIRECTORY") == linuxPanelRuntimeDir:
		dir = linuxPanelRuntimeDir
	case runtime.GOOS == "darwin" && os.Getenv("ACKWRAP_MACOS_PANEL_DIRECTORY") == macOSPanelConnectionDir:
		dir = macOSPanelConnectionDir
	}
	if dir != "" {
		config.listenPanel = func() (net.Listener, error) {
			return listenUnixPanel(dir)
		}
		return startManagedBackend(ctx, config, func(address net.Addr) error {
			return publishUnixPanelConnection(dir, address)
		})
	}
	return startManagedBackend(ctx, config, nil)
}

func manageSystemService(string) error {
	return errors.New("manage the Ackwrap system service with the system package manager")
}
