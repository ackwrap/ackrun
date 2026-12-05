//go:build !linux && !darwin && !windows

package service

func tryLockEmbeddedCore(string) (func(), error) { return func() {}, nil }
