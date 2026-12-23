package main

import (
	"context"
	"errors"
	"fmt"
	"io"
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
	ListenAddr  string
	APIToken    string
	listenPanel func() (net.Listener, error)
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
	// Run as the signed-in desktop user, without starting the server or
	// resolving any other account's home directory.
	if len(os.Args) == 2 && (os.Args[1] == "local-agent-report" || os.Args[1] == "local-agent-preview" || os.Args[1] == "local-agent-cache") {
		var preview io.Reader
		if os.Args[1] == "local-agent-preview" {
			preview = os.Stdin
		}
		if err := service.WriteLocalAgentReport(os.Stdout, preview, os.Args[1] == "local-agent-cache"); err != nil {
			fmt.Fprintln(os.Stderr, "Local agent scan failed")
			os.Exit(1)
		}
		return
	}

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
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	var err error
	switch {
	case len(os.Args) == 2 && os.Args[1] == "service-token":
		err = printServiceToken()
	case len(os.Args) == 2 && os.Args[1] == "--system-service":
		err = runSystemService(ctx)
	case len(os.Args) == 3 && os.Args[1] == "service-reopen-panels":
		err = manageSystemService(os.Args[1])
	case len(os.Args) == 2 && (os.Args[1] == "service-install" ||
		os.Args[1] == "service-prepare-upgrade" || os.Args[1] == "service-cleanup-panels" ||
		os.Args[1] == "service-stop" || os.Args[1] == "service-remove"):
		err = manageSystemService(os.Args[1])
	default:
		var config serverConfig
		config, err = loadServerConfig()
		if err == nil {
			err = run(ctx, config, paths.Default(), nil)
		}
	}
	if err != nil {
		log.Printf("server stopped: %v", err)
		if errors.Is(err, errManagedAddressInUse) {
			os.Exit(managedAddressInUseExitCode)
		}
		os.Exit(1)
	}
}

func run(ctx context.Context, serverCfg serverConfig, p *paths.Paths, publishAddress func(net.Addr) error) error {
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
	defer server.Close()
	serverErrors, err := startHTTPServerAndCore(
		server,
		serverCfg.listenPanel,
		publishAddress,
		app.RestoreCoreAfterUpdate,
		app.StartCoreIfConfigured,
	)
	if err != nil {
		return fmt.Errorf("listen server: %w", err)
	}
	// The listener is ready. Neither core recovery nor its result gates mesh startup.
	app.ResumeAckTierAsync()
	select {
	case err := <-serverErrors:
		if !errors.Is(err, http.ErrServerClosed) {
			return fmt.Errorf("server error: %w", err)
		}
		return nil
	case <-ctx.Done():
		logging.Info("main", "shutdown requested")
	}
	app.PrepareShutdown()

	shutdownCtx, cancelShutdown := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancelShutdown()
	if err := server.Shutdown(shutdownCtx); err != nil {
		return fmt.Errorf("server shutdown: %w", err)
	}
	return nil
}

func startHTTPServerAndCore(server *http.Server, listenPanel func() (net.Listener, error), publishAddress func(net.Addr) error, restoreCore func(), startCore func() error) (<-chan error, error) {
	listener, err := net.Listen("tcp", server.Addr)
	if err != nil {
		return nil, err
	}
	listeners := []net.Listener{listener}
	if listenPanel != nil {
		panel, err := listenPanel()
		if err != nil {
			_ = listener.Close()
			return nil, err
		}
		listeners = append(listeners, panel)
	}
	if publishAddress != nil {
		if err := publishAddress(listener.Addr()); err != nil {
			for _, opened := range listeners {
				_ = opened.Close()
			}
			return nil, err
		}
	}
	serverErrors := make(chan error, len(listeners))
	for _, opened := range listeners {
		go func() {
			logging.Info("main", "starting server on %s", opened.Addr())
			serverErrors <- server.Serve(opened)
		}()
	}
	go func() {
		restoreCore()
		if err := startCore(); err != nil {
			logging.Error("core.auto_start", "start sing-box after Ackwrap startup failed: %v", err)
		}
	}()
	return serverErrors, nil
}
