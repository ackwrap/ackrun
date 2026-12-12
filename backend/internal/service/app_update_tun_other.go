//go:build !linux || android

package service

func protectUpdateTUNDescriptors() error { return nil }

func (*SingboxService) waitForUpdateTUN(activeTUNState) error { return nil }
