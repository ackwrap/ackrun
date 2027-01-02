package service

import (
	"bytes"
	"context"
	"encoding/json"
	"encoding/pem"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/log"
	"github.com/sagernet/sing/common/buf"
	"github.com/sagernet/sing/common/bufio"
	E "github.com/sagernet/sing/common/exceptions"
	M "github.com/sagernet/sing/common/metadata"
	N "github.com/sagernet/sing/common/network"
	"github.com/sagernet/sing/protocol/socks"
	singservice "github.com/sagernet/sing/service"

	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/parser"
	transport "github.com/ackwrap/ackrun/internal/protocol/tsubasa/transport"
)

type tsubasaPacketSink struct {
	N.PacketConn
	reply chan M.Socksaddr
}

func (s *tsubasaPacketSink) WritePacket(b *buf.Buffer, from M.Socksaddr) error {
	defer b.Release()
	s.reply <- from
	return nil
}

func checkTsubasaUDPConnect(t *testing.T, core *embeddedLibraryInstance, outbound adapter.Outbound) {
	t.Helper()
	dest := M.ParseSocksaddr("192.0.2.33:12345")
	inbound, app := net.Pipe()
	defer app.Close()
	defer inbound.Close()
	sink := &tsubasaPacketSink{bufio.NewUnbindPacketConnWithAddr(inbound, dest), make(chan M.Socksaddr, 1)}
	manager := singservice.FromContext[adapter.ConnectionManager](core.ctx)
	manager.NewPacketConnection(core.ctx, outbound, sink, adapter.InboundContext{UDPConnect: true, Destination: dest}, nil)
	_ = app.SetDeadline(time.Now().Add(3 * time.Second))
	if _, err := app.Write([]byte("test")); err != nil {
		t.Fatal(err)
	}
	select {
	case from := <-sink.reply:
		if from != dest {
			t.Fatal("udp_connect returned the wrong source address or port")
		}
	case <-time.After(3 * time.Second):
		t.Fatal("udp_connect did not return a packet")
	}
}

func TestEmbeddedTsubasaTimeout(t *testing.T) {
	silent, err := net.ListenPacket("udp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer silent.Close()
	data := fmt.Sprintf(`{"outbounds":[{"type":"tsubasa","tag":"silent","server":"127.0.0.1","server_port":%d,"password":"fixture","connect_timeout":"250ms"}]}`, silent.LocalAddr().(*net.UDPAddr).Port)
	svc := startRuleTestCore(t, data, false)
	out, ok := svc.embeddedRun.instance.(*embeddedLibraryInstance).Outbound().Outbound("silent")
	if !ok {
		t.Fatal("missing silent outbound")
	}
	dest := M.ParseSocksaddr("echo.invalid:443")
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	result := make(chan error, 3)
	for _, network := range []string{"tcp", "udp", "packet"} {
		go func() {
			if network == "packet" {
				_, err := out.ListenPacket(ctx, dest)
				result <- err
				return
			}
			_, err := out.DialContext(ctx, network, dest)
			result <- err
		}()
	}
	timer := time.NewTimer(3 * time.Second)
	defer timer.Stop()
	for range 3 {
		select {
		case err := <-result:
			if err == nil || E.IsClosedOrCanceled(err) {
				t.Fatal("node failure did not reach URLTest as a dial failure")
			}
		case <-timer.C:
			t.Fatal("unbounded first handshake or shared session wait")
		}
	}
	caller, stop := context.WithTimeout(t.Context(), time.Millisecond)
	defer stop()
	if _, err = out.DialContext(caller, "tcp", dest); !errors.Is(err, context.DeadlineExceeded) {
		t.Fatal("lost caller deadline")
	}
	cancel()
	if _, err = out.ListenPacket(ctx, dest); !errors.Is(err, context.Canceled) {
		t.Fatal("lost caller cancellation")
	}
}

type tsubasaDrainSocket struct {
	net.PacketConn
	closing, resume chan struct{}
}

func (s *tsubasaDrainSocket) Close() error {
	close(s.closing)
	<-s.resume
	return s.PacketConn.Close()
}

func TestTsubasaConcurrentRenewal(t *testing.T) {
	udp, err := net.ListenPacket("udp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer udp.Close()
	cfg := transport.Config{Password: "renewal-fixture", DisableCalibration: true}
	server, err := transport.NewServer(cfg, func(_, _ string, conn *transport.Conn) {
		defer conn.Close()
		_, _ = io.Copy(conn, conn)
	})
	if err != nil {
		t.Fatal(err)
	}
	defer server.Shutdown()
	go server.Serve(udp)

	// Hold the first hop in Dial, then hold the old socket in Close.
	// The next hop must be interrupted by Client.Close.
	cfg.Hop = 250 * time.Millisecond
	old := &tsubasaDrainSocket{closing: make(chan struct{}), resume: make(chan struct{})}
	renewing, resume := make(chan struct{}), make(chan struct{})
	next, canceled := make(chan struct{}), make(chan struct{})
	var calls atomic.Int32
	dial := func(ctx context.Context) (net.PacketConn, net.Addr, error) {
		switch calls.Add(1) {
		case 1:
			pc, err := net.ListenPacket("udp4", "127.0.0.1:0")
			if err != nil {
				return nil, nil, err
			}
			old.PacketConn = pc
			return old, udp.LocalAddr(), nil
		case 2:
			close(renewing)
			select {
			case <-resume:
			case <-ctx.Done():
				return nil, nil, ctx.Err()
			}
			pc, err := net.ListenPacket("udp4", "127.0.0.1:0")
			return pc, udp.LocalAddr(), err
		case 3:
			close(next)
			defer close(canceled)
		}
		<-ctx.Done()
		return nil, nil, ctx.Err()
	}
	client, err := transport.NewClient(cfg, []transport.ServerDialer{{Dial: dial}})
	if err != nil {
		t.Fatal(err)
	}
	done := make(chan struct{})
	stop := sync.OnceFunc(func() {
		go func() {
			_ = client.Close()
			close(done)
		}()
	})
	defer stop()
	release := sync.OnceFunc(func() { close(old.resume) })
	defer release()
	wait := func(ch <-chan struct{}, event string) {
		t.Helper()
		select {
		case <-ch:
		case <-time.After(4 * time.Second):
			t.Fatalf("timed out waiting for %s", event)
		}
	}
	ctx, cancel := context.WithTimeout(t.Context(), 15*time.Second)
	defer cancel()
	conn, err := client.DialContext(ctx, "tcp", "echo.invalid:443")
	if err != nil {
		t.Fatal(err)
	}
	echo := func(c net.Conn) {
		t.Helper()
		_ = c.SetDeadline(time.Now().Add(2 * time.Second))
		if _, err := io.WriteString(c, "hop"); err != nil {
			t.Fatal(err)
		}
		var reply [3]byte
		if _, err := io.ReadFull(c, reply[:]); err != nil || string(reply[:]) != "hop" {
			t.Fatalf("stream echo failed: %v", err)
		}
	}
	echo(conn)
	wait(renewing, "background renewal")
	echo(conn)
	short, end := context.WithTimeout(ctx, time.Second)
	defer end()
	var stream *transport.Conn
	var streamErr error
	var opening sync.WaitGroup
	opening.Go(func() { stream, streamErr = client.DialContext(short, "tcp", "echo.invalid:443") })
	pc, packetErr := client.ListenPacket(short)
	opening.Wait()
	if streamErr != nil || packetErr != nil {
		t.Fatalf("new connections during renewal: TCP %v, UDP %v", streamErr, packetErr)
	}
	end()
	if _, err = client.ListenPacket(short); !errors.Is(err, context.Canceled) {
		t.Fatalf("lost cancellation during renewal: %v", err)
	}
	echo(stream)
	_ = pc.SetDeadline(time.Now().Add(2 * time.Second))
	dest := M.ParseSocksaddr("echo.invalid:53")
	if _, err = pc.WriteTo([]byte("udp"), dest); err != nil {
		t.Fatal(err)
	}
	var reply [3]byte
	if n, from, err := pc.ReadFrom(reply[:]); err != nil || n != 3 || string(reply[:]) != "udp" || from.String() != dest.String() {
		t.Fatalf("datagram echo during renewal failed: %v", err)
	}
	close(resume)
	wait(old.closing, "old socket drain")
	// A slow socket close must not prevent traffic on the replacement.
	timer := time.AfterFunc(3*time.Second, release)
	echo(stream)
	if !timer.Stop() {
		t.Fatal("stream blocked on the old socket close")
	}
	release()
	wait(next, "second renewal")
	stop()
	wait(canceled, "renewal cancellation")
	wait(done, "client shutdown")
	if _, err = client.ListenPacket(ctx); !errors.Is(err, net.ErrClosed) {
		t.Fatalf("closed client reused the old session: %v", err)
	}
}

func TestEmbeddedTsubasaStreams(t *testing.T) {
	t.Run("single", func(t *testing.T) { checkTsubasaStreams(t, false) })
	t.Run("ports", func(t *testing.T) { checkTsubasaStreams(t, true) })
}

func checkTsubasaStreams(t *testing.T, multiPort bool) {
	t.Helper()
	probe := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		// URLTest discards sub-millisecond responses.
		time.Sleep(3 * time.Millisecond)
		w.WriteHeader(http.StatusNoContent)
	}))
	defer probe.Close()
	cert := pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: probe.Certificate().Raw})
	udp, err := net.ListenPacket("udp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer udp.Close()
	server, err := transport.NewServer(transport.Config{Password: "fixture-only", FEC: true}, func(network, address string, conn *transport.Conn) {
		defer conn.Close()
		if network == "tcp" && address == probe.Listener.Addr().String() {
			if upstream, err := net.DialTimeout("tcp", address, time.Second); err == nil {
				defer upstream.Close()
				_ = bufio.CopyConn(t.Context(), conn, upstream)
			}
			return
		}
		// Echo all other requested destinations without connecting to them.
		b := make([]byte, 4096)
		for {
			n, err := conn.Read(b)
			if err != nil {
				return
			}
			if _, err = conn.Write(append([]byte(network+" "+address+" "), b[:n]...)); err != nil {
				return
			}
		}
	})
	if err != nil {
		t.Fatal(err)
	}
	defer server.Shutdown()
	done := make(chan error, 1)
	go func() { done <- server.Serve(udp) }()
	ctx, cancel := context.WithTimeout(t.Context(), 15*time.Second)
	defer cancel()
	port := udp.LocalAddr().(*net.UDPAddr).Port
	endpoint := fmt.Sprintf("relay.invalid:%d?", port)
	if multiPort {
		// Only the second allowed port responds. The URI authority must not
		// override the port list or prevent the handshake from finishing.
		silent, err := net.ListenPacket("udp4", "127.0.0.1:0")
		if err != nil {
			t.Fatal(err)
		}
		defer silent.Close()
		endpoint = fmt.Sprintf("relay.invalid:1?ports=%d,%d&", silent.LocalAddr().(*net.UDPAddr).Port, port)
	}
	node, err := parser.ParseProxyURI("tsubasa://fixture-only@" + endpoint + "paths=2&fec=true&mtu=1280#fixture")
	if err != nil || node.UnsupportedReason != "" {
		t.Fatal("fixture was not imported")
	}
	gen := ConfigGeneratorService{}
	out, err := gen.generateNodeOutbound(&model.Node{Type: node.Type, RawJSON: node.RawJSON}, "fixture", map[string]any{"server": "resolver"})
	if err != nil {
		t.Fatal(err)
	}
	raw, err := json.Marshal(out)
	if err != nil {
		t.Fatal(err)
	}
	data := fmt.Appendf(nil, `{"certificate":{"store":"none","certificate":%q},"dns":{"servers":[{"type":"hosts","tag":"resolver","predefined":{"relay.invalid":"127.0.0.1"}}]},"outbounds":[%s],"route":{"final":"fixture"}}`, cert, raw)
	instance, err := NewEmbeddedCore().New(ctx, data, nil)
	if err != nil {
		t.Fatal(err)
	}
	if err := instance.Start(); err != nil {
		instance.Close()
		t.Fatal(err)
	}
	defer func() {
		if instance != nil {
			instance.Close()
		}
	}()
	core := instance.(*embeddedLibraryInstance)
	outbound, ok := core.Outbound().Outbound("fixture")
	if !ok || outbound.Type() != "tsubasa" {
		t.Fatal("missing Tsubasa outbound")
	}
	rec := httptest.NewRecorder()
	core.clashReads.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/proxies", nil))
	var response struct {
		Proxies map[string]struct {
			Type    string
			UDP     bool
			History []any
		}
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &response); err != nil {
		t.Fatal(err)
	}
	if item := response.Proxies["fixture"]; item.Type != "Tsubasa" || !item.UDP || item.History == nil || response.Proxies["GLOBAL"].Type != "Fallback" {
		t.Fatal("incorrect Clash proxy metadata")
	}
	checkConn := func(network string) {
		t.Helper()
		dest := M.ParseSocksaddr("echo.invalid:443")
		conn, err := outbound.DialContext(ctx, network, dest)
		if err != nil {
			t.Fatal(err)
		}
		defer conn.Close()
		if err = conn.SetDeadline(time.Now().Add(4 * time.Second)); err != nil {
			t.Fatal(err)
		}
		if _, err = io.WriteString(conn, "ok"); err != nil {
			t.Fatal(err)
		}
		want := network + " " + dest.String() + " ok"
		reply := make([]byte, len(want))
		if _, err = io.ReadFull(conn, reply); err != nil || string(reply) != want {
			t.Fatalf("%s stream echo failed: %v", network, err)
		}
	}
	checkConn("tcp")
	checkConn("udp")
	checkTsubasaUDPConnect(t, core, outbound)
	keeper, ok := outbound.(adapter.IdleConnectionKeeper)
	if !ok {
		t.Fatal("missing idle session management")
	}
	manager := singservice.FromContext[adapter.ConnectionManager](core.ctx)
	idle := func() bool { return manager.Count() == 0 }
	if idle() {
		t.Fatal("missing tracked Tsubasa socket")
	}
	keeper.SetKeepIdleConnections(false)
	awaitPolicyEvent(t, "Tsubasa deselection cleanup", idle)
	if delay, err := core.probeProxyDelay(ctx, "fixture", probe.URL, 4*time.Second); err != nil || delay < 1 {
		t.Fatalf("Tsubasa URLTest failed: %v", err)
	}
	awaitPolicyEvent(t, "Tsubasa probe cleanup", idle)
	if delays, err := core.probeGroupDelay(ctx, "GLOBAL", probe.URL, 4*time.Second); err != nil || delays["fixture"] < 1 {
		t.Fatalf("Tsubasa group URLTest failed: %v", err)
	}
	awaitPolicyEvent(t, "Tsubasa group probe cleanup", idle)
	pc, err := outbound.ListenPacket(ctx, M.Socksaddr{})
	if err != nil {
		t.Fatal(err)
	}
	defer pc.Close()
	keeper.CloseIdleConnections()
	if err = pc.SetDeadline(time.Now().Add(5 * time.Second)); err != nil {
		t.Fatal(err)
	}
	for _, dest := range []M.Socksaddr{M.ParseSocksaddr("one.invalid:53"), M.ParseSocksaddr("[2001:db8::1]:8443")} {
		if _, err = pc.WriteTo([]byte("ok"), dest); err != nil {
			t.Fatal(err)
		}
		reply := make([]byte, 1024)
		n, from, err := pc.ReadFrom(reply)
		if err != nil || from.String() != dest.String() || string(reply[:n]) != "udp "+dest.String()+" ok" {
			t.Fatalf("multi-target UDP echo failed: %v", err)
		}
	}
	keeper.SetKeepIdleConnections(true)
	outbound.(adapter.InterfaceUpdateListener).InterfaceUpdated(ctx)
	checkConn("tcp")
	_ = pc.Close() // a handle from the old network cannot release a new session
	keeper.CloseIdleConnections()
	awaitPolicyEvent(t, "Tsubasa forced idle cleanup", idle)
	if err = instance.Close(); err != nil {
		t.Fatal(err)
	}
	instance = nil
	if _, err = outbound.ListenPacket(ctx, M.Socksaddr{}); !errors.Is(err, net.ErrClosed) {
		t.Fatalf("stopped outbound reopened: %v", err)
	}
	select {
	case err := <-done:
		t.Fatalf("server exited early: %v", err)
	default:
	}
}

func TestEmbeddedTsubasaPolicyReload(t *testing.T) {
	const direct = `{"outbounds":[{"type":"direct","tag":"exit"}]}`
	svc := startRuleTestCore(t, direct, false)
	reads, err := svc.ClashReadHandler()
	if err != nil {
		t.Fatal(err)
	}
	publishTestPolicy(t, svc, []byte(`{"outbounds":[{"type":"tsubasa","tag":"exit","server":"127.0.0.1","server_port":15300,"password":"fixture","udp":false}]}`), nil)
	check := func(want string) {
		t.Helper()
		rec := httptest.NewRecorder()
		reads.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/proxies", nil))
		var response struct {
			Proxies map[string]struct{ Type string }
		}
		if json.Unmarshal(rec.Body.Bytes(), &response) != nil || response.Proxies["exit"].Type != want {
			t.Fatal("stale proxy type after policy replacement")
		}
	}
	check("Tsubasa")
	core := svc.embeddedRun.instance.(*embeddedLibraryInstance)
	out, ok := core.Outbound().Outbound("exit")
	if !ok || strings.Join(out.Network(), ",") != "tcp" {
		t.Fatal("UDP-disabled outbound advertised UDP")
	}
	if _, err := out.ListenPacket(t.Context(), M.Socksaddr{}); !errors.Is(err, net.UnknownNetworkError("udp")) {
		t.Fatal("UDP-disabled outbound attempted a connection")
	}
	publishTestPolicy(t, svc, []byte(direct), nil)
	check("Direct")
}

func TestTsubasaDiagnosticAndPreview(t *testing.T) {
	cfg := map[string]any{
		"type": "tsubasa", "servers": []any{"backup.invalid:443", "[2001:db8::2]:1234"},
		"also": []string{"192.0.2.2:443", "2001:db8::3"}, "look_name": "one.invalid,two.invalid three.invalid",
	}
	const message = "backup.invalid [2001:db8::2]:1234 2001:db8::2 192.0.2.2 2001:db8::3 three.invalid two.invalid one.invalid"
	for _, line := range []string{embeddedDiagnostic(message, cfg), redactConfigValuesFromMessage(message, cfg)} {
		if strings.Contains(line, "invalid") || strings.Contains(line, "db8") || strings.Contains(line, "192.0.") {
			t.Fatal("Tsubasa diagnostic exposed a connection value")
		}
	}
	for _, value := range []any{true, false, "private"} {
		cfg["obfs"] = value
		preview := redactConfigAccessTokens(cfg).(map[string]any)
		if value == "private" && preview["obfs"] != "[REDACTED]" || value != "private" && preview["obfs"] != value {
			t.Fatal("wrong obfs redaction")
		}
	}
}

func TestEmbeddedTsubasaValidation(t *testing.T) {
	for _, options := range []string{
		`"paths":2`, `"password":"fixture","paths":17`, `"password":"fixture","look":"quic","obfs":true`, `"password":"fixture","keep_alive":"-1s"`,
		`"password":"fixture","ports":[443,443]`, `"password":"fixture","ports":[0]`, `"password":"fixture","ports":[1,2,3,4,5,6,7,8,9]`,
	} {
		raw := fmt.Appendf(nil, `{"outbounds":[{"type":"tsubasa","server":"127.0.0.1","server_port":15300,%s}]}`, options)
		if err := checkEmbeddedConfig(NewEmbeddedCore(), raw); err == nil {
			t.Fatal("accepted invalid Tsubasa options")
		}
	}
}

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
