//go:build linux && !android

package service

import (
	"errors"
	"fmt"
	"os"
	"strings"
)

func platformTUNIPv6() (bool, error) {
	// New links inherit conf/default, not the value of the uplink or lo.
	value, err := os.ReadFile("/proc/sys/net/ipv6/conf/default/disable_ipv6")
	if errors.Is(err, os.ErrNotExist) {
		return false, nil
	}
	if err != nil {
		return false, fmt.Errorf("read default IPv6 interface policy: %w", err)
	}
	switch strings.TrimSpace(string(value)) {
	case "0":
		return true, nil
	case "1":
		return false, nil
	}
	return false, errors.New("invalid default IPv6 interface policy")
}
