package embeddedssr

import (
	"bytes"
	"context"
	"fmt"
	"io"
	"net"
	"strings"
	"testing"
	"time"

	"github.com/ackwrap/ackrun/experiments/embedded-ssr/internal/patchssr/transport/clashssr/shadowstream"
	"github.com/sagernet/sing-box/include"
	M "github.com/sagernet/sing/common/metadata"
	N "github.com/sagernet/sing/common/network"
	"github.com/sagernet/sing/protocol/socks"
)

const (
	loopback        = "127.0.0.1"
	fixtureCipher   = "aes-128-cfb"
	fixturePassword = "synthetic-ssr-only"
	requestPayload  = "request through SSR"
	replyPayload    = "reply from SSR peer"
	probeTimeout    = 5 * time.Second
)

func TestStockRegistryRejectsSSR(t *testing.T) {
	instance, err := newBox(t.Context(), testConfig(0, 1, fixtureCipher, false), include.OutboundRegistry())
	if instance != nil {
		_ = instance.Close()
	}
	if err == nil || !strings.Contains(err.Error(), "ShadowsocksR is deprecated and removed") {
		t.Fatalf("expected the upstream SSR stub to reject the config, got %v", err)
	}
}

func TestEmbeddedSSRRejectsUnsupportedCipher(t *testing.T) {
	instance, err := New(t.Context(), testConfig(0, 1, "invalid-experiment-cipher", false))
	if instance != nil {
		_ = instance.Close()
	}
	if err == nil || !strings.Contains(err.Error(), "unsupported ShadowsocksR cipher") {
		t.Fatalf("expected the SSR implementation to reject the cipher, got %v", err)
	}
}

func TestEmbeddedSSRForwarding(t *testing.T) {
	for _, tc := range []struct {
		name, network, target string
		udpConnect            bool
	}{
		{"tcp_domain", "tcp", "echo.ackwrap.invalid:8443", false},
		{"udp_ip", "udp", "192.0.2.1:8443", false},
		{"udp_domain", "udp", "echo.ackwrap.invalid:8443", false},
		{"udp_domain_connected", "udp", "echo.ackwrap.invalid:8443", true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			ctx, cancel := context.WithTimeout(t.Context(), probeTimeout)
			defer cancel()
			// The peer checks the target in the SSR header but never dials it.
			destination := M.ParseSocksaddr(tc.target)
			relayPort, relayResult := startRelay(t, tc.network, destination)
			mixedPort := freeTCPPort(t)
			instance, err := New(ctx, testConfig(mixedPort, relayPort, fixtureCipher, tc.udpConnect))
			if err != nil {
				t.Fatal(err)
			}
			if err := instance.Start(); err != nil {
				t.Fatal(err)
			}
			defer func() {
				if err := instance.Close(); err != nil {
					t.Errorf("close embedded instance: %v", err)
				}
			}()

			client := socks.NewClient(N.SystemDialer, M.ParseSocksaddrHostPort(loopback, uint16(mixedPort)), socks.Version5, "", "")
			conn, err := client.DialContext(ctx, tc.network, destination)
			if err != nil {
				t.Fatalf("dial Mixed via SOCKS5: %v", err)
			}
			defer conn.Close()
			if err := conn.SetDeadline(time.Now().Add(probeTimeout)); err != nil {
				t.Fatal(err)
			}
			if _, err := io.WriteString(conn, requestPayload); err != nil {
				t.Fatal(err)
			}
			// SOCKS5's UDP reader receives the address header into this buffer too.
			reply := make([]byte, 2048)
			var n int
			if tc.network == "udp" {
				n, err = conn.Read(reply)
			} else {
				n, err = io.ReadFull(conn, reply[:len(replyPayload)])
			}
			select {
			case peerErr := <-relayResult:
				if peerErr != nil {
					t.Fatalf("SSR peer: %v (client read: %v)", peerErr, err)
				}
			case <-ctx.Done():
				t.Fatalf("no round trip through the SSR peer: %v (client read: %v)", ctx.Err(), err)
			}
			if err != nil || string(reply[:n]) != replyPayload {
				t.Fatalf("expected the SSR peer reply, got %q and %v", reply[:n], err)
			}
			t.Logf("Mixed/SOCKS5 %s round trip passed with an unpatched sing-box", tc.name)
		})
	}
}

func testConfig(mixedPort, relayPort int, method string, udpConnect bool) []byte {
	var udpRule string
	if udpConnect {
		udpRule = `"rules":[{"network":"udp","action":"route-options","udp_connect":true}],`
	}
	return fmt.Appendf(nil, `{
  "log":{"level":"warn"},
  "inbounds":[{"type":"mixed","tag":"mixed","listen":"127.0.0.1","listen_port":%d}],
  "outbounds":[{
    "type":"shadowsocksr","tag":"ssr","server":"127.0.0.1","server_port":%d,
    "method":%q,"password":%q,"protocol":"origin","obfs":"plain"
  }],
  "route":{%s"final":"ssr"}
}`, mixedPort, relayPort, method, fixturePassword, udpRule)
}

func freeTCPPort(t *testing.T) int {
	t.Helper()
	listener, err := net.ListenTCP("tcp4", &net.TCPAddr{IP: net.IPv4(127, 0, 0, 1)})
	if err != nil {
		t.Fatal(err)
	}
	port := listener.Addr().(*net.TCPAddr).Port
	if err := listener.Close(); err != nil {
		t.Fatal(err)
	}
	return port
}

// startRelay is a loopback fixture for SSR origin/plain. It deliberately reuses
// the codec to test the registry and data path, not third-party codec parity.
func startRelay(t *testing.T, network string, destination M.Socksaddr) (int, <-chan error) {
	t.Helper()
	codec, err := shadowstream.New(fixtureCipher, fixturePassword)
	if err != nil {
		t.Fatal(err)
	}
	result := make(chan error, 1)
	if network == "tcp" {
		listener, err := net.ListenTCP("tcp4", &net.TCPAddr{IP: net.IPv4(127, 0, 0, 1)})
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { _ = listener.Close() })
		go func() { result <- serveTCPRelay(listener, codec, destination) }()
		return listener.Addr().(*net.TCPAddr).Port, result
	}
	conn, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1)})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = conn.Close() })
	go func() { result <- serveUDPRelay(codec.PacketConn(conn), destination) }()
	return conn.LocalAddr().(*net.UDPAddr).Port, result
}

func serveTCPRelay(listener *net.TCPListener, codec *shadowstream.Cipher, destination M.Socksaddr) error {
	if err := listener.SetDeadline(time.Now().Add(probeTimeout)); err != nil {
		return err
	}
	conn, err := listener.AcceptTCP()
	if err != nil {
		return err
	}
	defer conn.Close()
	if err := conn.SetDeadline(time.Now().Add(probeTimeout)); err != nil {
		return err
	}
	stream := codec.StreamConn(conn)
	if err := checkRequest(stream, destination); err != nil {
		return err
	}
	_, err = io.WriteString(stream, replyPayload)
	return err
}

func serveUDPRelay(conn net.PacketConn, destination M.Socksaddr) error {
	if err := conn.SetDeadline(time.Now().Add(probeTimeout)); err != nil {
		return err
	}
	data := make([]byte, 2048)
	n, source, err := conn.ReadFrom(data)
	if err != nil {
		return err
	}
	packet := bytes.NewReader(data[:n])
	if err := checkRequest(packet, destination); err != nil {
		return err
	}
	if packet.Len() != 0 {
		return fmt.Errorf("SSR request contains %d trailing bytes", packet.Len())
	}
	var reply bytes.Buffer
	if err := M.SocksaddrSerializer.WriteAddrPort(&reply, destination); err != nil {
		return err
	}
	reply.WriteString(replyPayload)
	_, err = conn.WriteTo(reply.Bytes(), source)
	return err
}

func checkRequest(reader io.Reader, destination M.Socksaddr) error {
	actual, err := M.SocksaddrSerializer.ReadAddrPort(reader)
	if err != nil {
		return fmt.Errorf("decode target: %w", err)
	}
	if actual != destination {
		return fmt.Errorf("expected target %s, got %s", destination, actual)
	}
	request := make([]byte, len(requestPayload))
	if _, err := io.ReadFull(reader, request); err != nil {
		return err
	}
	if string(request) != requestPayload {
		return fmt.Errorf("unexpected relay request %q", request)
	}
	return nil
}
