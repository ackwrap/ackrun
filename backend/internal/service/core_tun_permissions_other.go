//go:build !windows

package service

func (embeddedLibrary) CheckTUNStartPermissions() error { return nil }
