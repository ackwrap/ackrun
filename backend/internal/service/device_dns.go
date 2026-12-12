package service

import "fmt"

type deviceDNSLifecycle interface {
	Activate([]string, ...string) error
	Active() bool
	Restore() error
}

type unsupportedDeviceDNS struct{}

func (unsupportedDeviceDNS) Activate([]string, ...string) error {
	return fmt.Errorf("Device DNS takeover support only Linux/OpenWrt")
}
func (unsupportedDeviceDNS) Active() bool   { return false }
func (unsupportedDeviceDNS) Restore() error { return nil }
