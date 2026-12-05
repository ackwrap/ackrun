package main

import (
	"context"
	"errors"
	"net"
	"net/http"
	"strings"
	"testing"
	"time"
)

func TestLoadServerConfigUsesDefaultListenAddressWithToken(t *testing.T) {
	t.Setenv("ACKWRAP_LISTEN_ADDR", "")
	t.Setenv("ACKWRAP_API_TOKEN", "secret")

	config, err := loadServerConfig()
	if err != nil {
		t.Fatalf("loadServerConfig() error = %v", err)
	}
	if config.ListenAddr != defaultListenAddr {
		t.Fatalf("ListenAddr = %q, want %q", config.ListenAddr, defaultListenAddr)
	}
}

func TestLoadServerConfigRequiresTokenForNonLoopback(t *testing.T) {
	t.Setenv("ACKWRAP_LISTEN_ADDR", "0.0.0.0:8080")
	t.Setenv("ACKWRAP_API_TOKEN", "")

	_, err := loadServerConfig()
	if err == nil || !strings.Contains(err.Error(), "ACKWRAP_API_TOKEN") {
		t.Fatalf("loadServerConfig() error = %v, want token requirement", err)
	}
}

func TestLoadServerConfigAllowsNonLoopbackWithToken(t *testing.T) {
	t.Setenv("ACKWRAP_LISTEN_ADDR", "0.0.0.0:8080")
	t.Setenv("ACKWRAP_API_TOKEN", "secret")

	config, err := loadServerConfig()
	if err != nil {
		t.Fatalf("loadServerConfig() error = %v", err)
	}
	if config.APIToken != "secret" {
		t.Fatalf("APIToken = %q, want configured token", config.APIToken)
	}
}

func TestLoadServerConfigRejectsInvalidAddress(t *testing.T) {
	t.Setenv("ACKWRAP_LISTEN_ADDR", "localhost")
	t.Setenv("ACKWRAP_API_TOKEN", "")

	if _, err := loadServerConfig(); err == nil {
		t.Fatal("loadServerConfig() error = nil, want invalid address error")
	}
}

func TestStartHTTPServerAndCoreSkipsCoreWhenListenFails(t *testing.T) {
	restored := false
	started := false
	server := &http.Server{Addr: "127.0.0.1", Handler: http.NewServeMux()}
	if _, err := startHTTPServerAndCore(server, nil, nil, func() { restored = true }, func() error {
		started = true
		return nil
	}); err == nil {
		t.Fatal("expected occupied listener error")
	}
	if restored || started {
		t.Fatal("core restore or auto-start ran before the HTTP listener was available")
	}
}

func TestStartHTTPServerAndCoreStartsCoreAfterListen(t *testing.T) {
	restored := make(chan struct{}, 1)
	started := make(chan struct{}, 1)
	server := &http.Server{Addr: "127.0.0.1:0", Handler: http.NewServeMux()}
	var published net.Addr
	serverErrors, err := startHTTPServerAndCore(server, nil, func(address net.Addr) error {
		published = address
		return nil
	}, func() { restored <- struct{}{} }, func() error {
		<-restored
		started <- struct{}{}
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
	if address, ok := published.(*net.TCPAddr); !ok || !address.IP.IsLoopback() || address.Port == 0 {
		t.Fatalf("expected an assigned loopback port, got %v", published)
	}
	select {
	case <-started:
	case <-time.After(time.Second):
		t.Fatal("timed out waiting for core auto-start")
	}

	shutdownCtx, cancel := context.WithTimeout(context.Background(), time.Second)
	defer cancel()
	if err := server.Shutdown(shutdownCtx); err != nil {
		t.Fatal(err)
	}
	if err := <-serverErrors; !errors.Is(err, http.ErrServerClosed) {
		t.Fatalf("server error = %v, want %v", err, http.ErrServerClosed)
	}
}
