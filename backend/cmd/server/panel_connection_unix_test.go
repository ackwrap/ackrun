//go:build linux || darwin

package main

import (
	"context"
	"errors"
	"io"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/ackwrap/ackrun/internal/api"
	"github.com/gin-gonic/gin"
)

func TestManagedUnixPanelSocket(t *testing.T) {
	if os.Geteuid() != 0 {
		t.Skip("managed panel sockets require a root-owned directory")
	}
	dir, err := os.MkdirTemp("/tmp", "ackwrap-panel-")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.Remove(dir) })
	path := filepath.Join(dir, "management.sock")
	stale, err := net.ListenUnix("unix", &net.UnixAddr{Name: path, Net: "unix"})
	if err != nil {
		t.Fatal(err)
	}
	stale.SetUnlinkOnClose(false)
	if err := stale.Close(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.Remove(path) })

	const token = "synthetic-managed-panel-token"
	router := gin.New()
	router.Use(api.SecurityMiddleware(token))
	router.GET("/api/v1/runtime", func(c *gin.Context) {
		host, _, err := net.SplitHostPort(c.Request.RemoteAddr)
		if err != nil || host != "127.0.0.1" {
			t.Errorf("expected a local request, got %q", c.Request.RemoteAddr)
		}
		c.Status(http.StatusNoContent)
	})
	server := &http.Server{Addr: "127.0.0.1:0", Handler: router}
	serverErrors, err := startHTTPServerAndCore(server, func() (net.Listener, error) {
		return listenUnixPanel(dir)
	}, nil, func() {}, func() error { return nil })
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = server.Close() })

	transport := &http.Transport{DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
		return (&net.Dialer{}).DialContext(ctx, "unix", path)
	}}
	defer transport.CloseIdleConnections()
	client := &http.Client{Transport: transport, Timeout: time.Second}
	for _, tc := range []struct {
		bearer string
		status int
	}{{"", http.StatusUnauthorized}, {token, http.StatusNoContent}} {
		request, err := http.NewRequest(http.MethodGet, "http://127.0.0.1/api/v1/runtime", nil)
		if err != nil {
			t.Fatal(err)
		}
		if tc.bearer != "" {
			request.Header.Set("Authorization", "Bearer "+tc.bearer)
		}
		response, err := client.Do(request)
		if err != nil {
			t.Fatal(err)
		}
		_, readErr := io.Copy(io.Discard, response.Body)
		if err := errors.Join(readErr, response.Body.Close()); err != nil {
			t.Fatal(err)
		}
		if response.StatusCode != tc.status {
			t.Errorf("panel request status = %d, want %d", response.StatusCode, tc.status)
		}
	}

	transport.CloseIdleConnections()
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	if err := server.Shutdown(ctx); err != nil {
		t.Fatal(err)
	}
	for range 2 {
		if err := <-serverErrors; !errors.Is(err, http.ErrServerClosed) {
			t.Errorf("server stopped with %v", err)
		}
	}
	if _, err := os.Lstat(path); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("panel socket was not removed on shutdown: %v", err)
	}
}
