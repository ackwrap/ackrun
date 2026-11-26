//go:build windows

package service

import (
	"errors"
	"fmt"
	"os"

	"golang.org/x/sys/windows"
)

func tryLockEmbeddedCore(path string) (func(), error) {
	return lockNetworkFile(path, windows.LOCKFILE_FAIL_IMMEDIATELY)
}

func acquireNetworkLifecycleFileLock(path string) (func(), error) {
	return lockNetworkFile(path, 0)
}

func lockNetworkFile(path string, flags uint32) (func(), error) {
	file, err := os.OpenFile(path, os.O_CREATE|os.O_RDWR, 0600)
	if err != nil {
		return nil, fmt.Errorf("open network lifecycle lock: %w", err)
	}
	var offset windows.Overlapped
	err = windows.LockFileEx(windows.Handle(file.Fd()), windows.LOCKFILE_EXCLUSIVE_LOCK|flags, 0, 1, 0, &offset)
	if err != nil {
		_ = file.Close()
		if errors.Is(err, windows.ERROR_LOCK_VIOLATION) {
			return nil, ErrNetworkRepairCoreRunning
		}
		return nil, fmt.Errorf("lock network lifecycle: %w", err)
	}
	return func() { _ = file.Close() }, nil
}
