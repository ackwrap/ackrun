//go:build (!linux || android) && !windows

package service

func platformTUNIPv6() (bool, error) { return true, nil }
