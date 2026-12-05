package service

import (
	"os"
	"testing"

	"github.com/ackwrap/ackrun/internal/paths"
	"github.com/sagernet/sing-box/option"
)

func TestInitialVPNProfilePreservesSelectedConfig(t *testing.T) {
	p := paths.ForDataDir(t.TempDir())
	cfg := NewConfigService(p, nil, NewRealtimeService())
	cfg.UseVPNDefaultConfig()
	if err := cfg.GenerateDefault(); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(p.ConfigPath)
	if err != nil {
		t.Fatal(err)
	}
	_, options, err := decodeEmbeddedOptions(t.Context(), data)
	if err != nil {
		t.Fatal(err)
	}
	if len(options.Inbounds) != 1 {
		t.Fatalf("expected one TUN inbound: %v", options.Inbounds)
	}
	inbound, ok := options.Inbounds[0].Options.(*option.TunInboundOptions)
	if !ok || !inbound.AutoRoute || len(inbound.Address) != 2 || options.DNS == nil {
		t.Fatal("expected a dual-stack TUN with DNS")
	}
	selected := []byte(`{"outbounds":[{"type":"direct","tag":"custom"}]}`)
	if err := os.WriteFile(p.ConfigPath, selected, 0600); err != nil {
		t.Fatal(err)
	}
	if err := cfg.GenerateDefault(); err != nil {
		t.Fatal(err)
	}
	data, err = os.ReadFile(p.ConfigPath)
	if err != nil || string(data) != string(selected) {
		t.Fatalf("existing profile changed: %v", err)
	}
}
