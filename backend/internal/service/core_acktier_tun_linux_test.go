//go:build linux && with_gvisor

package service

import (
	"context"
	"crypto/ed25519"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"

	"github.com/ackwrap/acktier/pkg/acknet"
	"github.com/ackwrap/acktier/pkg/client"
	"github.com/ackwrap/acktier/pkg/types"
	"golang.org/x/sys/unix"

	"github.com/ackwrap/ackrun/internal/acktier"
	"github.com/ackwrap/ackrun/internal/paths"
)

func TestAckTierExitRule(t *testing.T) {
	for line, want := range map[string]bool{
		"10522: not from all fwmark 0x40000/0x40000 unreachable proto bgp":  true,
		"10522: not from all fwmark 0x40000/0x40000 unreachable proto 186":  true,
		"10522: not from all fwmark 0x40000/0x40000 unreachable":            true,
		"10522: not from all fwmark 0x40000/0x40000 unreachable proto 99":   false,
		"10522: from all fwmark 0x40000/0x40000 unreachable proto bgp":      false,
		"10522: not from all fwmark 0x40000/0x40000 lookup 52390 proto bgp": false,
		"10520: not from all fwmark 0x40000/0x40000 lookup 52390 proto bgp": false,
	} {
		if parseIPRuleSnapshot(line).ackTierExit() != want {
			t.Errorf("wrong exit classification: %s", line)
		}
	}
}

type exitDuringTUNStart struct {
	*embeddedLibraryInstance
	before func()
}

func (in *exitDuringTUNStart) Start() error {
	in.before()
	return in.embeddedLibraryInstance.Start()
}

func TestAckTierExitStartup(t *testing.T) {
	if os.Getenv("ACKWRAP_ACKTIER_TUN_TEST") != "1" {
		t.Skip("requires a disposable Linux network namespace")
	}
	self, err := os.Readlink("/proc/self/ns/net")
	if err != nil {
		t.Fatal(err)
	}
	host, err := os.Readlink("/proc/1/ns/net")
	if err != nil || self == host {
		t.Fatal("refusing to alter the host network namespace")
	}
	flush := flushSystemDNS
	flushSystemDNS = func() error { return nil }
	t.Cleanup(func() { flushSystemDNS = flush })
	ip := func(args string) {
		t.Helper()
		if result, err := exec.Command("ip", strings.Fields(args)...).CombinedOutput(); err != nil {
			t.Fatalf("ip %s: %v %s", args, err, result)
		}
	}
	ip("link set lo up")
	ip("link add uplink type dummy")
	t.Cleanup(func() { ip("link del uplink") })
	ip("addr add 192.0.2.1/24 dev uplink")
	ip("link set uplink up")
	ip("route add default via 192.0.2.254")
	ip("link add acktier0 type dummy")
	t.Cleanup(func() { ip("link del acktier0") })
	ip("link set acktier0 up")
	ip("route add 100.64.0.0/10 dev acktier0 table 52390")
	ip("rule add pref 10520 not fwmark 0x40000/0x40000 lookup 52390 protocol 186")
	t.Cleanup(func() { ip("rule del pref 10520") })
	ip("rule add pref 10521 fwmark 0x40000/0x40000 lookup main protocol 186")
	t.Cleanup(func() { ip("rule del pref 10521") })
	const guard = "rule add pref 10522 not fwmark 0x40000/0x40000 unreachable protocol 186"
	ip(guard)
	ip("-6 " + guard)
	ip("route add default dev acktier0 table 52390 proto 186")
	t.Run("mixed-only", func(t *testing.T) {
		const mixed = `{"log":{"disabled":true},"inbounds":[{"type":"mixed","listen":"127.0.0.1","listen_port":38886}],"outbounds":[{"type":"direct"}]}`
		svc := newEmbeddedServiceFixture(t, mixed, NewEmbeddedCore())
		if err := svc.PreserveSelectedCoreConfig(); err != nil {
			t.Fatal(err)
		}
		if err := svc.StartIfConfigured(true); err != nil {
			t.Fatal(err)
		}
		if _, _, port := svc.embeddedRuntimeStatus(); port != 38886 {
			t.Fatal("non-routing proxy was deferred")
		}
		if _, err := svc.Stop(); err != nil {
			t.Fatal(err)
		}
	})
	const config = `{"log":{"disabled":true},"inbounds":[
		{"type":"tun","tag":"tun-in","interface_name":"tun0","address":["198.51.100.1/30"],"auto_route":true,"auto_redirect":true,"strict_route":true,"stack":"system","dns_mode":"disabled"},
		{"type":"mixed","tag":"mixed-in","listen":"127.0.0.1","listen_port":38885}],
		"outbounds":[{"type":"direct","tag":"direct"}],"route":{"auto_detect_interface":true,"final":"direct"}}`
	svc := newEmbeddedServiceFixture(t, config, NewEmbeddedCore())
	svc.transitionGuard = newCoreTransitionGuard(svc.paths)
	t.Cleanup(func() { _, _ = svc.Shutdown() })
	if err := svc.PreserveSelectedCoreConfig(); err != nil {
		t.Fatal(err)
	}
	if err := svc.StartIfConfigured(true); err != nil || svc.IsRunning() {
		t.Fatalf("should wait for the exit: %v", err)
	}
	if _, err := svc.Start(); !errors.Is(err, errAckTierExit) {
		t.Fatalf("manual start should explain the conflict: %v", err)
	}
	if err := exec.Command("nft", "list", "table", "inet", transitionGuardTable).Run(); err == nil {
		t.Fatal("waiting for the exit blocked the existing connection")
	}
	if err := checkAckTierExit(); !errors.Is(err, errAckTierExit) {
		t.Fatal("external exit protection was lost")
	}
	ip("route del default table 52390")
	ip("rule del pref 10522")
	if err := checkAckTierExit(); !errors.Is(err, errAckTierExit) {
		t.Fatal("IPv6 exit protection ignored")
	}
	ip("-6 rule del pref 10522")
	wait := func(svc *SingboxService, running bool) {
		t.Helper()
		deadline := time.Now().Add(12 * time.Second)
		for {
			status, _, port := svc.embeddedRuntimeStatus()
			if running && port == 38885 || !running && !svc.IsRunning() {
				return
			}
			if time.Now().After(deadline) {
				svc.mu.Lock()
				defer svc.mu.Unlock()
				t.Fatalf("automatic handover failed: %s %s", status, svc.lastError)
			}
			time.Sleep(50 * time.Millisecond)
		}
	}
	wait(svc, true)
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		_, _ = io.WriteString(w, "recovered")
	}))
	defer server.Close()
	proxy := &url.URL{Scheme: "http", Host: "127.0.0.1:38885"}
	c := http.Client{Transport: &http.Transport{Proxy: http.ProxyURL(proxy)}, Timeout: 3 * time.Second}
	defer c.CloseIdleConnections()
	resp, err := c.Get(server.URL)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	if body, err := io.ReadAll(resp.Body); err != nil || string(body) != "recovered" {
		t.Fatalf("proxy exchange failed: %v %q", err, body)
	}
	// Reverse order: the standalone daemon finishes after Ackwrap.
	ip(guard)
	ip("-6 " + guard)
	if ackTierExitReady() {
		t.Fatal("kill switch alone should not stop a working proxy")
	}
	before, err := net.InterfaceByName("tun0")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := svc.Restart(); !errors.Is(err, errAckTierExit) {
		t.Fatalf("restart should reject the competing exit before stopping TUN: %v", err)
	}
	if after, err := net.InterfaceByName("tun0"); err != nil || after.Index != before.Index || !svc.IsRunning() {
		t.Fatal("rejected restart disrupted the active TUN")
	}
	if exec.Command("nft", "list", "table", "inet", transitionGuardTable).Run() == nil {
		t.Fatal("rejected restart armed the transition guard")
	}
	ip("route add default dev acktier0 table 52390 proto 186")
	if !ackTierExitReady() {
		t.Fatal("AckTier exit not recognized")
	}
	wait(svc, false)
	if _, err := svc.Stop(); err != nil {
		t.Fatal(err)
	}
	ip("route del default table 52390")
	ip("rule del pref 10522")
	ip("-6 rule del pref 10522")
	if svc.exitRetry != nil || svc.IsRunning() {
		t.Fatal("manual stop did not cancel automatic recovery")
	}
	if out, err := exec.Command("ip", "rule", "show").Output(); err != nil || !strings.Contains(string(out), "lookup 52390") {
		t.Fatal("mesh route policy was removed")
	}

	// Race: the external exit appears after taking the routing baseline
	// but before sing-tun asks Linux to validate its nexthop.
	activate := sync.OnceFunc(func() {
		ip(guard)
		ip("-6 " + guard)
	})
	racing := newEmbeddedServiceFixture(t, config, embeddedCoreFixture{
		newInstance: func(data []byte) (EmbeddedCoreInstance, error) {
			instance, err := NewEmbeddedCore().New(t.Context(), data, nil)
			if err != nil {
				return nil, err
			}
			return &exitDuringTUNStart{instance.(*embeddedLibraryInstance), activate}, nil
		},
	})
	racing.transitionGuard = newCoreTransitionGuard(racing.paths)
	t.Cleanup(func() { _, _ = racing.Shutdown() })
	if err := racing.PreserveSelectedCoreConfig(); err != nil {
		t.Fatal(err)
	}
	if err := racing.StartIfConfigured(true); err != nil || racing.IsRunning() {
		t.Fatalf("overlapping startup did not defer: %v", err)
	}
	protected := func() bool {
		return exec.Command("nft", "list", "table", "inet", transitionGuardTable).Run() == nil
	}
	if !protected() {
		t.Fatal("temporary guard removed before the exit route was installed")
	}
	ip("route add default dev acktier0 table 52390 proto 186")
	deadline := time.Now().Add(8 * time.Second)
	for protected() && time.Now().Before(deadline) {
		time.Sleep(100 * time.Millisecond)
	}
	if !ackTierExitReady() || protected() {
		t.Fatal("overlapping startup blocked the external exit")
	}
	ip("route del default table 52390")
	ip("rule del pref 10522")
	ip("-6 rule del pref 10522")
	wait(racing, true)
	if _, err := racing.Stop(); err != nil {
		t.Fatal(err)
	}
}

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
	// Both nodes run in this namespace. Their shared transport address must
	// not match the selector's filter for the node's own private addresses.
	transportIP := netip.MustParseAddr("198.51.100.1")
	run("ip", "addr", "add", netip.PrefixFrom(transportIP, 32).String(), "dev", "test-uplink")
	run("ip", "route", "add", "default", "via", "192.168.250.254")

	ctx := t.Context()
	const enrollmentKey = "mesh-test-enrollment"
	control, trustFile := testAckTierControl(t, enrollmentKey, transportIP)
	bind := netip.AddrPortFrom(transportIP, 0).String()
	peerTransport, err := net.ListenPacket("udp4", bind)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = peerTransport.Close() })
	peer := &acknet.Server{
		Hostname: "peer", ControlURL: control.URL, CustomUDPConn: peerTransport, DisableDefaultBind: true,
		AuthKey: enrollmentKey, StateDir: t.TempDir(), OwnerTrustFile: trustFile,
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
			"route":{"auto_detect_interface":true,"rules":[{"inbound":"tun-in","ip_cidr":["10.77.77.0/24","fdab:abcd:77::/64"],"action":"reject"}],"final":"direct"}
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
	if err := svc.SaveAckTierTransportListeners(client.TransportListeners{
		UDP: bind, HY2: bind, AnyTLS: bind, TCP: bind,
	}); err != nil {
		t.Fatal(err)
	}
	status, err := svc.StartAckTier(joinCtx, acktier.Config{
		ServerURL: control.URL, Hostname: "desktop", AuthKey: enrollmentKey, OwnerTrustFile: trustFile,
	})
	if err != nil {
		t.Fatal(err)
	}
	if status.Status != "running" || status.Mode != "standalone" || status.InterfaceName != acktier.InterfaceName {
		t.Fatalf("unexpected AckTier status: %+v", status)
	}
	checkAckTierListenerMarks(t, svc.AckTierOverview().Status, transportIP)
	// A neighboring IP in the signed pool is not a member and therefore has
	// no host route through AckTier. The core must still capture and reject it.
	if conn, err := net.DialTimeout("tcp", "10.77.77.4:80", 3*time.Second); !errors.Is(err, syscall.ECONNREFUSED) {
		if conn != nil {
			_ = conn.Close()
		}
		t.Fatalf("non-member traffic no longer reaches the sing-box reject rule: %v", err)
	}
	checkAckTierForwardBypass(t, run, peerMap.Self.IPv4.String())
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
	tables, err := exec.Command("nft", "list", "tables").Output()
	if err != nil || strings.Contains(string(tables), "table inet ackwrap_acktier") {
		t.Fatalf("the mesh bypass table was not released: %v", err)
	}
	_ = interfaceIndex("tun0")
}

func checkAckTierListenerMarks(t *testing.T, status *client.StatusResponse, bindIP netip.Addr) {
	t.Helper()
	if status == nil || len(status.ActiveProtocols) != 4 || len(status.TransportListenErrors) != 0 {
		t.Fatalf("expected four active listeners: %+v", status)
	}
	files, err := os.ReadDir("/proc/self/fd")
	if err != nil {
		t.Fatal(err)
	}
	for _, protocol := range types.PeerTransports() {
		port, err := strconv.Atoi(status.ActiveProtocols[protocol])
		if err != nil {
			t.Fatalf("%s has no socket port: %v", protocol, err)
		}
		socketType := unix.SOCK_STREAM
		if protocol.UsesUDP() {
			socketType = unix.SOCK_DGRAM
		}
		found := false
		for _, file := range files {
			fd, err := strconv.Atoi(file.Name())
			if err != nil {
				continue
			}
			sock, _ := unix.Getsockname(fd)
			ipv4, ok := sock.(*unix.SockaddrInet4)
			if !ok || ipv4.Port != port || netip.AddrFrom4(ipv4.Addr) != bindIP {
				continue
			}
			if kind, _ := unix.GetsockoptInt(fd, unix.SOL_SOCKET, unix.SO_TYPE); kind != socketType {
				continue
			}
			if mark, err := unix.GetsockoptInt(fd, unix.SOL_SOCKET, unix.SO_MARK); err == nil && mark == defaultAutoRedirectMark {
				found = true
				break
			}
		}
		if !found {
			t.Errorf("%s listener did not use the Ackwrap bypass mark", protocol)
		}
	}
}

func checkAckTierForwardBypass(t *testing.T, run func(string, ...string), target string) {
	t.Helper()
	// Check the packet at the kernel forward hook before AckTier evaluates ACLs.
	run("sysctl", "-qw", "net.ipv4.ip_forward=1")
	run("nft", "add", "table", "inet", "mesh_probe")
	t.Cleanup(func() { _ = exec.Command("nft", "delete", "table", "inet", "mesh_probe").Run() })
	run("nft", "add", "chain", "inet", "mesh_probe", "forward", "{ type filter hook forward priority -1; }")
	run("nft", "add", "rule", "inet", "mesh_probe", "forward", "oifname", acktier.InterfaceName,
		"meta mark & 0x2027 == 0x2024", "udp dport 42424 counter drop")

	ctx, cancel := context.WithTimeout(t.Context(), 5*time.Second)
	defer cancel()
	client := exec.CommandContext(ctx, "unshare", "-n", "sh", "-c", `echo ready; read -r start
python3 -c 'import socket,sys; s=socket.socket(socket.AF_INET,socket.SOCK_DGRAM); s.sendto(b"mesh probe",(sys.argv[1],42424))' "$1"
`, "mesh-probe", target)
	stdin, err := client.StdinPipe()
	if err != nil {
		t.Fatal(err)
	}
	stdout, err := client.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	if err := client.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		if client.ProcessState == nil {
			_ = client.Process.Kill()
			_ = client.Wait()
		}
	})
	var ready [6]byte
	if _, err := io.ReadFull(stdout, ready[:]); err != nil || string(ready[:]) != "ready\n" {
		t.Fatalf("forwarding probe namespace did not start: %v", err)
	}
	pid := fmt.Sprint(client.Process.Pid)
	run("ip", "link", "add", "mesh-lan", "type", "veth", "peer", "name", "mesh-client", "netns", pid)
	run("ip", "addr", "add", "192.0.2.1/24", "dev", "mesh-lan")
	run("ip", "link", "set", "mesh-lan", "up")
	run("nsenter", "-t", pid, "-n", "ip", "addr", "add", "192.0.2.2/24", "dev", "mesh-client")
	run("nsenter", "-t", pid, "-n", "ip", "link", "set", "mesh-client", "up")
	run("nsenter", "-t", pid, "-n", "ip", "route", "add", "default", "via", "192.0.2.1")
	if _, err := io.WriteString(stdin, "start\n"); err != nil {
		t.Fatal(err)
	}
	if err := client.Wait(); err != nil {
		t.Fatal(err)
	}
	rules, err := exec.Command("nft", "list", "chain", "inet", "mesh_probe", "forward").Output()
	if err != nil || !strings.Contains(string(rules), "counter packets 1") {
		t.Fatalf("forwarded mesh traffic did not bypass sing-box: %v %s", err, rules)
	}
}

func testAckTierControl(t *testing.T, enrollmentKey string, transportIP netip.Addr) (*httptest.Server, string) {
	t.Helper()
	pub, key, err := ed25519.GenerateKey(nil)
	if err != nil {
		t.Fatal(err)
	}
	networkID := fmt.Sprintf("%x", sha256.Sum256(pub))
	trustFile := filepath.Join(t.TempDir(), "trust.json")
	if err := os.WriteFile(trustFile, []byte(fmt.Sprintf(`{"publicKey":"%x","minimumVersion":1}`, pub)), 0o600); err != nil {
		t.Fatal(err)
	}
	overlay := types.Overlay{
		IPv4Pool: netip.MustParsePrefix("10.77.77.0/24"),
		IPv6Pool: netip.MustParsePrefix("fdab:abcd:77::/64"),
	}
	expires := time.Now().Add(time.Hour)
	peers := map[string]types.PeerNode{
		"desktop": {
			ID: 1, Name: "desktop", Online: true,
			IPv4: netip.MustParseAddr("10.77.77.2"), IPv6: netip.MustParseAddr("fdab:abcd:77::2"),
			ApprovedRoutes: []netip.Prefix{netip.MustParsePrefix("0.0.0.0/0")},
		},
		"peer": {
			ID: 2, Name: "peer", Online: true,
			ApprovedRoutes: []netip.Prefix{
				netip.MustParsePrefix("192.168.250.0/24"),
			},
			IPv4: netip.MustParseAddr("10.77.77.3"), IPv6: netip.MustParseAddr("fdab:abcd:77::3"),
		},
	}
	var mu sync.Mutex
	var notify sync.Once
	registered := make(chan struct{})
	getMap := func(name string, revision uint64) types.NetMap {
		nm := types.NetMap{Revision: revision, Self: peers[name], OwnerNetworkID: networkID}
		type member struct {
			ID      types.NodeID    `json:"id"`
			NodeKey types.PublicKey `json:"nodeKey"`
			Name    string          `json:"name"`
			IPv4    netip.Addr      `json:"ipv4"`
			IPv6    netip.Addr      `json:"ipv6"`
			Routes  []netip.Prefix  `json:"routes,omitempty"`
		}
		var members []member
		for _, other := range []string{"desktop", "peer"} {
			peer := peers[other]
			if peer.NodeKey.IsZero() {
				continue
			}
			members = append(members, member{peer.ID, peer.NodeKey, peer.Name, peer.IPv4, peer.IPv6, peer.ApprovedRoutes})
			if other != name {
				nm.Peers = append(nm.Peers, peer)
			}
		}
		all := []netip.Prefix{netip.MustParsePrefix("0.0.0.0/0"), netip.MustParsePrefix("::/0")}
		payload, err := json.Marshal(map[string]any{
			"networkId": networkID, "version": len(members), "expiresAt": expires,
			"overlay": overlay, "members": members,
			"packetFilter": []types.FilterRule{{Action: types.FilterAccept, SrcPrefixes: all, DstPrefixes: all}},
		})
		if err != nil {
			panic(err)
		}
		nm.OwnerAuthorization = &types.OwnerAuthorization{
			Payload: payload, Signature: ed25519.Sign(key, append([]byte("AckTier owner authorization v1\x00"), payload...)),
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
			if req.AuthKey != enrollmentKey {
				http.Error(w, "invalid synthetic enrollment key", http.StatusUnauthorized)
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
				Addr:  netip.AddrPortFrom(transportIP, req.TransportPorts[types.ProtoUDP]).String(),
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
	return server, trustFile
}
