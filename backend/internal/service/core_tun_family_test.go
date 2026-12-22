package service

import (
	"bytes"
	"errors"
	"strings"
	"testing"
)

func TestRuntimeTUNConfigUsesHostCapabilitiesWithoutChangingSavedConfig(t *testing.T) {
	const dual = `{"inbounds":[{"type":"tun","auto_route":true,"strict_route":true,"address":["fd00::1/126","172.19.0.1/30"]},{"type":"mixed","listen":"127.0.0.1","listen_port":17890}],"route":{"rules":[{"ip_cidr":["2001:db8::/32"],"action":"reject"}]},"experimental":{"value":9007199254740993}}`
	saved := []byte(dual)
	for _, supported := range []bool{true, false, true} {
		runtime, state, err := runtimeTUNConfig(saved, func() (bool, error) { return supported, nil })
		if err != nil || !state.Enabled || !state.ManagesRoutes || !state.ExpectedIPv4 || state.ExpectedIPv6 != supported || state.IPv6 != supported {
			t.Fatalf("supported=%t: state=%+v err=%v", supported, state, err)
		}
		if string(saved) != dual || bytes.Equal(runtime, saved) != supported || bytes.Contains(runtime, []byte("fd00::1/126")) != supported {
			t.Fatalf("saved or runtime addresses changed incorrectly (supported=%t)", supported)
		}
		for _, field := range []string{"9007199254740993", "2001:db8::/32", "172.19.0.1/30", "17890", `"strict_route":true`} {
			if !bytes.Contains(runtime, []byte(field)) {
				t.Fatalf("lost %q", field)
			}
		}
	}
	failure := errors.New("policy unavailable")
	if _, _, err := runtimeTUNConfig(saved, func() (bool, error) { return false, failure }); !errors.Is(err, failure) {
		t.Fatalf("ignored probe error: %v", err)
	}
}

func TestRuntimeTUNConfigNoSilentFallback(t *testing.T) {
	for _, input := range []string{
		`{"inbounds":[{"type":"mixed"}]}`,
		`{"inbounds":[{"type":"tun","address":"172.19.0.1/30"}]}`,
	} {
		got, _, err := runtimeTUNConfig([]byte(input), nil)
		if err != nil || string(got) != input {
			t.Fatalf("unexpected rewrite: %v", err)
		}
	}
	const v6Only = `{"inbounds":[{"type":"tun","address":"fd00::1/126"}]}`
	if _, _, err := runtimeTUNConfig([]byte(v6Only), func() (bool, error) { return false, nil }); err == nil || !strings.Contains(err.Error(), "only IPv6") {
		t.Fatalf("silently removed the only TUN address: %v", err)
	}
}

func TestTUNConfigurationDeniedDoesNotAssumeMissingPrivileges(t *testing.T) {
	message := embeddedStartupErrorMessage("configure tun interface: add address fd00::1/126: permission denied")
	if strings.Contains(message, "CAP_NET_ADMIN") || strings.Contains(message, "fd00:") || !strings.Contains(message, "IPv6") {
		t.Fatalf("ambiguous TUN configuration failure: %s", message)
	}
}
