package main

import (
	"context"
	"errors"
	"fmt"
	"log"
	"net"
	"os"
	"path/filepath"
	"time"

	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/registry"
	"golang.org/x/sys/windows/svc"
)

const windowsServiceName = "Ackwrap"

func publishWindowsManagementAddress(address net.Addr) error {
	tcp, ok := address.(*net.TCPAddr)
	if !ok || !tcp.IP.IsLoopback() || tcp.Port <= 0 || tcp.Port > 65535 {
		return fmt.Errorf("invalid Windows management listener: %v", address)
	}
	const serviceParameters = `SYSTEM\CurrentControlSet\Services\Ackwrap\Parameters`
	key, _, err := registry.CreateKey(registry.LOCAL_MACHINE, serviceParameters, registry.SET_VALUE)
	if err != nil {
		return fmt.Errorf("open Windows management endpoint registry key: %w", err)
	}
	defer key.Close()
	// Store the owning PID and port together so readers can reject stale values.
	endpoint := uint64(os.Getpid())<<32 | uint64(tcp.Port)
	if err := key.SetQWordValue("ManagementEndpoint", endpoint); err != nil {
		return fmt.Errorf("publish Windows management endpoint: %w", err)
	}
	return nil
}

func runSystemService(ctx context.Context) error {
	// Keep service startup and shutdown errors available outside the console.
	if err := os.MkdirAll(serviceDataDir(), 0700); err != nil {
		return err
	}
	output, err := os.OpenFile(filepath.Join(serviceDataDir(), "service.log"), os.O_WRONLY|os.O_CREATE|os.O_APPEND, 0600)
	if err != nil {
		return err
	}
	defer output.Close()
	logger := log.New(output, "", log.LstdFlags)
	return svc.Run(windowsServiceName, &serviceHandler{ctx: ctx, logError: logger.Printf})
}

type serviceHandler struct {
	ctx      context.Context
	logError func(string, ...any)
}

func (handler *serviceHandler) Execute(_ []string, requests <-chan svc.ChangeRequest, updates chan<- svc.Status) (bool, uint32) {
	ctx, cancel := context.WithCancel(handler.ctx)
	defer cancel()
	status := svc.Status{State: svc.StartPending, CheckPoint: 1, WaitHint: 10000}
	updates <- status

	ready := make(chan struct{})
	done := make(chan error, 1)
	go func() {
		done <- startManagedBackend(ctx, "127.0.0.1:0", func(address net.Addr) error {
			if err := publishWindowsManagementAddress(address); err != nil {
				return err
			}
			close(ready)
			return nil
		})
	}()
	tick := time.NewTicker(2 * time.Second)
	defer tick.Stop()

	for {
		select {
		case <-ready:
			ready = nil
			if status.State != svc.StopPending {
				status = svc.Status{State: svc.Running, Accepts: svc.AcceptStop | svc.AcceptShutdown}
				updates <- status
			}
		case request, ok := <-requests:
			if !ok {
				requests = nil
				cancel()
				continue
			}
			switch request.Cmd {
			case svc.Interrogate:
				updates <- status
			case svc.Stop, svc.Shutdown:
				status = svc.Status{State: svc.StopPending, CheckPoint: 1, WaitHint: 10000}
				updates <- status
				cancel()
			}
		case <-tick.C:
			if status.State != svc.Running {
				status.CheckPoint++
				updates <- status
			}
		case err := <-done:
			if err != nil {
				handler.logError("server stopped: %v", err)
				if errors.Is(err, windows.WSAEADDRINUSE) {
					return true, managedAddressInUseExitCode
				}
				return true, 1
			}
			return false, 0
		}
	}
}
