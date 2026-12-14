package service

import (
	"bufio"
	"context"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/netip"
	"os"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/option"
	singservice "github.com/sagernet/sing/service"
)

func TestCoreHotReloadEligible(t *testing.T) {
	base := `{
		"inbounds": [{"type": "mixed", "tag": "mixed-in", "listen": "127.0.0.1", "listen_port": 17890}],
		"outbounds": [{"type": "direct", "tag": "direct"}],
		"dns": {
			"servers": [{"type": "local", "tag": "local"}],
			"rules": [{"domain": ["a.example"], "action": "predefined", "answer": ["a.example. 60 IN A 198.51.100.1"]}]
		},
		"route": {
			"final": "direct",
			"rules": [{"port": [8080], "action": "reject"}]
		}
	}`

	tests := []struct {
		name      string
		next      string
		wantRoute bool
		wantDNS   bool
		wantOK    bool
	}{
		{
			name: "identical config is not hot-reload target",
			next: base,
		},
		{
			name: "only route rules changed",
			next: `{
				"inbounds": [{"type": "mixed", "tag": "mixed-in", "listen": "127.0.0.1", "listen_port": 17890}],
				"outbounds": [{"type": "direct", "tag": "direct"}],
				"dns": {
					"servers": [{"type": "local", "tag": "local"}],
					"rules": [{"domain": ["a.example"], "action": "predefined", "answer": ["a.example. 60 IN A 198.51.100.1"]}]
				},
				"route": {
					"final": "direct",
					"rules": [{"port": [9090], "outbound": "direct"}]
				}
			}`,
			wantRoute: true,
			wantOK:    true,
		},
		{
			name: "only dns rules changed",
			next: `{
				"inbounds": [{"type": "mixed", "tag": "mixed-in", "listen": "127.0.0.1", "listen_port": 17890}],
				"outbounds": [{"type": "direct", "tag": "direct"}],
				"dns": {
					"servers": [{"type": "local", "tag": "local"}],
					"rules": [{"domain": ["a.example"], "action": "predefined", "answer": ["a.example. 60 IN A 198.51.100.2"]}]
				},
				"route": {
					"final": "direct",
					"rules": [{"port": [8080], "action": "reject"}]
				}
			}`,
			wantDNS: true,
			wantOK:  true,
		},
		{
			name: "both route and dns rules changed",
			next: `{
				"inbounds": [{"type": "mixed", "tag": "mixed-in", "listen": "127.0.0.1", "listen_port": 17890}],
				"outbounds": [{"type": "direct", "tag": "direct"}],
				"dns": {
					"servers": [{"type": "local", "tag": "local"}],
					"rules": []
				},
				"route": {
					"final": "direct",
					"rules": []
				}
			}`,
			wantRoute: true,
			wantDNS:   true,
			wantOK:    true,
		},
		{
			name: "inbound port change requires full restart",
			next: `{
				"inbounds": [{"type": "mixed", "tag": "mixed-in", "listen": "127.0.0.1", "listen_port": 17891}],
				"outbounds": [{"type": "direct", "tag": "direct"}],
				"dns": {
					"servers": [{"type": "local", "tag": "local"}],
					"rules": [{"domain": ["a.example"], "action": "predefined", "answer": ["a.example. 60 IN A 198.51.100.1"]}]
				},
				"route": {
					"final": "direct",
					"rules": [{"port": [9090], "outbound": "direct"}]
				}
			}`,
		},
		{
			name: "route.final change requires full restart",
			next: `{
				"inbounds": [{"type": "mixed", "tag": "mixed-in", "listen": "127.0.0.1", "listen_port": 17890}],
				"outbounds": [{"type": "direct", "tag": "direct"}],
				"dns": {
					"servers": [{"type": "local", "tag": "local"}],
					"rules": [{"domain": ["a.example"], "action": "predefined", "answer": ["a.example. 60 IN A 198.51.100.1"]}]
				},
				"route": {
					"final": "other",
					"rules": [{"port": [9090], "outbound": "direct"}]
				}
			}`,
		},
		{
			name: "dns server change requires full restart",
			next: `{
				"inbounds": [{"type": "mixed", "tag": "mixed-in", "listen": "127.0.0.1", "listen_port": 17890}],
				"outbounds": [{"type": "direct", "tag": "direct"}],
				"dns": {
					"servers": [{"type": "local", "tag": "local-2"}],
					"rules": [{"domain": ["a.example"], "action": "predefined", "answer": ["a.example. 60 IN A 198.51.100.2"]}]
				},
				"route": {
					"final": "direct",
					"rules": [{"port": [8080], "action": "reject"}]
				}
			}`,
		},
	}

	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			routeChanged, dnsChanged, ok := coreHotReloadEligible([]byte(base), []byte(tc.next))
			if routeChanged != tc.wantRoute || dnsChanged != tc.wantDNS || ok != tc.wantOK {
				t.Fatalf("coreHotReloadEligible() = (route=%v, dns=%v, ok=%v), want (route=%v, dns=%v, ok=%v)",
					routeChanged, dnsChanged, ok, tc.wantRoute, tc.wantDNS, tc.wantOK)
			}
		})
	}
}

func TestEmbeddedReloadConfigHotReloadsRouteAndDNSRulesWithoutDroppingConnections(t *testing.T) {
	echoAddr := func() (string, int) {
		ln, err := net.Listen("tcp", "127.0.0.1:0")
		if err != nil {
			t.Fatalf("listen echo: %v", err)
		}
		t.Cleanup(func() { _ = ln.Close() })
		go func() {
			for {
				conn, err := ln.Accept()
				if err != nil {
					return
				}
				go func(c net.Conn) {
					defer c.Close()
					_, _ = io.Copy(c, c)
				}(conn)
			}
		}()
		return ln.Addr().String(), ln.Addr().(*net.TCPAddr).Port
	}

	reservePort := func() int {
		ln, err := net.Listen("tcp", "127.0.0.1:0")
		if err != nil {
			t.Fatalf("reserve port: %v", err)
		}
		port := ln.Addr().(*net.TCPAddr).Port
		_ = ln.Close()
		return port
	}

	keepTargetAddr, keepTargetPort := echoAddr()
	switchedTargetAddr, switchedTargetPort := echoAddr()
	mixedPort := reservePort()
	apiPort := reservePort()
	mixedAddr := fmt.Sprintf("127.0.0.1:%d", mixedPort)

	renderConfig := func(rejectSwitched bool, dnsAnswerIP, finalOutbound string) string {
		switchedRule := fmt.Sprintf(`{"port": [%d], "outbound": "direct"}`, switchedTargetPort)
		if rejectSwitched {
			switchedRule = fmt.Sprintf(`{"port": [%d], "action": "reject"}`, switchedTargetPort)
		}
		return fmt.Sprintf(`{
			"log": {"level": "error"},
            "services":[{"type":"api","tag":"runtime","listen":"127.0.0.1","listen_port":%d,"secret":"synthetic"}],
			"inbounds": [
				{"type": "mixed", "tag": "mixed-in", "listen": "127.0.0.1", "listen_port": %d}
			],
			"outbounds": [
				{"type": "direct", "tag": "direct"},
				{"type": "direct", "tag": "direct-alt"}
			],
			"dns": {
				"servers": [{"type": "local", "tag": "local"}],
				"rules": [
					{
						"domain": ["hot.test.invalid"],
						"action": "predefined",
						"answer": ["hot.test.invalid. 60 IN A %s"]
					}
				]
			},
			"route": {
				"final": %q,
				"rules": [
					{"port": [%d], "outbound": "direct"},
					%s
				]
			}
		}`, apiPort, mixedPort, dnsAnswerIP, finalOutbound, keepTargetPort, switchedRule)
	}

	svc := newEmbeddedServiceFixture(t, renderConfig(true, "198.51.100.1", "direct"), NewEmbeddedCore())
	if _, err := svc.Start(); err != nil {
		t.Fatalf("start core: %v", err)
	}
	t.Cleanup(func() {
		svc.SetBeforeStopHook(nil)
		_, _ = svc.Shutdown()
	})

	tryConnect := func(targetAddr string) (net.Conn, *bufio.Reader, error) {
		conn, err := net.DialTimeout("tcp", mixedAddr, 2*time.Second)
		if err != nil {
			return nil, nil, err
		}
		if err := conn.SetDeadline(time.Now().Add(2 * time.Second)); err != nil {
			_ = conn.Close()
			return nil, nil, err
		}
		if _, err := fmt.Fprintf(conn, "CONNECT %s HTTP/1.1\r\nHost: %s\r\n\r\n", targetAddr, targetAddr); err != nil {
			_ = conn.Close()
			return nil, nil, err
		}
		reader := bufio.NewReader(conn)
		resp, err := http.ReadResponse(reader, &http.Request{Method: http.MethodConnect})
		if err != nil {
			_ = conn.Close()
			return nil, nil, err
		}
		if resp.StatusCode != http.StatusOK {
			_ = conn.Close()
			return nil, nil, fmt.Errorf("CONNECT status %d", resp.StatusCode)
		}
		_ = conn.SetDeadline(time.Time{})
		return conn, reader, nil
	}

	assertEcho := func(label string, conn net.Conn, reader *bufio.Reader, payload string) {
		t.Helper()
		if err := conn.SetDeadline(time.Now().Add(2 * time.Second)); err != nil {
			t.Fatalf("%s set deadline: %v", label, err)
		}
		defer conn.SetDeadline(time.Time{})
		if _, err := io.WriteString(conn, payload); err != nil {
			t.Fatalf("%s write: %v", label, err)
		}
		buf := make([]byte, len(payload))
		if _, err := io.ReadFull(reader, buf); err != nil {
			t.Fatalf("%s read: %v", label, err)
		}
		if string(buf) != payload {
			t.Fatalf("%s echo = %q, want %q", label, string(buf), payload)
		}
	}

	// Establish a long-lived connection that must survive hot-reload.
	existingConn, existingReader, err := tryConnect(keepTargetAddr)
	if err != nil {
		t.Fatalf("connect keep target: %v", err)
	}
	t.Cleanup(func() { _ = existingConn.Close() })
	assertEcho("before-hot-reload", existingConn, existingReader, "stay-alive\n")

	// Before hot-reload: switched target is rejected and DNS resolves to .1.
	// The HTTP inbound acknowledges CONNECT before applying the route. Some
	// platforms deliver the 200 before the subsequent reset, others only EOF.
	if blockedConn, reader, err := tryConnect(switchedTargetAddr); err == nil {
		defer blockedConn.Close()
		assertTunnelClosed(t, blockedConn, reader)
	} else if !isTunnelClose(err) {
		t.Fatalf("did not observe rejection of the switched target: %v", err)
	}

	liveRun := svc.embeddedRun
	startedAt := svc.coreStartedAt
	instance := liveRun.instance.(*embeddedLibraryInstance)
	dnsRouter := singservice.FromContext[adapter.DNSRouter](instance.ctx)
	if dnsRouter == nil {
		t.Fatal("missing DNSRouter in embedded core context")
	}
	addrs, err := dnsRouter.Lookup(context.Background(), "hot.test.invalid", adapter.DNSQueryOptions{})
	if err != nil || len(addrs) != 1 || addrs[0].String() != "198.51.100.1" {
		t.Fatalf("initial DNS lookup = %v, err=%v; want [198.51.100.1]", addrs, err)
	}

	// Modify ONLY route.rules + dns.rules and reload: core must NOT stop/restart.
	svc.SetBeforeStopHook(func() { t.Fatal("rule-only reload stopped the running core instead of hot-reloading") })
	if err := os.WriteFile(svc.paths.ConfigPath, []byte(renderConfig(false, "198.51.100.2", "direct")), 0600); err != nil {
		t.Fatalf("write updated config: %v", err)
	}
	reply, err := svc.ReloadConfig()
	if err != nil || reply == nil || !reply.Success {
		t.Fatalf("hot ReloadConfig failed: reply=%+v err=%v", reply, err)
	}
	if svc.embeddedRun != liveRun || svc.coreStartedAt != startedAt {
		t.Fatal("hot ReloadConfig replaced the running core instance")
	}

	// Existing TCP connection stayed up across hot-reload.
	assertEcho("after-hot-reload", existingConn, existingReader, "still-alive\n")

	// New route rule takes effect immediately for new connections.
	newConn, newReader, err := tryConnect(switchedTargetAddr)
	if err != nil {
		t.Fatalf("switched target failed after hot-reload: %v", err)
	}
	t.Cleanup(func() { _ = newConn.Close() })
	assertEcho("switched-after-hot-reload", newConn, newReader, "routed-now\n")

	// New DNS rule takes effect immediately (cache was cleared on swap).
	addrs, err = dnsRouter.Lookup(context.Background(), "hot.test.invalid", adapter.DNSQueryOptions{})
	if err != nil || len(addrs) != 1 || addrs[0].String() != "198.51.100.2" {
		t.Fatalf("post-hot-reload DNS lookup = %v, err=%v; want [198.51.100.2]", addrs, err)
	}

	// Invalid runtime rule replacement must fail cleanly and preserve live rules.
	routeMgr := instance.Router().(adapter.RuntimeRuleManager)
	invalidRule := option.Rule{
		Type: "default",
		DefaultOptions: option.DefaultRule{
			RawDefaultRule: option.RawDefaultRule{Port: []uint16{uint16(switchedTargetPort)}},
			RuleAction: option.RuleAction{
				Action:       "route",
				RouteOptions: option.RouteActionOptions{Outbound: "missing-outbound"},
			},
		},
	}
	if err := routeMgr.ReplaceRules([]option.Rule{invalidRule}); err == nil {
		t.Fatal("ReplaceRules unexpectedly accepted a missing outbound")
	}
	checkConn, checkReader, err := tryConnect(switchedTargetAddr)
	if err != nil {
		t.Fatalf("live rules were corrupted after rejected ReplaceRules: %v", err)
	}
	assertEcho("after-invalid-rule", checkConn, checkReader, "still-routed\n")
	_ = checkConn.Close()

	// The managed path also replaces outbounds, the default and DNS as one.
	managed := strings.ReplaceAll(renderConfig(true, "198.51.100.3", "direct-alt"), "direct-alt", "new-exit")
	publishTestPolicy(t, svc, []byte(managed), nil)
	assertEcho("old connection after graph replacement", existingConn, existingReader, "preserved")
	manager := singservice.FromContext[adapter.ServiceManager](instance.ctx)
	raw, _ := manager.Get("runtime")
	controller := raw.(nodeExposureController)
	listen := netip.AddrPortFrom(netip.MustParseAddr("127.0.0.1"), uint16(reservePort()))
	if err := controller.UpsertMixedNodeExposure(t.Context(), "1", listen, nil, "new-exit"); err != nil {
		t.Fatalf("new outbound unavailable to runtime: %v", err)
	}
	inbounds := instance.Inbound().Inbounds()
	svc.SetStartHooks(nil, func(ctx context.Context) error {
		return controller.UpsertMixedNodeExposure(ctx, "1", listen, nil, "renamed-exit")
	})
	publishTestPolicy(t, svc, []byte(strings.ReplaceAll(managed, "new-exit", "renamed-exit")), nil)
	after := instance.Inbound().Inbounds()
	if len(after) != len(inbounds) || len(after) == 0 || after[len(after)-1] != inbounds[len(inbounds)-1] {
		t.Fatal("renaming the target replaced the listener")
	}
	svc.SetStartHooks(nil, nil)
	if err := controller.DeleteNodeExposure(t.Context(), "1"); err != nil {
		t.Fatal(err)
	}
	if instance.Outbound().Default().Tag() != "renamed-exit" {
		t.Fatal("old default outbound")
	}
	addrs, err = dnsRouter.Lookup(context.Background(), "hot.test.invalid", adapter.DNSQueryOptions{})
	if err != nil || len(addrs) != 1 || addrs[0].String() != "198.51.100.3" {
		t.Fatal("old DNS policy")
	}
	if conn, reader, err := tryConnect(switchedTargetAddr); err == nil {
		defer conn.Close()
		assertTunnelClosed(t, conn, reader)
	} else if !isTunnelClose(err) {
		t.Fatal(err)
	}
	// A subscription can replace an endpoint without changing the tag.
	var oldHits, newHits atomic.Int32
	useProxy := func(port int) (net.Conn, *bufio.Reader) {
		t.Helper()
		out := fmt.Sprintf(`{"type":"http","tag":"direct-alt","server":"127.0.0.1","server_port":%d},{"type":"selector","tag":"chosen","outbounds":["direct-alt"]}`, port)
		next := strings.Replace(renderConfig(false, "198.51.100.3", "chosen"), `{"type": "direct", "tag": "direct-alt"}`, out, 1)
		next = strings.ReplaceAll(next, `"outbound": "direct"`, `"outbound": "chosen"`)
		publishTestPolicy(t, svc, []byte(next), nil)
		c, r, err := tryConnect(keepTargetAddr)
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { _ = c.Close() })
		assertEcho("live HTTP node", c, r, "forwarded")
		return c, r
	}
	oldConn, oldReader := useProxy(startLocalConnectProxy(t, &oldHits))
	useProxy(startLocalConnectProxy(t, &newHits))
	assertEcho("old proxy connection", oldConn, oldReader, "preserved")
	if oldHits.Load() != 1 || newHits.Load() != 1 {
		t.Fatal("new connection did not use the replacement node")
	}

	// Approved device changes also revoke connections from older policies.
	publishTestPolicy(t, svc, []byte(renderConfig(false, "198.51.100.4", "direct")), func(addr netip.Addr, inbound string) bool { return addr.IsLoopback() && inbound == "mixed-in" })
	assertTunnelClosed(t, existingConn, existingReader)

	// The explicit, low-level reload path retains its restart contract.
	stopped := false
	svc.SetBeforeStopHook(func() { stopped = true })
	if err := os.WriteFile(svc.paths.ConfigPath, []byte(renderConfig(false, "198.51.100.2", "direct-alt")), 0600); err != nil {
		t.Fatalf("write structural config: %v", err)
	}
	if _, err := svc.ReloadConfig(); err != nil {
		t.Fatalf("structural ReloadConfig failed: %v", err)
	}
	if !stopped || svc.embeddedRun == liveRun {
		t.Fatal("structural change did not fall back to full core restart")
	}
}
