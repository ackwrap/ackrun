package main

import (
	"context"
	"errors"
	"log"
	"net"
	"os"
	"path/filepath"
	"time"

	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/svc"
)

const windowsServiceName = "Ackwrap"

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

func (handler *serviceHandler) Execute(args []string, requests <-chan svc.ChangeRequest, updates chan<- svc.Status) (bool, uint32) {
	ctx, cancel := context.WithCancel(handler.ctx)
	defer cancel()
	status := svc.Status{State: svc.StartPending, CheckPoint: 1, WaitHint: 10000}
	updates <- status

	ready := make(chan struct{})
	done := make(chan error, 1)
	go func() {
		done <- startManagedBackend(ctx, serverConfig{ListenAddr: "127.0.0.1:0"}, func(address net.Addr) error {
			if err := publishWindowsPanelConnection(address, args); err != nil {
				return err
			}
			handler.logError("published the Windows panel connection on %s", address)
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
