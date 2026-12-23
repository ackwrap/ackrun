package main

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"time"

	"github.com/ackwrap/ackrun/internal/buildinfo"
	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/svc"
	"golang.org/x/sys/windows/svc/mgr"
)

// Setup runs the incoming binary alongside the old one. Earlier releases only
// close tray panels on uninstall, which would also delete the service.
func prepareWindowsUpgrade(service *mgr.Service) error {
	root, err := installationRoot()
	if err != nil {
		return err
	}
	if err := checkUpgradePaths(root, buildinfo.Version); err != nil {
		return err
	}
	state := "absent"
	if service != nil {
		config, err := service.Config()
		if err != nil {
			return err
		}
		if !installedWindowsService(root, config.BinaryPathName) {
			return errors.New("the Ackwrap service belongs to a different installation")
		}
		state, err = upgradeServiceState(service)
		if err != nil {
			return err
		}
	}
	ops := defaultWindowsPanelOps
	sessions := make(panelSessions)
	if systemInstaller() {
		ops.beforeQuit = sessions.remember
	}
	if err := stopPanelsWithOps(root, ops); err != nil {
		return fmt.Errorf("close installed panels: %w", err)
	}
	// Report this before stopping so Setup can recover from a stop timeout.
	fmt.Println(state)
	if len(sessions) > 0 {
		fmt.Println(sessions.encode())
	}
	if service != nil {
		return stopWindowsService(service)
	}
	return nil
}

// Do not mistake an in-flight old start/stop for an incompatible installation.
func upgradeServiceState(service windowsServiceController) (string, error) {
	deadline := time.Now().Add(45 * time.Second)
	for {
		status, err := service.Query()
		if err != nil {
			return "", fmt.Errorf("read previous Ackwrap service state: %w", err)
		}
		switch status.State {
		case svc.Stopped:
			return "stopped", nil
		case svc.Running, svc.Paused:
			return "running", nil
		}
		if time.Now().After(deadline) {
			return "", errors.New("previous Ackwrap service is still starting or stopping after 45 seconds")
		}
		time.Sleep(250 * time.Millisecond)
	}
}

func installedWindowsService(root, command string) bool {
	args, err := windows.DecomposeCommandLine(command)
	return err == nil && len(args) == 2 && args[1] == "--system-service" &&
		strings.EqualFold(filepath.Clean(args[0]), filepath.Join(root, "ackwrap.exe"))
}

func plainPath(path string, dir bool) error {
	info, err := os.Lstat(path)
	if err != nil {
		return err
	}
	if info.Sys().(*syscall.Win32FileAttributeData).FileAttributes&windows.FILE_ATTRIBUTE_REPARSE_POINT != 0 ||
		(dir && !info.IsDir()) || (!dir && !info.Mode().IsRegular()) {
		return fmt.Errorf("unexpected file or junction at %s", path)
	}
	return nil
}

func checkUpgradePaths(root, version string) error {
	if !panelVersion.MatchString(version) {
		return errors.New("invalid panel version")
	}
	if err := plainPath(filepath.Join(root, "ackwrap.exe"), false); err != nil && !os.IsNotExist(err) {
		return err
	}
	for _, path := range []string{filepath.Join(root, "Panel"), filepath.Join(root, "Panel", version)} {
		if err := plainPath(path, true); err != nil && !os.IsNotExist(err) {
			return err
		}
	}
	return nil
}

func cleanupInstalledPanels() error {
	root, err := installationRoot()
	if err != nil {
		return err
	}
	return cleanupPreviousPanels(root, buildinfo.Version)
}

func panelBundle(dir string) bool {
	for _, name := range []string{panelExecutable, "flutter_windows.dll", "data", "data/app.so", "data/icudtl.dat", "data/flutter_assets"} {
		if plainPath(filepath.Join(dir, name), name == "data" || name == "data/flutter_assets") != nil {
			return false
		}
	}
	return true
}

func cleanupPreviousPanels(root, version string) error {
	if err := checkUpgradePaths(root, version); err != nil {
		return err
	}
	parent := filepath.Join(root, "Panel")
	current := filepath.Join(parent, version)
	if !panelBundle(current) {
		return errors.New("new panel is incomplete, preserving previous versions")
	}
	dirs, err := os.ReadDir(parent)
	if err != nil {
		return err
	}
	var failures []error
	for _, entry := range dirs {
		name := entry.Name()
		if strings.EqualFold(name, version) || !panelVersion.MatchString(name) {
			continue
		}
		dir := filepath.Join(parent, name)
		if plainPath(dir, true) != nil || !panelBundle(dir) {
			continue
		}
		if err := removePanelBundle(dir, current); err != nil {
			failures = append(failures, err)
		}
	}
	return errors.Join(failures...)
}

func removePanelBundle(dir, current string) error {
	files, err := os.ReadDir(dir)
	if err != nil {
		return err
	}
	// Only remove DLLs also shipped in the new bundle, never a user's
	// additional files. Keep the executable until the other files are gone.
	for _, file := range files {
		if !strings.EqualFold(filepath.Ext(file.Name()), ".dll") ||
			plainPath(filepath.Join(current, file.Name()), false) != nil {
			continue
		}
		path := filepath.Join(dir, file.Name())
		if err := plainPath(path, false); err != nil {
			return err
		}
		if err := os.Remove(path); err != nil {
			return err
		}
	}
	data := filepath.Join(dir, "data")
	if err := os.RemoveAll(filepath.Join(data, "flutter_assets")); err != nil {
		return err
	}
	for _, file := range []string{"data/app.so", "data/icudtl.dat", panelExecutable} {
		if err := os.Remove(filepath.Join(dir, file)); err != nil {
			return err
		}
	}
	// These only succeed for empty directories.
	_ = os.Remove(data)
	_ = os.Remove(dir)
	return nil
}
