// Package mobilehost runs the application inside an app-owned process.
package mobilehost

import (
	"context"
	"crypto/rand"
	"errors"
	"fmt"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"runtime"
	"sync"
	"time"

	"github.com/ackwrap/ackrun/internal/application"
	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/paths"
	"github.com/ackwrap/ackrun/internal/service"
)

type Backend struct {
	Endpoint string
	Token    string

	app        *application.Application
	server     *http.Server
	listener   *localListener
	releaseDir func() error
	hasVPN     bool
	closeOnce  sync.Once
	closeError error
}

func Start(dataDir string) (*Backend, error) {
	return StartWithVPN(dataDir, nil)
}

func StartWithVPN(dataDir string, vpn service.MobileVPN) (*Backend, error) {
	return startWithVPN(dataDir, vpn, runtime.GOOS == "ios")
}

func startWithVPN(dataDir string, vpn service.MobileVPN, handoff bool) (*Backend, error) {
	if filepath.Clean(dataDir) != dataDir || !filepath.IsAbs(dataDir) {
		return nil, errors.New("the backend requires an absolute app data directory")
	}
	if err := os.MkdirAll(dataDir, 0700); err != nil {
		return nil, fmt.Errorf("create app data directory: %w", err)
	}
	releaseDir, err := lockDataDir(dataDir)
	if err != nil {
		return nil, fmt.Errorf("lock app data directory: %w", err)
	}
	socket, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		return nil, errors.Join(fmt.Errorf("listen for local management: %w", err), releaseDir())
	}
	token := rand.Text()
	app, err := application.New(application.Options{
		Paths: paths.ForDataDir(dataDir), APIToken: token, ListenAddr: socket.Addr().String(), MobileVPN: vpn,
	})
	if err != nil {
		return nil, errors.Join(err, socket.Close(), releaseDir())
	}
	if err := app.Start(); err != nil {
		return nil, errors.Join(err, app.Close(), socket.Close(), releaseDir())
	}
	listener := &localListener{Listener: socket, sockets: make(map[*localConn]struct{})}
	backend := &Backend{
		Endpoint:   "http://" + listener.Addr().String(),
		Token:      token,
		app:        app,
		listener:   listener,
		releaseDir: releaseDir,
		hasVPN:     vpn != nil,
	}
	backend.server = &http.Server{
		Handler:           app.Handler(),
		ReadHeaderTimeout: 10 * time.Second,
	}
	if handoff {
		listener.enableHandoff(backend.server)
	}
	go func() {
		if err := backend.server.Serve(listener); err != nil && !errors.Is(err, http.ErrServerClosed) {
			logging.Error("mobile.backend", "local management server stopped: %v", err)
		}
	}()
	app.ResumeAckTierAsync()
	if vpn == nil {
		go func() {
			if err := app.StartCoreIfConfigured(); err != nil && !errors.Is(err, application.ErrClosed) {
				logging.Error("mobile.backend", "embedded core startup failed: %v", err)
			}
		}()
	}
	logging.Info("mobile.backend", "local management server started")
	return backend, nil
}

func (backend *Backend) ConnectVPN() error {
	return backend.connectVPN(runtime.GOOS == "ios")
}

func (backend *Backend) connectVPN(packetTunnel bool) error {
	if !backend.hasVPN {
		return errors.New("No system VPN host is attached to this backend")
	}
	err := backend.app.ConnectVPN()
	if err != nil && packetTunnel {
		// Returning an error tears down the iOS Packet Tunnel extension.
		// Android observes recovery separately on its service queue.
		ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
		defer cancel()
		backend.app.WaitForAckTierResume(ctx)
	}
	return err
}

func (backend *Backend) MeshResumePending() bool {
	return backend.hasVPN && backend.app.AckTierResumePending()
}

func (backend *Backend) VPNTrafficTotals() (upload, download int64, ok bool) {
	if !backend.hasVPN {
		return 0, 0, false
	}
	return backend.app.VPNTrafficTotals()
}

func (backend *Backend) DisconnectVPN() error {
	if !backend.hasVPN {
		return nil
	}
	return backend.app.DisconnectVPN()
}

func (backend *Backend) Close() error {
	backend.closeOnce.Do(func() {
		ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
		defer cancel()
		var closeHTTPError error
		if err := backend.server.Shutdown(ctx); err != nil {
			logging.Error("mobile.backend", "graceful HTTP shutdown failed: %v", err)
			closeHTTPError = backend.server.Close()
		}
		backend.listener.closeRemaining()
		backend.closeError = errors.Join(closeHTTPError, backend.app.Close(), backend.releaseDir())
		logging.Info("mobile.backend", "local management server stopped")
	})
	return backend.closeError
}

// HTTP shutdown does not own a connection after a WebSocket upgrade.
type localListener struct {
	net.Listener
	mu       sync.Mutex
	sockets  map[*localConn]struct{}
	stopping bool
}

// On iOS the extension cannot start until the app releases its data directory.
// net/http leaves speculative StateNew sockets open for at least five seconds
// during Shutdown. Drain active requests normally, including configuration saves.
func (listener *localListener) enableHandoff(server *http.Server) {
	server.ConnState = func(conn net.Conn, state http.ConnState) {
		if state == http.StateActive {
			listener.mu.Lock()
			conn.(*localConn).used = true
			listener.mu.Unlock()
		}
	}
	server.RegisterOnShutdown(func() {
		var unused []*localConn
		listener.mu.Lock()
		listener.stopping = true
		for conn := range listener.sockets {
			if !conn.used {
				unused = append(unused, conn)
			}
		}
		listener.mu.Unlock()
		for _, conn := range unused {
			_ = conn.Close()
		}
	})
}

func (listener *localListener) Accept() (net.Conn, error) {
	raw, err := listener.Listener.Accept()
	if err != nil {
		return nil, err
	}
	conn := &localConn{Conn: raw, listener: listener}
	listener.mu.Lock()
	if listener.stopping {
		listener.mu.Unlock()
		_ = raw.Close()
		return nil, net.ErrClosed
	}
	listener.sockets[conn] = struct{}{}
	listener.mu.Unlock()
	return conn, nil
}

func (listener *localListener) closeRemaining() {
	listener.mu.Lock()
	sockets := listener.sockets
	listener.sockets = make(map[*localConn]struct{})
	listener.mu.Unlock()
	for conn := range sockets {
		_ = conn.Close()
	}
}

type localConn struct {
	net.Conn
	listener *localListener
	used     bool // guarded by listener.mu
}

func (conn *localConn) Close() error {
	conn.listener.mu.Lock()
	delete(conn.listener.sockets, conn)
	conn.listener.mu.Unlock()
	return conn.Conn.Close()
}
