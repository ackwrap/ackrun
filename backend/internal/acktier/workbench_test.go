//go:build (linux && !android) || windows || (darwin && !ios)

package acktier

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"path/filepath"
	"testing"

	"github.com/ackwrap/acktier/pkg/client"
	"github.com/ackwrap/acktier/pkg/types"
)

func TestPeerRelayPathSurvivesSessionRestart(t *testing.T) {
	peer := func(id types.NodeID, name, address string) types.PeerNode {
		t.Helper()
		key, err := types.GeneratePrivateKey()
		if err != nil {
			t.Fatal(err)
		}
		return types.PeerNode{ID: id, Name: name, NodeKey: key.Public(), Online: true, IPv4: netip.MustParseAddr(address)}
	}
	relay, target := peer(2, "relay", "100.64.0.2"), peer(3, "target", "100.64.0.3")
	relay.CanRelay, relay.MeshSourceRoute = true, true
	center := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/api/v1/node/register" {
			http.NotFound(w, r)
			return
		}
		var req types.RegisterRequest
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			http.Error(w, "invalid registration", http.StatusBadRequest)
			return
		}
		_ = json.NewEncoder(w).Encode(types.RegisterResponse{
			NodeToken: "fixture-token",
			NetMap: types.NetMap{
				Revision: 1,
				Self:     types.PeerNode{ID: 1, Name: "origin", NodeKey: req.NodeKey, IPv4: netip.MustParseAddr("100.64.0.1")},
				Peers:    []types.PeerNode{relay, target},
			},
		})
	}))
	defer center.Close()

	cfg := client.NodeConfig{
		StatePath: filepath.Join(t.TempDir(), "node.json"), TUNMode: client.TUNMemory, UDPListenAddr: "127.0.0.1:0",
	}
	manager := &Manager{}
	reopen := func() {
		t.Helper()
		node, err := client.NewNode(cfg)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := node.Up(t.Context(), client.UpOptions{ServerURL: center.URL, Hostname: "origin"}); err != nil {
			_ = node.Close()
			t.Fatal(err)
		}
		manager.session = &meshSession{node: node, close: node.Close}
	}
	reopen()
	defer manager.Stop()

	hops := []types.PeerRelayHopSpec{
		{Peer: relay.NodeKey.String(), Protocol: types.ProtoUDP},
		{Peer: target.NodeKey.String(), Protocol: types.ProtoTCP},
	}
	if err := manager.SetPeerRelay(target.NodeKey.String(), relay.NodeKey.String(), hops); err != nil {
		t.Fatal(err)
	}
	if err := manager.Stop(); err != nil {
		t.Fatal(err)
	}
	reopen()

	overview := manager.Overview()
	if overview.Status == nil || !overview.Status.NetworkAuthorized {
		t.Fatal("reopened node is not authorized")
	}
	for _, node := range overview.Status.Peers {
		if node.NodePublicKey != target.NodeKey.String() {
			continue
		}
		if got := node.PeerRelayHops; len(got) != 2 || got[0].Peer != hops[0].Peer || got[0].Protocol != "udp" ||
			got[1].Peer != hops[1].Peer || got[1].Protocol != "tcp" {
			t.Fatalf("reopened node lost hop settings: %+v", got)
		}
		return
	}
	t.Fatal("target missing from the reopened node's overview")
}
