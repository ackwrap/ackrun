package service

import (
	"context"
	"testing"
	"time"

	"github.com/sagernet/sing-box/adapter"
	singservice "github.com/sagernet/sing/service"
)

const exitIPWireGuardConfig = `{
	"endpoints":[{"type":"wireguard","tag":"Live-1234","address":["10.0.0.2/32"],
	"private_key":"AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE=",
	"peers":[{"address":"127.0.0.1","port":51820,
	"public_key":"AgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgI=","allowed_ips":["0.0.0.0/0"]}]}]
}`

func TestExitIPWireGuardBorrowsLivePeer(t *testing.T) {
	data := []byte(exitIPWireGuardConfig)
	liveCtx, stopLive := context.WithCancel(t.Context())
	defer stopLive()
	live, err := NewEmbeddedCore().New(liveCtx, data, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer live.Close()
	svc := &SingboxService{embeddedRun: &embeddedRun{instance: live, config: data}, coreStartedAt: time.Now()}

	probeCtx, cancel := context.WithCancel(t.Context())
	defer cancel()
	ctx, probe, err := decodeEmbeddedOptions(probeCtx, data)
	if err != nil {
		t.Fatal(err)
	}
	probe.Endpoints[0].Tag = "Renamed-1234"
	ctx, release, err := svc.prepareExitIPWireGuard(ctx, cancel, probe.Endpoints)
	if err != nil {
		t.Fatal(err)
	}
	defer release()
	if len(svc.wireGuardProbes) != 0 {
		t.Fatal("borrowing a live peer reserved a second WireGuard session")
	}
	registry := singservice.FromContext[adapter.EndpointRegistry](ctx)
	endpoint, err := registry.Create(ctx, nil, nil, "Renamed-1234", "wireguard", probe.Endpoints[0].Options)
	if err != nil {
		t.Fatal(err)
	}
	borrowed := endpoint.(borrowedExitIPWireGuard)
	expected, _ := live.(*embeddedLibraryInstance).Endpoint().Get("Live-1234")
	if borrowed.Outbound != expected || borrowed.Tag() != "Renamed-1234" || len(borrowed.Dependencies()) != 0 {
		t.Fatal("the temporary endpoint did not use the managed peer")
	}

	probe.Endpoints[0].Tag = "Different-5678"
	_, _, err = svc.prepareExitIPWireGuard(ctx, cancel, probe.Endpoints)
	if details := ExitIPFailureDetails(err); details == nil || details.Reason != "wireguard_peer_in_use" {
		t.Fatalf("preparing a second instance with the same WireGuard identity returned %v", err)
	}
	stopLive()
	select {
	case <-probeCtx.Done():
	case <-time.After(time.Second):
		t.Fatal("probe kept borrowing the peer after its owner stopped")
	}
}

func TestExitIPWireGuardReleasesPeerBeforeManagedStart(t *testing.T) {
	svc := new(SingboxService)
	probeCtx, cancel := context.WithCancel(t.Context())
	defer cancel()
	data := []byte(exitIPWireGuardConfig)
	ctx, options, err := decodeEmbeddedOptions(probeCtx, data)
	if err != nil {
		t.Fatal(err)
	}
	_, release, err := svc.prepareExitIPWireGuard(ctx, cancel, options.Endpoints)
	if err != nil {
		t.Fatal(err)
	}
	probeFinished := make(chan struct{})
	go func() {
		<-probeCtx.Done()
		release()
		close(probeFinished)
	}()
	svc.mu.Lock()
	err = svc.closeConflictingWireGuardProbesLocked(data)
	svc.mu.Unlock()
	if err != nil {
		t.Fatal(err)
	}
	select {
	case <-probeFinished:
	case <-time.After(time.Second):
		t.Fatal("the managed start did not cancel the isolated probe")
	}
	if len(svc.wireGuardProbes) != 0 {
		t.Fatal("temporary WireGuard session was not released")
	}
}
