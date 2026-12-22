//go:build !linux || android

package service

import "github.com/ackwrap/ackrun/internal/paths"

// The transition firewall protects Linux/OpenWrt route-managing TUN mode.
func newCoreTransitionGuard(*paths.Paths) coreTransitionGuard { return nil }

func newTUNIPv6Guard(*paths.Paths) tunIPv6Guard { return nil }
