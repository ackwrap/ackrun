package service

import (
	"context"
	"crypto/ecdh"
	"encoding/base64"
	"encoding/json"
	"errors"
	"slices"
	"strings"
	"time"

	"github.com/sagernet/sing-box/adapter"
	C "github.com/sagernet/sing-box/constant"
	"github.com/sagernet/sing-box/log"
	"github.com/sagernet/sing-box/option"
	singservice "github.com/sagernet/sing/service"
)

type wireGuardExitIPPeer struct {
	local, remote [32]byte
}

type wireGuardExitIPProbeRun struct {
	peers  []wireGuardExitIPPeer
	cancel context.CancelFunc
	done   chan struct{}
}

// Authenticated packets from a second socket can move the peer's return
// traffic away from the managed core. Borrow a matching live endpoint instead.
func (svc *SingboxService) prepareExitIPWireGuard(ctx context.Context, cancel context.CancelFunc, endpoints []option.Endpoint) (context.Context, func(), error) {
	svc.mu.Lock()
	defer svc.mu.Unlock()
	if svc.closing.Load() {
		return ctx, nil, nodeExitIPCoreUnavailable(ErrCoreNotReady)
	}
	var configured map[string][]wireGuardExitIPPeer
	var live *embeddedLibraryInstance
	if run := svc.embeddedRun; run != nil {
		var err error
		configured, err = wireGuardExitIPPeersFromConfig(run.config)
		if err != nil {
			return ctx, nil, exitIPProbeSetupError(ctx, "probe_config", "Unable to check running WireGuard peer", err)
		}
		if svc.readyEmbeddedRunLocked() == run {
			live, _ = run.instance.(*embeddedLibraryInstance)
		}
	}
	borrowed := map[string]adapter.Endpoint{}
	var newPeers []wireGuardExitIPPeer
	for _, endpoint := range endpoints {
		options := endpoint.Options.(*option.WireGuardEndpointOptions)
		peers, err := wireGuardExitIPPeers(options)
		if err != nil {
			return ctx, nil, exitIPProbeSetupError(ctx, "probe_config", "WireGuard Node Key Configuration Invalid", err)
		}
		activeTag, conflict := matchExitIPWireGuard(endpoint.Tag, peers, configured)
		if !conflict {
			newPeers = append(newPeers, peers...)
			continue
		}
		if live != nil && activeTag != "" {
			if outbound, ok := live.Endpoint().Get(activeTag); ok {
				borrowed[endpoint.Tag] = outbound
				continue
			}
		}
		return ctx, nil, wireGuardExitIPBusy("The core in operation is already occupying the WireGuard peer, unable to create an independent detection tunnel")
	}
	for probe := range svc.wireGuardProbes {
		if wireGuardExitIPPeersOverlap(probe.peers, newPeers) {
			return ctx, nil, wireGuardExitIPBusy("The WireGuard peer is in the process of export IP detection.")
		}
	}
	releaseBorrowed := func() {}
	if len(borrowed) > 0 {
		registry := exitIPWireGuardRegistry{
			EndpointRegistry: singservice.FromContext[adapter.EndpointRegistry](ctx),
			borrowed:         borrowed,
		}
		ctx = singservice.ContextWith[adapter.EndpointRegistry](ctx, registry)
		stop := context.AfterFunc(live.ctx, cancel)
		releaseBorrowed = func() { stop() }
	}
	if len(newPeers) == 0 {
		return ctx, releaseBorrowed, nil
	}
	probe := &wireGuardExitIPProbeRun{peers: newPeers, cancel: cancel, done: make(chan struct{})}
	if svc.wireGuardProbes == nil {
		svc.wireGuardProbes = make(map[*wireGuardExitIPProbeRun]struct{})
	}
	svc.wireGuardProbes[probe] = struct{}{}
	return ctx, func() {
		releaseBorrowed()
		close(probe.done)
		svc.mu.Lock()
		delete(svc.wireGuardProbes, probe)
		svc.mu.Unlock()
	}, nil
}

// The caller holds mu through publishing the new managed run. The probe
// signals its cleanup before acquiring mu to unregister itself.
func (svc *SingboxService) closeConflictingWireGuardProbesLocked(config []byte) error {
	if len(svc.wireGuardProbes) == 0 {
		return nil
	}
	endpoints, err := wireGuardExitIPPeersFromConfig(config)
	if err != nil {
		return errors.New("Unable to check WireGuard peer in the new configuration")
	}
	var closing []*wireGuardExitIPProbeRun
	for probe := range svc.wireGuardProbes {
		for _, peers := range endpoints {
			if wireGuardExitIPPeersOverlap(probe.peers, peers) {
				probe.cancel()
				closing = append(closing, probe)
				break
			}
		}
	}
	if len(closing) == 0 {
		return nil
	}
	timeout := time.NewTimer(embeddedCloseTimeout)
	defer timeout.Stop()
	for _, probe := range closing {
		select {
		case <-probe.done:
		case <-timeout.C:
			return errors.New("Waiting for WireGuard to exit IP detection off timeout")
		}
	}
	return nil
}

func wireGuardExitIPPeersFromConfig(data []byte) (map[string][]wireGuardExitIPPeer, error) {
	var config struct {
		Endpoints []json.RawMessage
	}
	if err := json.Unmarshal(data, &config); err != nil {
		return nil, err
	}
	result := make(map[string][]wireGuardExitIPPeer)
	for _, entry := range config.Endpoints {
		var header struct{ Type, Tag string }
		if err := json.Unmarshal(entry, &header); err != nil {
			return nil, err
		}
		if header.Type != C.TypeWireGuard {
			continue
		}
		var options option.WireGuardEndpointOptions
		if err := json.Unmarshal(entry, &options); err != nil {
			return nil, err
		}
		peers, err := wireGuardExitIPPeers(&options)
		if err != nil {
			return nil, err
		}
		result[header.Tag] = peers
	}
	return result, nil
}

func wireGuardExitIPPeers(options *option.WireGuardEndpointOptions) ([]wireGuardExitIPPeer, error) {
	key, err := base64.StdEncoding.DecodeString(options.PrivateKey)
	if err != nil {
		return nil, err
	}
	privateKey, err := ecdh.X25519().NewPrivateKey(key)
	if err != nil {
		return nil, err
	}
	local := [32]byte(privateKey.PublicKey().Bytes())
	peers := make([]wireGuardExitIPPeer, 0, len(options.Peers))
	for _, peer := range options.Peers {
		remote, err := base64.StdEncoding.DecodeString(peer.PublicKey)
		if err != nil || len(remote) != 32 {
			return nil, errors.New("invalid WireGuard peer public key")
		}
		peers = append(peers, wireGuardExitIPPeer{local, [32]byte(remote)})
	}
	return peers, nil
}

func matchExitIPWireGuard(tag string, peers []wireGuardExitIPPeer, configured map[string][]wireGuardExitIPPeer) (string, bool) {
	uidStart := strings.LastIndexByte(tag, '-')
	conflict := false
	for activeTag, activePeers := range configured {
		if !wireGuardExitIPPeersOverlap(peers, activePeers) {
			continue
		}
		conflict = true
		if activeTag == tag || uidStart >= 0 && strings.HasSuffix(activeTag, tag[uidStart:]) {
			if slices.Equal(peers, activePeers) {
				return activeTag, true
			}
		}
	}
	return "", conflict
}

func wireGuardExitIPPeersOverlap(a, b []wireGuardExitIPPeer) bool {
	for _, peer := range a {
		if slices.Contains(b, peer) {
			return true
		}
	}
	return false
}

func wireGuardExitIPBusy(message string) error {
	return newNodeExitIPFailure("core_api", "wireguard_peer_in_use", message, 0, 0, nil)
}

type exitIPWireGuardRegistry struct {
	adapter.EndpointRegistry
	borrowed map[string]adapter.Endpoint
}

func (r exitIPWireGuardRegistry) Create(ctx context.Context, router adapter.Router, logger log.ContextLogger, tag, endpointType string, options any) (adapter.Endpoint, error) {
	if endpoint, ok := r.borrowed[tag]; ok {
		return borrowedExitIPWireGuard{Outbound: endpoint, tag: tag}, nil
	}
	return r.EndpointRegistry.Create(ctx, router, logger, tag, endpointType, options)
}

// The temporary scope owns the probe's connections only. The managed core
// retains ownership of the underlying endpoint and its dependencies.
type borrowedExitIPWireGuard struct {
	adapter.Outbound
	tag string
}

func (endpoint borrowedExitIPWireGuard) Tag() string   { return endpoint.tag }
func (borrowedExitIPWireGuard) Dependencies() []string { return nil }
func (borrowedExitIPWireGuard) IsEndpoint()            {}
func (borrowedExitIPWireGuard) Start(adapter.StartStage, *adapter.Scope) error {
	return nil
}
