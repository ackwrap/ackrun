//go:build !linux && !darwin && !windows

package service

func acquireNetworkLifecycleFileLock(string) (func(), error) {
	return func() {}, nil
}
