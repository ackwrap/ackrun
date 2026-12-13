//go:build (linux && !android) || windows || (darwin && !ios)

package acktier

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/ackwrap/acktier/pkg/client"
	"github.com/ackwrap/acktier/pkg/types"
	"github.com/gorilla/websocket"
)

// Two SDK nodes use a single private rendezvous network. Acknowledge MQTT
// subscriptions and forward opaque beacons only within this test.
func loopbackRendezvous(t *testing.T) string {
	t.Helper()
	var mu sync.Mutex
	clients := map[*websocket.Conn]bool{}
	upgrader := websocket.Upgrader{Subprotocols: []string{"mqtt"}}
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		conn, err := upgrader.Upgrade(w, r, nil)
		if err != nil {
			return
		}
		defer conn.Close()
		defer func() {
			mu.Lock()
			delete(clients, conn)
			mu.Unlock()
		}()
		for {
			_, frame, err := conn.ReadMessage()
			if err != nil || len(frame) < 2 {
				return
			}
			mu.Lock()
			switch frame[0] >> 4 {
			case 1:
				err = conn.WriteMessage(websocket.BinaryMessage, []byte{0x20, 2, 0, 0})
			case 8:
				i := 2
				for frame[i-1]&0x80 != 0 {
					i++
				}
				ack := []byte{0x90, 2, frame[i], frame[i+1]}
				for i += 2; i < len(frame); {
					i += 3 + int(frame[i])*256 + int(frame[i+1])
					ack = append(ack, 0)
					ack[1]++
				}
				err = conn.WriteMessage(websocket.BinaryMessage, ack)
				clients[conn] = true
			case 3:
				for peer := range clients {
					if peer != conn {
						_ = peer.WriteMessage(websocket.BinaryMessage, frame)
					}
				}
			case 12:
				err = conn.WriteMessage(websocket.BinaryMessage, []byte{0xd0, 0})
			}
			mu.Unlock()
			if err != nil {
				return
			}
		}
	}))
	t.Cleanup(server.Close)
	return "ws" + strings.TrimPrefix(server.URL, "http") + "/mqtt"
}

func TestAckTierP2PIdentityAndApproval(t *testing.T) {
	relay := loopbackRendezvous(t)
	dir := t.TempDir()
	open := func(name string, start P2PStart) *Manager {
		t.Helper()
		cfg := client.NodeConfig{TUNMode: client.TUNMemory, UDPListenAddr: "127.0.0.1:0", StatePath: filepath.Join(dir, name+".json")}
		node, err := client.NewNode(cfg)
		if err != nil {
			t.Fatal("could not initialize test node")
		}
		m := &Manager{session: &meshSession{node: node, close: node.Close, hostname: name, p2p: true}}
		t.Cleanup(func() { _ = m.Stop() })
		ctx, cancel := context.WithTimeout(t.Context(), 5*time.Second)
		defer cancel()
		if err := start.start(ctx, node, name); err != nil {
			t.Fatalf("%s failed: %v", name, err)
		}
		return m
	}
	admin := open("admin", P2PStart{Init: &client.DecentralizedInitRequest{Relays: []string{relay}, AutoIPv6: true}})
	first := admin.Status()
	if first.Status != "running" || first.P2P == nil || !first.P2P.IsAdmin || first.IPv4 == "" || first.IPv6 == "" {
		t.Fatal("missing P2P administrator identity or addresses")
	}
	if err := admin.Stop(); err != nil {
		t.Fatal(err)
	}
	admin = open("admin", P2PStart{})
	if current := admin.Status().P2P; current == nil || current.NetworkID != first.P2P.NetworkID {
		t.Fatal("resume changed the network")
	}
	node, err := admin.P2PAdmin()
	if err != nil {
		t.Fatal(err)
	}
	invite, err := node.CreateDecentralizedInvite(time.Minute, false)
	if err != nil {
		t.Fatal("could not create invitation")
	}
	member := open("member", P2PStart{Join: &client.DecentralizedJoinRequest{Invite: invite.URI}})
	if !member.Status().AwaitingAuthorization || member.Overview().Mesh != nil {
		t.Fatal("pending node must not expose a mesh")
	}
	if _, err := member.P2PAdmin(); err != ErrP2PAdmin {
		t.Fatal("member received admin access")
	}
	wait := func(ready func() bool, label string) {
		t.Helper()
		deadline := time.Now().Add(8 * time.Second)
		for !ready() {
			if time.Now().After(deadline) {
				t.Fatal(label)
			}
			time.Sleep(25 * time.Millisecond)
		}
	}
	wait(func() bool { return len(admin.Status().P2P.PendingJoins) == 1 }, "missing pending join")
	for _, snapshot := range []any{admin.Status(), admin.Overview()} {
		data, err := json.Marshal(snapshot)
		if err != nil || bytes.Contains(data, []byte(invite.JoinCode)) || bytes.Contains(data, []byte(`"joinCode"`)) {
			t.Fatal("invitation leaked into status")
		}
	}
	key, err := types.ParsePublicKey(admin.Status().P2P.PendingJoins[0].NodeKey)
	if err != nil || node.ApproveDecentralizedJoin(key) != nil {
		t.Fatal("failed to approve pending node")
	}
	wait(func() bool { return member.Status().Status == "running" }, "member did not receive authorization")
	if err := node.RevokeDecentralizedMember(key); err != nil {
		t.Fatal("failed to revoke member")
	}
	const passphrase = "synthetic recovery test only"
	recovery, err := node.ExportDecentralizedRecovery(passphrase)
	if err != nil || !json.Valid(recovery) {
		t.Fatal("could not export encrypted recovery")
	}
	_ = admin.Stop()
	restored := open("restored", P2PStart{Recovery: &client.DecentralizedRecoveryImportRequest{
		Recovery: recovery, Passphrase: passphrase, Relays: []string{relay}, MinVersion: 7,
	}})
	if got := restored.Status().P2P; got == nil || !got.IsAdmin || got.NetworkID != first.P2P.NetworkID || got.PolicyVersion < 7 {
		t.Fatal("recovery did not restore administrative identity")
	}
}
