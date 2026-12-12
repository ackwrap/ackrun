package service

import (
	"bufio"
	"context"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"testing"
	"time"
)

type delayRuntimeFixture struct {
	embeddedInstanceFixture
	embeddedRuntimeOps
	probe      func(context.Context, string, string, time.Duration) (int, error)
	probeGroup func(context.Context, string, string, time.Duration) (map[string]int, error)
}

func (f delayRuntimeFixture) probeProxyDelay(ctx context.Context, tag, testURL string, timeout time.Duration) (int, error) {
	return f.probe(ctx, tag, testURL, timeout)
}

func (f delayRuntimeFixture) probeGroupDelay(ctx context.Context, groupTag, testURL string, timeout time.Duration) (map[string]int, error) {
	if f.probeGroup == nil {
		return nil, nil
	}
	return f.probeGroup(ctx, groupTag, testURL, timeout)
}

func TestEmbeddedProbeDiscardsReplacedInstanceResult(t *testing.T) {
	started, release := make(chan struct{}), make(chan struct{})
	core := &SingboxService{
		coreStartedAt: time.Now(),
		embeddedRun: &embeddedRun{instance: delayRuntimeFixture{probe: func(context.Context, string, string, time.Duration) (int, error) {
			close(started)
			<-release
			return 42, nil
		}}},
	}
	result := make(chan error, 1)
	go func() {
		_, err := core.ProbeOutboundDelay("sample", coreDefaultProbeURL)
		result <- err
	}()
	select {
	case <-started:
	case <-time.After(time.Second):
		t.Fatal("core probe did not start")
	}
	core.mu.Lock()
	core.embeddedRun = &embeddedRun{instance: embeddedInstanceFixture{}}
	core.mu.Unlock()
	close(release)
	select {
	case err := <-result:
		if !errors.Is(err, ErrCoreNotReady) {
			t.Fatalf("replaced instance returned %v; want not ready", err)
		}
	case <-time.After(time.Second):
		t.Fatal("core probe did not finish")
	}
}

func TestConnectionMatchesRetiredSelection(t *testing.T) {
	tests := []struct {
		name        string
		chain       []string
		groupTag    string
		previousTag string
		want        bool
	}{
		{
			name:        "direct selector to leaf",
			chain:       []string{"node-a", "proxy"},
			groupTag:    "proxy",
			previousTag: "node-a",
			want:        true,
		},
		{
			name:        "outer selector to nested group",
			chain:       []string{"node-a", "auto-hk", "proxy"},
			groupTag:    "proxy",
			previousTag: "auto-hk",
			want:        true,
		},
		{
			name:        "inner selector switched",
			chain:       []string{"node-a", "auto-hk", "proxy"},
			groupTag:    "auto-hk",
			previousTag: "node-a",
			want:        true,
		},
		{
			name:        "sibling selector sharing same leaf is preserved",
			chain:       []string{"node-a", "ai"},
			groupTag:    "proxy",
			previousTag: "node-a",
			want:        false,
		},
		{
			name:        "direct rule connection is preserved when selector leaves direct",
			chain:       []string{"direct"},
			groupTag:    "proxy",
			previousTag: "direct",
			want:        false,
		},
		{
			name:        "selector routed through direct is closed when leaving direct",
			chain:       []string{"direct", "proxy"},
			groupTag:    "proxy",
			previousTag: "direct",
			want:        true,
		},
		{
			name:        "connection already on new member is preserved",
			chain:       []string{"node-b", "proxy"},
			groupTag:    "proxy",
			previousTag: "node-a",
			want:        false,
		},
		{
			name:        "non-adjacent tags do not match",
			chain:       []string{"node-a", "mid", "proxy"},
			groupTag:    "proxy",
			previousTag: "node-a",
			want:        false,
		},
		{
			name:        "empty inputs",
			chain:       []string{"node-a", "proxy"},
			groupTag:    "",
			previousTag: "node-a",
			want:        false,
		},
	}

	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			got := connectionMatchesRetiredSelection(tc.chain, tc.groupTag, tc.previousTag)
			if got != tc.want {
				t.Fatalf("connectionMatchesRetiredSelection(%v, %q, %q) = %v, want %v", tc.chain, tc.groupTag, tc.previousTag, got, tc.want)
			}
		})
	}
}

// An idle, healthy tunnel also returns a read error when the deadline expires.
// Only EOF or a peer-side connection error proves the tunnel is gone.
func isTunnelClose(err error) bool {
	var op *net.OpError
	return errors.Is(err, io.EOF) || errors.Is(err, io.ErrUnexpectedEOF) ||
		errors.As(err, &op) && op.Op == "read" && !op.Timeout() && !errors.Is(err, net.ErrClosed)
}

func assertTunnelClosed(t *testing.T, conn net.Conn, reader *bufio.Reader) {
	t.Helper()
	if err := conn.SetReadDeadline(time.Now().Add(2 * time.Second)); err != nil {
		t.Fatal(err)
	}
	if _, err := reader.ReadByte(); err == nil {
		t.Fatal("unexpected data on a closed tunnel")
	} else if !isTunnelClose(err) {
		t.Fatalf("did not observe a tunnel close: %v", err)
	}
}

func TestEmbeddedSelectProxyClosesOnlyRetiredGroupConnections(t *testing.T) {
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
		tcpAddr := ln.Addr().(*net.TCPAddr)
		return ln.Addr().String(), tcpAddr.Port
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

	proxyTargetAddr, proxyTargetPort := echoAddr()
	otherTargetAddr, otherTargetPort := echoAddr()
	directTargetAddr, directTargetPort := echoAddr()
	mixedPort := reservePort()
	mixedAddr := fmt.Sprintf("127.0.0.1:%d", mixedPort)

	config := fmt.Sprintf(`{
		"log": {"level": "error"},
		"inbounds": [
			{"type": "mixed", "tag": "mixed-in", "listen": "127.0.0.1", "listen_port": %d}
		],
		"outbounds": [
			{"type": "direct", "tag": "node-a"},
			{"type": "direct", "tag": "node-b"},
			{"type": "direct", "tag": "direct-plain"},
			{"type": "selector", "tag": "proxy", "outbounds": ["node-a", "node-b"], "default": "node-a"},
			{"type": "selector", "tag": "other-group", "outbounds": ["node-a", "node-b"], "default": "node-a"}
		],
		"route": {
			"final": "direct-plain",
			"rules": [
				{"port": [%d], "outbound": "proxy"},
				{"port": [%d], "outbound": "other-group"},
				{"port": [%d], "outbound": "direct-plain"}
			]
		}
	}`, mixedPort, proxyTargetPort, otherTargetPort, directTargetPort)

	rawInstance, err := NewEmbeddedCore().New(context.Background(), []byte(config), nil)
	if err != nil {
		t.Fatalf("construct embedded core: %v", err)
	}
	if err := rawInstance.Start(); err != nil {
		t.Fatalf("start embedded core: %v", err)
	}
	t.Cleanup(func() { _ = rawInstance.Close() })

	instance, ok := rawInstance.(*embeddedLibraryInstance)
	if !ok {
		t.Fatalf("unexpected embedded instance type %T", rawInstance)
	}

	dialTunnel := func(targetAddr string) (net.Conn, *bufio.Reader) {
		conn, err := net.DialTimeout("tcp", mixedAddr, 2*time.Second)
		if err != nil {
			t.Fatalf("dial mixed inbound: %v", err)
		}
		t.Cleanup(func() { _ = conn.Close() })
		if err := conn.SetDeadline(time.Now().Add(3 * time.Second)); err != nil {
			t.Fatalf("set deadline: %v", err)
		}
		if _, err := fmt.Fprintf(conn, "CONNECT %s HTTP/1.1\r\nHost: %s\r\n\r\n", targetAddr, targetAddr); err != nil {
			t.Fatalf("write CONNECT: %v", err)
		}
		reader := bufio.NewReader(conn)
		resp, err := http.ReadResponse(reader, &http.Request{Method: http.MethodConnect})
		if err != nil {
			t.Fatalf("read CONNECT response: %v", err)
		}
		if resp.StatusCode != http.StatusOK {
			t.Fatalf("CONNECT %s status = %d, want 200", targetAddr, resp.StatusCode)
		}
		_ = conn.SetDeadline(time.Time{})
		return conn, reader
	}

	assertEcho := func(label string, conn net.Conn, reader *bufio.Reader, payload string) {
		t.Helper()
		if err := conn.SetDeadline(time.Now().Add(2 * time.Second)); err != nil {
			t.Fatalf("%s set deadline: %v", label, err)
		}
		defer conn.SetDeadline(time.Time{})
		if _, err := io.WriteString(conn, payload); err != nil {
			t.Fatalf("%s write failed: %v", label, err)
		}
		buf := make([]byte, len(payload))
		if _, err := io.ReadFull(reader, buf); err != nil {
			t.Fatalf("%s read echo failed: %v", label, err)
		}
		if string(buf) != payload {
			t.Fatalf("%s echo = %q, want %q", label, string(buf), payload)
		}
	}

	connProxy, readerProxy := dialTunnel(proxyTargetAddr)
	connOther, readerOther := dialTunnel(otherTargetAddr)
	connDirect, readerDirect := dialTunnel(directTargetAddr)

	assertEcho("proxy-before", connProxy, readerProxy, "ping1\n")
	assertEcho("other-before", connOther, readerOther, "ping2\n")
	assertEcho("direct-before", connDirect, readerDirect, "ping3\n")

	// No-op switch to already-selected member must keep all connections intact.
	if err := instance.selectProxy("proxy", "node-a"); err != nil {
		t.Fatalf("no-op selectProxy failed: %v", err)
	}
	assertEcho("proxy-after-noop", connProxy, readerProxy, "noop1\n")

	// Switching "proxy" from node-a -> node-b must close connProxy, while leaving
	// connOther (sharing node-a via other-group) and connDirect untouched.
	if err := instance.selectProxy("proxy", "node-b"); err != nil {
		t.Fatalf("selectProxy switch failed: %v", err)
	}

	assertTunnelClosed(t, connProxy, readerProxy)

	assertEcho("other-after-switch", connOther, readerOther, "alive2\n")
	assertEcho("direct-after-switch", connDirect, readerDirect, "alive3\n")
}

func TestEmbeddedGroupProbeDiscardsReplacedInstanceResult(t *testing.T) {
	started, release := make(chan struct{}), make(chan struct{})
	core := &SingboxService{
		coreStartedAt: time.Now(),
		embeddedRun: &embeddedRun{instance: delayRuntimeFixture{probeGroup: func(context.Context, string, string, time.Duration) (map[string]int, error) {
			close(started)
			<-release
			return map[string]int{"node-a": 45}, nil
		}}},
	}
	result := make(chan error, 1)
	go func() {
		_, err := core.ProbeGroupDelay(context.Background(), "HK", coreDefaultProbeURL, 5*time.Second)
		result <- err
	}()
	select {
	case <-started:
	case <-time.After(time.Second):
		t.Fatal("group probe did not start")
	}
	core.mu.Lock()
	core.embeddedRun = &embeddedRun{instance: embeddedInstanceFixture{}}
	core.mu.Unlock()
	close(release)
	select {
	case err := <-result:
		if !errors.Is(err, ErrCoreNotReady) {
			t.Fatalf("replaced instance returned %v; want not ready", err)
		}
	case <-time.After(time.Second):
		t.Fatal("group probe did not finish")
	}
}
