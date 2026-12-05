//go:build linux || darwin

package service

import (
	"errors"
	"fmt"
	"os"
	"syscall"
)

func acquireNetworkLifecycleFileLock(path string) (func(), error) {
	return lockNetworkFile(path, 0)
}

func tryLockEmbeddedCore(path string) (func(), error) {
	return lockNetworkFile(path, syscall.LOCK_NB)
}

func lockNetworkFile(path string, flags int) (func(), error) {
	file, err := os.OpenFile(path, os.O_CREATE|os.O_RDWR, 0600)
	if err != nil {
		return nil, fmt.Errorf("open network lifecycle lock: %w", err)
	}
	if err := syscall.Flock(int(file.Fd()), syscall.LOCK_EX|flags); err != nil {
		file.Close()
		if flags&syscall.LOCK_NB != 0 && errors.Is(err, syscall.EWOULDBLOCK) {
			return nil, ErrNetworkRepairCoreRunning
		}
		return nil, fmt.Errorf("lock network lifecycle: %w", err)
	}
	return func() {
		_ = syscall.Flock(int(file.Fd()), syscall.LOCK_UN)
		_ = file.Close()
	}, nil
}
