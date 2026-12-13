//go:build !(darwin && !ios) && !(windows && (amd64 || arm64))

package service

import "github.com/ackwrap/ackrun/internal/paths"

func newLocalTrafficFirewall(*paths.Paths) localTrafficFirewall { return nil }
