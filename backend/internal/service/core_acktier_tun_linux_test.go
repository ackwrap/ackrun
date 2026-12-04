//go:build linux && with_gvisor

package service

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"os"
	"os/exec"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/ackwrap/acktier/pkg/acknet"
	"github.com/ackwrap/acktier/pkg/types"

	"github.com/ackwrap/ackrun/internal/acktier"
	"github.com/ackwrap/ackrun/internal/paths"
)

// Run with ACKWRAP_ACKTIER_TUN_TEST=1 in a disposable Linux network namespace.
func TestAckTierIndependentTUNRestart(t *testing.T) {
	if os.Getenv("ACKWRAP_ACKTIER_TUN_TEST") != "1" {
		t.Skip("requires root, TUN, ip, nft and a disposable network namespace")
	}
	self, err := os.Readlink("/proc/self/ns/net")
	if err != nil {
		t.Fatal(err)
	}
	host, err := os.Readlink("/proc/1/ns/net")
	if err != nil || self == host {
		t.Fatal("refusing to alter the host network namespace")
	}
	run := func(name string, args ...string) {
		t.Helper()
		if result, err := exec.Command(name, args...).CombinedOutput(); err != nil {
			t.Fatalf("%s %v: %v %s", name, args, err, result)
		}
	}
	run("ip", "link", "set", "lo", "up")
	run("ip", "link", "add", "test-uplink", "type", "dummy")
	run("ip", "link", "set", "test-uplink", "up")
	run("ip", "addr", "add", "192.168.250.1/24", "dev", "test-uplink")
	run("ip", "route", "add", "default", "via", "192.168.250.254")

	ctx := t.Context()
	control := testAckTierControl(t)
	peerTransport, err := net.ListenPacket("udp4", "192.168.250.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = peerTransport.Close() })
	peer := &acknet.Server{
		Hostname: "peer", ControlURL: control.URL, CustomUDPConn: peerTransport, DisableDefaultBind: true,
	}
	t.Cleanup(func() { _ = peer.Close() })
	joinCtx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	peerMap, err := peer.Up(joinCtx)
	if err != nil {
		t.Fatal(err)
	}

	const proxyTUN = `{"type":"tun","tag":"tun-in","interface_name":"tun0","address":["172.31.255.1/30","fdfe:dcba:9875::1/126"],"auto_route":true,"auto_redirect":true,"strict_route":true,"stack":"system"}`
	const mixed = `{"type":"mixed","tag":"mixed-in","listen":"127.0.0.1","listen_port":38885}`
	var core EmbeddedCoreInstance
	t.Cleanup(func() {
		if core != nil {
			_ = core.Close()
		}
	})
	startCore := func(inbounds string) {
		t.Helper()
		config := fmt.Sprintf(`{
			"log":{"disabled":true},
			"inbounds":[%s],
			"outbounds":[{"type":"direct","tag":"direct"}],
			"route":{"auto_detect_interface":true,"final":"direct"}
		}`, inbounds)
		var err error
		core, err = NewEmbeddedCore().New(ctx, []byte(config), nil)
		if err != nil {
			t.Fatal(err)
		}
		if err := core.Start(); err != nil {
			t.Fatal(err)
		}
	}
	stopCore := func() {
		t.Helper()
		if err := core.Close(); err != nil {
			t.Fatal(err)
		}
		core = nil
		if _, err := net.InterfaceByName("tun0"); err == nil {
			t.Fatal("sing-box TUN survived core close")
		}
	}
	interfaceIndex := func(name string) int {
		t.Helper()
		iface, err := net.InterfaceByName(name)
		if err != nil {
			t.Fatal(err)
		}
		return iface.Index
	}

	p := &paths.Paths{DataDir: t.TempDir()}
	svc := NewSingboxService(p, nil, nil, nil)
	t.Cleanup(func() { _ = svc.StopAckTier() })
	startCore(proxyTUN)
	firstCoreIndex := interfaceIndex("tun0")
	if status := svc.AckTierStatus(); status.Status != "stopped" {
		t.Fatalf("starting sing-box changed the AckTier state: %+v", status)
	}
	status, err := svc.StartAckTier(joinCtx, acktier.Config{
		ServerURL: control.URL, Hostname: "desktop", UDPListen: "0.0.0.0:0",
	})
	if err != nil {
		t.Fatal(err)
	}
	if status.Status != "running" || status.Mode != "standalone" || status.InterfaceName != acktier.InterfaceName {
		t.Fatalf("unexpected AckTier status: %+v", status)
	}
	meshIndex := interfaceIndex(acktier.InterfaceName)
	if meshIndex == firstCoreIndex {
		t.Fatal("AckTier reused the sing-box TUN")
	}
	if _, err := peer.Resolve(joinCtx, "desktop"); err != nil {
		t.Fatal(err)
	}
	resolved, err := svc.AckTierLookupDNS("peer")
	if err != nil || resolved.IPv4 != peerMap.Self.IPv4.String() {
		t.Fatalf("AckTier DNS lookup did not return the peer: %+v, %v", resolved, err)
	}

	echoConnections := make([]net.Conn, 0, 2)
	for _, address := range []netip.Addr{peerMap.Self.IPv4, peerMap.Self.IPv6} {
		listener, err := peer.Listen("tcp", netip.AddrPortFrom(address, 0).String())
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { _ = listener.Close() })
		go func() {
			conn, err := listener.Accept()
			if err == nil {
				defer conn.Close()
				_, _ = io.Copy(conn, conn)
			}
		}()
		dialer := net.Dialer{Timeout: 5 * time.Second}
		_, port, err := net.SplitHostPort(listener.Addr().String())
		if err != nil {
			t.Fatal(err)
		}
		conn, err := dialer.DialContext(ctx, "tcp", net.JoinHostPort(address.String(), port))
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { _ = conn.Close() })
		echoConnections = append(echoConnections, conn)
	}

	exchange := func(message string) {
		t.Helper()
		for _, conn := range echoConnections {
			if err := conn.SetDeadline(time.Now().Add(3 * time.Second)); err != nil {
				t.Fatal(err)
			}
			if _, err := io.WriteString(conn, message); err != nil {
				t.Fatalf("%s write: %v", message, err)
			}
			buf := make([]byte, len(message))
			if _, err := io.ReadFull(conn, buf); err != nil || string(buf) != message {
				t.Fatalf("%s read: %v", message, err)
			}
		}
		route, err := exec.Command("ip", "route", "get", "192.168.250.2").CombinedOutput()
		if err != nil || !strings.Contains(string(route), "dev test-uplink ") {
			t.Fatalf("the peer's overlapping subnet replaced a LAN route: %v %s", err, route)
		}
		if svc.AckTierStatus() != status || interfaceIndex(acktier.InterfaceName) != meshIndex {
			t.Fatal("core lifecycle changed the mesh adapter or session")
		}
		overview := svc.AckTierOverview()
		if !overview.DaemonRunning || overview.Status == nil || !overview.Status.NetworkAuthorized {
			t.Fatal("AckTier workbench did not report an authorized mesh")
		}
		if overview.Status.ExitNode != "" || overview.Status.ExitSystemRoutes {
			t.Fatal("AckTier selected a peer as the system exit")
		}
		if overview.Status.ActiveProtocols[types.ProtoUDP] == "" {
			t.Fatal("AckTier workbench did not report its UDP listening port")
		}
		peers := overview.Status.Peers
		if len(peers) != 1 || peers[0].Name != "peer" ||
			peers[0].IPv4 != peerMap.Self.IPv4.String() || peers[0].IPv6 != peerMap.Self.IPv6.String() ||
			peers[0].DirectAddr != "" {
			t.Fatal("AckTier workbench did not report the expected mesh member and redacted endpoint")
		}
	}
	exchange("while the first core runs")

	firewall := exec.Command("nft", "-f", "-")
	firewall.Stdin = strings.NewReader(transitionGuardRules(false, nil))
	if result, err := firewall.CombinedOutput(); err != nil {
		t.Fatalf("install transition guard: %v %s", err, result)
	}
	t.Cleanup(func() { _ = exec.Command("nft", "delete", "table", "inet", transitionGuardTable).Run() })
	stopCore()
	exchange("while the core is down and the transition guard is active")
	startCore(proxyTUN + "," + mixed)
	if interfaceIndex("tun0") == firstCoreIndex {
		t.Fatal("the proxy TUN was not replaced")
	}
	exchange("after the core restarted in TUN + Mixed")
	run("nft", "delete", "table", "inet", transitionGuardTable)

	// The fixture center also permits the peer to use Ackwrap as its exit.
	// Use an unassigned test IP in this namespace as the exit destination.
	const exitTarget = "192.0.2.9"
	run("ip", "route", "add", "local", exitTarget+"/32", "dev", "lo", "table", "local")
	listener, err := net.Listen("tcp", exitTarget+":0")
	if err != nil {
		t.Fatal(err)
	}
	target := &http.Server{Handler: http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		_, _ = io.WriteString(w, "via Ackwrap exit")
	})}
	t.Cleanup(func() { _ = target.Close() })
	go func() { _ = target.Serve(listener) }()
	if err := peer.Node().SetExitNode("desktop"); err != nil {
		t.Fatalf("the peer could not select Ackwrap as its authorized exit: %v", err)
	}
	exitClient := peer.HTTPClient()
	exitClient.Timeout = 5 * time.Second
	t.Cleanup(exitClient.CloseIdleConnections)
	response, err := exitClient.Get("http://" + listener.Addr().String())
	if err != nil {
		t.Fatalf("request through the Ackwrap exit: %v", err)
	}
	body, err := io.ReadAll(response.Body)
	_ = response.Body.Close()
	if err != nil || response.StatusCode != http.StatusOK || string(body) != "via Ackwrap exit" {
		t.Fatalf("unexpected response from the Ackwrap exit: HTTP %d, %v", response.StatusCode, err)
	}
	if err := peer.Node().SetExitNode(""); err != nil {
		t.Fatal(err)
	}
	exchange("after serving as the peer's exit")

	stopCore()
	startCore(mixed)
	exchange("in Mixed mode")
	stopCore()
	exchange("without the core")

	for _, family := range []string{"-4", "-6"} {
		routes, err := exec.Command("ip", family, "route", "show", "default", "dev", acktier.InterfaceName).CombinedOutput()
		if err != nil || len(routes) != 0 {
			t.Fatalf("the AckTier interface gained a default route: %v %s", err, routes)
		}
	}
	startCore(proxyTUN)
	if err := svc.StopAckTier(); err != nil {
		t.Fatal(err)
	}
	if _, err := net.InterfaceByName(acktier.InterfaceName); err == nil || svc.AckTierStatus().Status != "stopped" {
		t.Fatal("stopping AckTier did not release its interface")
	}
	_ = interfaceIndex("tun0")
}

func testAckTierControl(t *testing.T) *httptest.Server {
	t.Helper()
	peers := map[string]types.PeerNode{
		"desktop": {
			ID: 1, Name: "desktop", Online: true,
			IPv4: netip.MustParseAddr("100.64.0.2"), IPv6: netip.MustParseAddr("fd7a:115c:a1e0::2"),
			ApprovedRoutes: []netip.Prefix{netip.MustParsePrefix("0.0.0.0/0")},
		},
		"peer": {
			ID: 2, Name: "peer", Online: true,
			ApprovedRoutes: []netip.Prefix{
				netip.MustParsePrefix("192.168.250.0/24"),
				netip.MustParsePrefix("0.0.0.0/0"),
				netip.MustParsePrefix("::/0"),
			},
			IPv4: netip.MustParseAddr("100.64.0.3"), IPv6: netip.MustParseAddr("fd7a:115c:a1e0::3"),
		},
	}
	var mu sync.Mutex
	var notify sync.Once
	registered := make(chan struct{})
	getMap := func(name string, revision uint64) types.NetMap {
		nm := types.NetMap{Revision: revision, Self: peers[name]}
		for other, peer := range peers {
			if other != name && peer.NodeKey != (types.PublicKey{}) {
				nm.Peers = append(nm.Peers, peer)
			}
		}
		return nm
	}
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/api/v1/node/register":
			var req types.RegisterRequest
			if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
				http.Error(w, "invalid synthetic registration", http.StatusBadRequest)
				return
			}
			if req.Hostname == "desktop" && len(req.AdvertisedRoutes) != 0 {
				http.Error(w, "embedded node must not advertise routes", http.StatusBadRequest)
				return
			}
			mu.Lock()
			defer mu.Unlock()
			self, ok := peers[req.Hostname]
			if !ok {
				http.NotFound(w, r)
				return
			}
			self.NodeKey, self.MachineKey = req.NodeKey, req.MachineKey
			self.Endpoints = []types.Endpoint{{
				Proto: types.ProtoUDP,
				Addr:  netip.AddrPortFrom(netip.MustParseAddr("192.168.250.1"), req.TransportPorts[types.ProtoUDP]).String(),
			}}
			peers[req.Hostname] = self
			nm := getMap(req.Hostname, 1)
			if len(nm.Peers) == 1 {
				notify.Do(func() { close(registered) })
			}
			_ = json.NewEncoder(w).Encode(types.RegisterResponse{NodeToken: "test-token", NetMap: nm})
		case "/api/v1/node/map/stream":
			w.WriteHeader(http.StatusOK)
			w.(http.Flusher).Flush()
			select {
			case <-registered:
			case <-r.Context().Done():
				return
			}
			mu.Lock()
			for name, self := range peers {
				if self.NodeKey.String() == r.URL.Query().Get("nodeKey") {
					nm := getMap(name, 2)
					_ = json.NewEncoder(w).Encode(types.MapStreamEvent{Type: "netmap", NetMap: &nm})
					break
				}
			}
			mu.Unlock()
			w.(http.Flusher).Flush()
			<-r.Context().Done()
		case "/api/v1/node/heartbeat":
			w.WriteHeader(http.StatusNoContent)
		default:
			http.NotFound(w, r)
		}
	}))
	t.Cleanup(server.Close)
	return server
}
