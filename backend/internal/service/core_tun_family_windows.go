package service

import (
	"errors"
	"fmt"

	"golang.org/x/sys/windows/registry"
)

func platformTUNIPv6() (bool, error) {
	k, err := registry.OpenKey(registry.LOCAL_MACHINE, `SYSTEM\CurrentControlSet\Services\Tcpip6\Parameters`, registry.QUERY_VALUE)
	if errors.Is(err, registry.ErrNotExist) {
		return true, nil
	}
	if err != nil {
		return false, fmt.Errorf("read Windows IPv6 policy: %w", err)
	}
	defer k.Close()
	value, _, err := k.GetIntegerValue("DisabledComponents")
	if errors.Is(err, registry.ErrNotExist) {
		return true, nil
	}
	if err != nil {
		return false, fmt.Errorf("read Windows IPv6 components: %w", err)
	}
	return windowsTUNIPv6Enabled(value), nil
}

func windowsTUNIPv6Enabled(value uint64) bool {
	// Only a system-wide disable (tunnel and non-tunnel) qualifies. Neither
	// preferring IPv4 (0x20) nor a single disabled adapter is sufficient.
	return value&0x11 != 0x11
}
