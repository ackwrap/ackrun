package main

import (
	"context"
	"errors"
	"fmt"
	"log"
	"net"
	"net/http"
	"os"
	"os/signal"
	"strings"
	"syscall"
	"time"

	"github.com/ackwrap/ackrun/internal/application"
	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/paths"
	"github.com/ackwrap/ackrun/internal/service"
)

const defaultListenAddr = "0.0.0.0:8080"

type serverConfig struct {
	ListenAddr string
	APIToken   string
}

func loadServerConfig() (serverConfig, error) {
	config := serverConfig{
		ListenAddr: strings.TrimSpace(os.Getenv("ACKWRAP_LISTEN_ADDR")),
		APIToken:   strings.TrimSpace(os.Getenv("ACKWRAP_API_TOKEN")),
	}
	if config.ListenAddr == "" {
		config.ListenAddr = defaultListenAddr
	}

	host, port, err := net.SplitHostPort(config.ListenAddr)
	if err != nil || port == "" {
		return serverConfig{}, fmt.Errorf("ACKWRAP_LISTEN_ADDR must use the host:port format: %q", config.ListenAddr)
	}
	if host == "localhost" {
		return config, nil
	}
	ip := net.ParseIP(host)
	if ip == nil {
		return serverConfig{}, fmt.Errorf("The host in ACKWRAP_LISTEN_ADDR must be an IP address or localhost: %q", host)
	}
	if !ip.IsLoopback() && config.APIToken == "" {
		return serverConfig{}, errors.New("Set ACKWRAP_API_TOKEN to listen on a non-loopback address")
	}
	return config, nil
}

func main() {
	if len(os.Args) > 1 && os.Args[1] == "network-repair" {
		force := len(os.Args) == 3 && (os.Args[2] == "--force" || os.Args[2] == "--force-reset")
		reset := len(os.Args) == 3 && os.Args[2] == "--force-reset"
		if len(os.Args) != 2 && !force {
			fmt.Fprintln(os.Stderr, "Usage: ackwrap network-repair [--force | --force-reset]")
			os.Exit(1)
		}
		var message string
		var err error
		action := "Network repair"
		if reset {
			action = "Forced reset"
			message, err = service.ResetNetwork(paths.Default())
		} else {
			message, err = service.RepairNetwork(paths.Default(), force)
		}
		if err != nil {
			fmt.Fprintf(os.Stderr, "%s Failed:%s", action, strings.Join(strings.Fields(err.Error()), " "))
			if errors.Is(err, service.ErrNetworkRepairCoreRunning) {
				os.Exit(2)
			}
			os.Exit(1)
		}
		fmt.Println(message)
		return
	}
	if err := run(); err != nil {
		log.Printf("server stopped: %v", err)
		os.Exit(1)
	}
}

func run() error {
	serverCfg, err := loadServerConfig()
	if err != nil {
		return fmt.Errorf("server config: %w", err)
	}

	p := paths.Default()
	app, err := application.New(application.Options{Paths: p, APIToken: serverCfg.APIToken})
	if err != nil {
		return fmt.Errorf("start application: %w", err)
	}
	defer func() {
		if closeErr := app.Close(); closeErr != nil {
			logging.Error("main", "close application failed: %v", closeErr)
		}
	}()
	if err := app.Start(); err != nil {
		return fmt.Errorf("start application schedulers: %w", err)
	}

	server := &http.Server{
		Addr:              serverCfg.ListenAddr,
		Handler:           app.Handler(),
		ReadHeaderTimeout: 10 * time.Second,
	}
	startupCtx, cancelStartup := context.WithCancel(context.Background())
	defer cancelStartup()
	serverErrors, err := startHTTPServerAndCore(
		server,
		app.RestoreCoreAfterUpdate,
		func() error {
			err := app.StartCoreIfConfigured()
			go app.ResumeAckTier(startupCtx)
			return err
		},
	)
	if err != nil {
		return fmt.Errorf("listen server: %w", err)
	}

	shutdownSignals := make(chan os.Signal, 1)
	signal.Notify(shutdownSignals, os.Interrupt, syscall.SIGTERM)
	defer signal.Stop(shutdownSignals)
	select {
	case err := <-serverErrors:
		if !errors.Is(err, http.ErrServerClosed) {
			return fmt.Errorf("server error: %w", err)
		}
		return nil
	case shutdownSignal := <-shutdownSignals:
		logging.Info("main", "shutdown signal received: %s", shutdownSignal)
	}
	cancelStartup()
	app.PrepareShutdown()

	shutdownCtx, cancelShutdown := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancelShutdown()
	if err := server.Shutdown(shutdownCtx); err != nil {
		return fmt.Errorf("server shutdown: %w", err)
	}
	return nil
}

func startHTTPServerAndCore(server *http.Server, restoreCore func(), startCore func() error) (<-chan error, error) {
	listener, err := net.Listen("tcp", server.Addr)
	if err != nil {
		return nil, err
	}
	serverErrors := make(chan error, 1)
	go func() {
		logging.Info("main", "starting server on %s", server.Addr)
		serverErrors <- server.Serve(listener)
	}()
	go func() {
		restoreCore()
		if err := startCore(); err != nil {
			logging.Error("core.auto_start", "start sing-box after Ackwrap startup failed: %v", err)
		}
	}()
	return serverErrors, nil
}
