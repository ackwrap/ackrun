//go:build !windows

package main

import (
	"context"
	"errors"
)

func runSystemService(ctx context.Context) error {
	return startManagedBackend(ctx, managedListenAddr, nil)
}

func manageSystemService(string) error {
	return errors.New("manage the Ackwrap system service with the system package manager")
}
