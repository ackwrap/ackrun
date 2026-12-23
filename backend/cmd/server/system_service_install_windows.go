package main

import (
	"errors"
	"fmt"
	"os"
	"strconv"
	"syscall"
	"time"

	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/svc"
	"golang.org/x/sys/windows/svc/mgr"
)

func manageSystemService(action string) error {
	if action == "service-reopen-panels" {
		return reopenPanels(os.Args[2])
	}
	if action == "service-cleanup-panels" {
		return cleanupInstalledPanels()
	}
	manager, err := mgr.Connect()
	if err != nil {
		return err
	}
	defer manager.Disconnect()
	// The panel may still be in the tray even if the service was removed
	// separately. Keep the backend available until the workbenches close.
	if action == "service-remove" {
		if err := stopInstalledWindowsPanels(); err != nil {
			return fmt.Errorf("stop installed Ackwrap desktop panels: %w", err)
		}
	}
	service, err := openManagedService(manager.OpenService)
	if err != nil && !errors.Is(err, windows.ERROR_SERVICE_DOES_NOT_EXIST) {
		return fmt.Errorf("open Ackwrap service: %w", err)
	}
	if action == "service-prepare-upgrade" {
		if service != nil {
			defer service.Close()
		}
		return prepareWindowsUpgrade(service)
	}
	if errors.Is(err, windows.ERROR_SERVICE_DOES_NOT_EXIST) {
		if action != "service-install" {
			return nil
		}
		path, err := os.Executable()
		if err != nil {
			return err
		}
		service, err = manager.CreateService(windowsServiceName, path, mgr.Config{
			DisplayName: windowsServiceName,
			Description: "Ackwrap proxy management service",
			StartType:   mgr.StartAutomatic,
		}, "--system-service")
		if err != nil {
			return err
		}
		if err := service.SetRecoveryActions([]mgr.RecoveryAction{{
			Type: mgr.ServiceRestart, Delay: 3 * time.Second,
		}}, 86400); err != nil {
			service.Close()
			return err
		}
	} else if err != nil {
		return err
	}
	defer service.Close()

	switch action {
	case "service-install":
		config, err := service.Config()
		if err != nil {
			return err
		}
		path, err := os.Executable()
		if err != nil {
			return err
		}
		config.BinaryPathName = syscall.EscapeArg(path) + " --system-service"
		if err := service.UpdateConfig(config); err != nil {
			return err
		}
		if config.StartType == mgr.StartDisabled {
			return nil
		}
		user, err := windows.GetCurrentProcessToken().GetTokenUser()
		if err != nil {
			return fmt.Errorf("identify the Windows installer account: %w", err)
		}
		var session uint32
		if err := windows.ProcessIdToSessionId(uint32(os.Getpid()), &session); err != nil {
			return fmt.Errorf("identify the Windows installer session: %w", err)
		}
		if err := service.Start(user.User.Sid.String(), strconv.FormatUint(uint64(session), 10)); err != nil &&
			!errors.Is(err, windows.ERROR_SERVICE_ALREADY_RUNNING) {
			return err
		}
		return waitServiceRunning(service)
	case "service-stop", "service-remove":
		if err := stopWindowsService(service); err != nil {
			return fmt.Errorf("stop Ackwrap service: %w", err)
		}
		if action == "service-remove" {
			if err := service.Delete(); err != nil && !errors.Is(err, windows.ERROR_SERVICE_MARKED_FOR_DELETE) &&
				!errors.Is(err, windows.ERROR_SERVICE_DOES_NOT_EXIST) {
				return fmt.Errorf("remove stopped Ackwrap service: %w", err)
			}
		}
	}
	return nil
}

// A previous uninstaller can leave SCM finishing deletion while Setup starts.
// Never create a second registration or assume a pending deletion is stopped.
func openManagedService(open func(string) (*mgr.Service, error)) (*mgr.Service, error) {
	deadline := time.Now().Add(10 * time.Second)
	for {
		service, err := open(windowsServiceName)
		if !errors.Is(err, windows.ERROR_SERVICE_MARKED_FOR_DELETE) || time.Now().After(deadline) {
			return service, err
		}
		time.Sleep(250 * time.Millisecond)
	}
}

type windowsServiceController interface {
	Query() (svc.Status, error)
	Control(svc.Cmd) (svc.Status, error)
}

func stopWindowsService(service windowsServiceController) error {
	var process windows.Handle
	var pid uint32
	var requested bool
	defer func() {
		if process != 0 {
			windows.CloseHandle(process)
		}
	}()
	deadline := time.Now().Add(45 * time.Second)
	for time.Now().Before(deadline) {
		status, err := service.Query()
		if err != nil {
			return err
		}
		switch status.State {
		case svc.Stopped:
			if process == 0 {
				return nil
			}
			// The SCM can report Stopped just before the executable is released.
			state, err := windows.WaitForSingleObject(process, 5000)
			if err != nil {
				return err
			}
			if state != windows.WAIT_OBJECT_0 {
				return errors.New("Ackwrap service process has not exited")
			}
			return nil
		case svc.Running, svc.Paused:
			if status.ProcessId != 0 && status.ProcessId != pid {
				if process != 0 {
					windows.CloseHandle(process)
				}
				pid, requested = status.ProcessId, false
				process, err = windows.OpenProcess(windows.SYNCHRONIZE, false, pid)
				// SCM stop rights do not imply process access. Rely on SCM
				// status if the process is inaccessible or has already exited.
				if err != nil && !errors.Is(err, windows.ERROR_INVALID_PARAMETER) &&
					!errors.Is(err, windows.ERROR_ACCESS_DENIED) {
					return fmt.Errorf("open Ackwrap service process for shutdown: %w", err)
				}
			}
			if !requested {
				_, err = service.Control(svc.Stop)
				if err != nil && !errors.Is(err, windows.ERROR_SERVICE_NOT_ACTIVE) &&
					!errors.Is(err, windows.ERROR_SERVICE_CANNOT_ACCEPT_CTRL) {
					return err
				}
				requested = err == nil
			}
		}
		// Pending states cannot reliably accept a stop control or supply a PID.
		time.Sleep(250 * time.Millisecond)
	}
	return errors.New("Ackwrap service did not stop within 45 seconds")
}

func waitServiceRunning(service *mgr.Service) error {
	deadline := time.Now().Add(45 * time.Second)
	for time.Now().Before(deadline) {
		status, err := service.Query()
		if err != nil {
			return err
		}
		if status.State == svc.Running {
			return nil
		}
		if status.State == svc.Stopped {
			if status.ServiceSpecificExitCode == managedAddressInUseExitCode {
				return errManagedAddressInUse
			}
			return fmt.Errorf("Ackwrap service failed to start (Windows exit %d, service exit %d)", status.Win32ExitCode, status.ServiceSpecificExitCode)
		}
		time.Sleep(250 * time.Millisecond)
	}
	return errors.New("Ackwrap service did not start within 45 seconds")
}
