package service

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"strings"
	"testing"
	"time"

	"github.com/sagernet/sing-box/log"
	M "github.com/sagernet/sing/common/metadata"
	N "github.com/sagernet/sing/common/network"
	"github.com/sagernet/sing/protocol/socks"

	"github.com/ackwrap/ackrun/internal/model"
)

func TestEmbeddedLogWriterKeepsSeverityAndLegacySource(t *testing.T) {
	logs := NewCoreLogService()
	writer := embeddedLogWriter{level: log.LevelInfo, emit: func(level, line string) {
		logs.Append(level, 1, line)
	}}
	writer.WriteMessage(log.LevelDebug, "below configured level")
	writer.WriteMessage(log.LevelInfo, "started")
	writer.WriteMessage(log.LevelWarn, "recoverable")
	writer.WriteMessage(log.LevelError, "failed")

	entries := logs.List(0)
	if len(entries) != 3 {
		t.Fatalf("got %d entries at info level, want 3", len(entries))
	}
	for i, want := range []struct{ level, source, line string }{
		{"info", "stdout", "started"},
		{"warn", "stderr", "recoverable"},
		{"error", "stderr", "failed"},
	} {
		if got := entries[i]; got.Level != want.level || got.Source != want.source || got.Line != want.line {
			t.Errorf("entry %d = %+v, want %+v", i, got, want)
		}
	}
}

func TestEmbeddedLibraryConstructsTUNWithoutStartingIt(t *testing.T) {
	tun := `{"type":"tun","tag":"fixture-tun","address":["172.19.0.1/30"],"auto_route":false,"stack":"system"}`
	mixed := `{"type":"mixed","tag":"fixture-mixed","listen":"127.0.0.1","listen_port":17890}`
	for _, inbound := range []string{tun, tun + "," + mixed} {
		config := fmt.Appendf(nil, `{"inbounds":[%s],"outbounds":[{"type":"direct","tag":"direct"}]}`, inbound)
		instance, err := NewEmbeddedCore().New(t.Context(), config, nil)
		if err != nil {
			t.Fatal(err)
		}
		// Intentionally no Start: no TUN interface or route is created.
		if err := instance.Close(); err != nil {
			t.Fatal(err)
		}
	}
}

func TestEmbeddedIgnoresLegacyExternalDashboardOptions(t *testing.T) {
	_, options, err := decodeEmbeddedOptions(t.Context(), []byte(`{
		"experimental":{"clash_api":{
			"external_controller":"127.0.0.1:19090","secret":"fixture",
			"external_ui":"dash/zashboard","external_ui_download_url":"https://example.invalid/panel.zip",
			"external_ui_download_detour":"missing-obsolete-outbound"
		}}
	}`))
	if err != nil {
		t.Fatal(err)
	}
	clash := options.Experimental.ClashAPI
	if clash.ExternalUI != "" || clash.ExternalUIDownloadURL != "" || clash.ExternalUIDownloadDetour != "" {
		t.Fatal("retired dashboard options reached the embedded core")
	}
	if clash.ExternalController != "127.0.0.1:19090" || clash.Secret != "fixture" {
		t.Fatal("Clash API settings were removed with the retired dashboard")
	}
}

func TestEmbeddedRejectsUnsupportedTUNStackDuringValidation(t *testing.T) {
	err := checkEmbeddedConfig(NewEmbeddedCore(), []byte(`{"inbounds":[{"type":"tun","stack":"go"}]}`))
	if err == nil || !strings.Contains(err.Error(), "inbounds[0].stack") {
		t.Fatalf("unsupported TUN stack was not caught in preflight: %v", err)
	}
}

func TestEmbeddedRejectsNaiveCertificatePins(t *testing.T) {
	for _, pin := range []string{
		`"certificate_sha256":["dd9dd03d942400ad4c1400879bda98f4fa097183aa9a91a1423cdd42a3e183d7"]`,
		`"certificate_public_key_sha256":["AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE="]`,
	} {
		config := fmt.Appendf(nil, `{"outbounds":[{"type":"naive","server":"127.0.0.1","server_port":443,
			"tls":{"enabled":true,%s}}]}`, pin)
		if err := checkEmbeddedConfig(NewEmbeddedCore(), config); err == nil || !strings.Contains(err.Error(), "NaiveProxy does not support certificate pinning") {
			t.Fatalf("NaiveProxy certificate pin must be rejected during validation: %v", err)
		}
	}
}

func TestEmbeddedRejectsVPNHostHelpers(t *testing.T) {
	for _, test := range []struct {
		endpoint, message string
	}{
		{`"type":"tailscale","ssh_server":true`, "Tailscale ssh_server"},
		{`"type":"openconnect","csd":{"wrapper_path":"/test-helper"}`, "OpenConnect external verification scripts"},
		{`"type":"openconnect","hip":{"wrapper_path":"/test-helper"}`, "OpenConnect external verification scripts"},
		{`"type":"openconnect","tncc":{"wrapper_path":"/test-helper"}`, "OpenConnect external verification scripts"},
		{`"type":"openvpn-client","netns":"test-namespace"`, "netns or protect_path on endpoints"},
		{`"type":"tailscale","protect_path":"/test-socket"`, "netns or protect_path on endpoints"},
	} {
		config := fmt.Appendf(nil, `{"endpoints":[{%s}]}`, test.endpoint)
		if err := checkEmbeddedConfig(NewEmbeddedCore(), config); err == nil || !strings.Contains(err.Error(), test.message) {
			t.Errorf("preflight did not reject %s: %v", test.message, err)
		}
	}
}

func TestEmbeddedWireGuardInactiveOnDemand(t *testing.T) {
	svc := &ConfigGeneratorService{}
	endpoint, err := svc.generateWireGuardEndpoint(&model.Node{Type: "wireguard", RawJSON: `{"type":"wireguard","on_demand":false,"address":["10.0.0.2/32"],"private_key":"AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE=","peers":[{"address":"192.0.2.1","port":51820,"public_key":"AgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgI=","allowed_ips":["0.0.0.0/0"]}]}`}, "synthetic-wg", nil)
	if err != nil {
		t.Fatal(err)
	}
	data, err := json.Marshal(map[string]any{"endpoints": []any{endpoint}, "outbounds": []any{map[string]any{"type": "direct", "tag": "direct"}}})
	if err != nil {
		t.Fatal(err)
	}
	if err := checkEmbeddedConfig(NewEmbeddedCore(), data); err != nil {
		t.Fatal(err)
	}
}

func TestEmbeddedDiagnosticRedactsConnectionValues(t *testing.T) {
	value := map[string]any{"server": "192.0.2.1", "uuid": "synthetic-uuid", "tls": map[string]any{"server_name": "synthetic.example.test"}, "peers": []any{map[string]any{"address": "192.0.2.2", "private_key": "synthetic-private"}}}
	message := embeddedDiagnostic("192.0.2.1 synthetic-uuid synthetic.example.test 192.0.2.2 synthetic-private", value)
	if strings.Contains(message, "synthetic") || strings.Contains(message, "192.0.2.") {
		t.Fatal("diagnostic contained connection values")
	}
}

func TestEmbeddedDiagnosticRedactsVPNCredentials(t *testing.T) {
	var value any
	if err := json.Unmarshal([]byte(`{"endpoints":[
		{"type":"tailscale","auth_key":"synthetic-auth-key","control_url":"https://synthetic.invalid"},
		{"type":"openconnect","cookie":"synthetic-cookie","token":{"pin":"synthetic-pin"}},
		{"type":"openvpn-client","static_key":["synthetic-static-key"],"tls":{"control_wrap":{"key":["synthetic-wrap-key"]}}}
	]}`), &value); err != nil {
		t.Fatal(err)
	}
	message := embeddedDiagnostic("synthetic-auth-key https://synthetic.invalid synthetic-cookie synthetic-pin synthetic-static-key synthetic-wrap-key", value)
	if strings.Contains(message, "synthetic") {
		t.Fatal("diagnostic exposed a VPN connection value")
	}
}

func TestEmbeddedLibrarySSRDomainUDP(t *testing.T) {
	for _, connected := range []bool{false, true} {
		t.Run(fmt.Sprintf("udp_connect=%t", connected), func(t *testing.T) {
			ctx, cancel := context.WithTimeout(t.Context(), 5*time.Second)
			defer cancel()
			udp, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1)})
			if err != nil {
				t.Fatal(err)
			}
			defer udp.Close()
			mixed, err := net.Listen("tcp4", "127.0.0.1:0")
			if err != nil {
				t.Fatal(err)
			}
			mixedPort := mixed.Addr().(*net.TCPAddr).Port
			_ = mixed.Close()
			var routeOptions string
			if connected {
				routeOptions = `,"rules":[{"network":"udp","action":"route-options","udp_connect":true}]`
			}
			config := fmt.Appendf(nil, `{
				"log":{"level":"warn"},
				"inbounds":[{"type":"mixed","tag":"mixed","listen":"127.0.0.1","listen_port":%d}],
				"outbounds":[{"type":"shadowsocksr","tag":"ssr","server":"127.0.0.1","server_port":%d,
					"method":"none","protocol":"origin","obfs":"plain","password":"fixture-only"}],
				"route":{"final":"ssr"%s}
			}`, mixedPort, udp.LocalAddr().(*net.UDPAddr).Port, routeOptions)
			instance, err := NewEmbeddedCore().New(ctx, config, nil)
			if err != nil {
				t.Fatal(err)
			}
			defer func() {
				if err := instance.Close(); err != nil {
					t.Error(err)
				}
			}()
			if err := instance.Start(); err != nil {
				t.Fatal(err)
			}
			destination := M.ParseSocksaddr("test.ackwrap.invalid:8443")
			peer := make(chan error, 1)
			go func() { peer <- echoEmbeddedSSRDatagram(udp, destination) }()

			client := socks.NewClient(N.SystemDialer, M.ParseSocksaddrHostPort("127.0.0.1", uint16(mixedPort)), socks.Version5, "", "")
			conn, err := client.DialContext(ctx, "udp", destination)
			if err != nil {
				t.Fatal(err)
			}
			defer conn.Close()
			if err := conn.SetDeadline(time.Now().Add(5 * time.Second)); err != nil {
				t.Fatal(err)
			}
			if _, err := io.WriteString(conn, "embedded SSR datagram"); err != nil {
				t.Fatal(err)
			}
			response := make([]byte, 1024)
			n, err := conn.Read(response)
			if peerErr := <-peer; peerErr != nil {
				t.Fatal(peerErr)
			}
			if err != nil || string(response[:n]) != "embedded SSR datagram" {
				t.Fatalf("SSR reply = %q, %v", response[:n], err)
			}
		})
	}
}

// The origin/plain/none peer speaks only the UDP address header and echoes the
// payload. It never resolves or connects to the synthetic destination.
func echoEmbeddedSSRDatagram(conn *net.UDPConn, destination M.Socksaddr) error {
	if err := conn.SetDeadline(time.Now().Add(5 * time.Second)); err != nil {
		return err
	}
	buf := make([]byte, 1024)
	n, source, err := conn.ReadFromUDP(buf)
	if err != nil {
		return err
	}
	packet := bytes.NewReader(buf[:n])
	target, err := M.SocksaddrSerializer.ReadAddrPort(packet)
	if err != nil || target != destination {
		return fmt.Errorf("SSR packet did not preserve the domain target: %v", err)
	}
	_, err = conn.WriteToUDP(buf[:n], source)
	return err
}
