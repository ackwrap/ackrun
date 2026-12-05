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
	manager, err := mgr.Connect()
	if err != nil {
		return err
	}
	defer manager.Disconnect()
	service, err := manager.OpenService(windowsServiceName)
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
		return waitServiceState(service, svc.Running)
	case "service-stop", "service-remove":
		status, err := service.Query()
		if err != nil {
			return err
		}
		if status.State != svc.Stopped && status.State != svc.StopPending {
			if _, err := service.Control(svc.Stop); err != nil && !errors.Is(err, windows.ERROR_SERVICE_NOT_ACTIVE) {
				return err
			}
		}
		if err := waitServiceState(service, svc.Stopped); err != nil {
			return err
		}
		if action == "service-remove" {
			return service.Delete()
		}
	}
	return nil
}

func waitServiceState(service *mgr.Service, desired svc.State) error {
	deadline := time.Now().Add(45 * time.Second)
	for time.Now().Before(deadline) {
		status, err := service.Query()
		if err != nil {
			return err
		}
		if status.State == desired {
			return nil
		}
		if desired == svc.Running && status.State == svc.Stopped {
			if status.ServiceSpecificExitCode == managedAddressInUseExitCode {
				return errManagedAddressInUse
			}
			return fmt.Errorf("Ackwrap service failed to start (Windows exit %d, service exit %d)", status.Win32ExitCode, status.ServiceSpecificExitCode)
		}
		time.Sleep(250 * time.Millisecond)
	}
	return fmt.Errorf("Ackwrap service did not enter state %d", desired)
}
