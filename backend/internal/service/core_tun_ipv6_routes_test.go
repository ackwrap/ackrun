package service

import (
	"bytes"
	"encoding/json"
	"os"
	"path/filepath"
	"slices"
	"testing"

	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/store"
)

func TestOpenWrtIPv6TUNExclusionsFollowSavedSettings(t *testing.T) {
	const (
		meshCIDR = "fd42:1234:5678:9::/64"
		fakeCIDR = "fd42:1234:5678:a::/64"
		config   = `{
			"inbounds":[
				{"type":"tun","address":["fd00:1::1/126"],"auto_route":true,"route_exclude_address":"fe80::/10"},
				{"type":"tun","address":["fd00:2::1/126"],"auto_route":false},
				{"type":"mixed","listen":"127.0.0.1","listen_port":17890}
			],
			"dns":{"servers":[{"type":"fakeip","inet6_range":"fd42:1234:5678:a::/64"}]},
			"route":{"final":"as-saved"}
		}`
	)
	core := newEmbeddedServiceFixture(t, config, embeddedCoreFixture{newInstance: func([]byte) (EmbeddedCoreInstance, error) {
		return embeddedInstanceFixture{}, nil
	}})
	db, err := store.Open(filepath.Join(core.paths.DataDir, "test.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	core.store = db
	openWrt := true
	core.dnsmasqSupported = func() bool { return openWrt }
	if err := core.PreserveSelectedCoreConfig(); err != nil {
		t.Fatal(err)
	}
	settings := NewSettingsService(db)
	if err := settings.SetTrafficBypassSettings(&model.TrafficBypassSettings{Rules: []model.TrafficBypassRule{
		{Type: "ip_cidr", Value: "10.20.0.0/16"},
		{Type: "ip_cidr", Value: meshCIDR},
		{Type: "ip_cidr", Value: fakeCIDR},
		{Type: "source_ip_cidr", Value: "fd42:1234:5678:b::/64"},
	}}); err != nil {
		t.Fatal(err)
	}
	for _, explicit := range []bool{true, false} {
		plan, err := core.prepareCoreLaunch(explicit)
		if err != nil {
			t.Fatal(err)
		}
		if !bytes.Equal(plan.snapshot.Data, []byte(config)) {
			t.Fatal("recomputed exclusions changed the applied source configuration")
		}
		var actual struct {
			Inbounds []struct {
				Exclusions []string `json:"route_exclude_address"`
			} `json:"inbounds"`
			Route struct {
				Final string `json:"final"`
			} `json:"route"`
		}
		if err := json.Unmarshal(plan.runtimeData, &actual); err != nil {
			t.Fatal(err)
		}
		if !slices.Equal(actual.Inbounds[0].Exclusions, []string{"fe80::/10", meshCIDR}) ||
			len(actual.Inbounds[1].Exclusions) != 0 || len(actual.Inbounds[2].Exclusions) != 0 ||
			actual.Route.Final != "as-saved" {
			t.Fatalf("unexpected runtime merge: %+v", actual)
		}
	}
	assertUnchanged := func() {
		t.Helper()
		plan, err := core.prepareCoreLaunch(false)
		if err != nil {
			t.Fatal(err)
		}
		if !bytes.Equal(plan.runtimeData, []byte(config)) {
			t.Fatal("unexpected runtime exclusions")
		}
	}
	openWrt = false
	assertUnchanged()
	openWrt = true
	if err := settings.SetTrafficBypassSettings(&model.TrafficBypassSettings{}); err != nil {
		t.Fatal(err)
	}
	assertUnchanged()
	if data, err := os.ReadFile(core.paths.ConfigPath); err != nil || !bytes.Equal(data, []byte(config)) {
		t.Fatal("runtime merge rewrote the user configuration")
	}
}
