package main

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"unsafe"

	"golang.org/x/sys/windows"
)

const panelExecutable = "ackwrap_desktop.exe"

// Versioned panel directories are named by build_release.VERSION_PATTERN.
var panelVersion = regexp.MustCompile("^(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)(-[0-9A-Za-z-]+(\\.[0-9A-Za-z-]+)*)?$")

// Match Panel\<version>\ackwrap_desktop.exe, including a previous version
// still running after an upgrade. Never stop a preview or another installation.
func installedWindowsPanel(root, image string) bool {
	image = filepath.Clean(strings.TrimPrefix(image, "\\\\?\\"))
	versionDir := filepath.Dir(image)
	return strings.EqualFold(filepath.Base(image), panelExecutable) &&
		strings.EqualFold(filepath.Dir(versionDir), filepath.Join(root, "Panel")) &&
		panelVersion.MatchString(filepath.Base(versionDir))
}

func installationRoot() (string, error) {
	exe, err := os.Executable()
	if err != nil {
		return "", err
	}
	return filepath.Dir(strings.TrimPrefix(exe, "\\\\?\\")), nil
}

func stopInstalledWindowsPanels() error {
	root, err := installationRoot()
	if err != nil {
		return err
	}
	return stopPanelsIn(root)
}

func stopPanelsIn(root string) error {
	return stopPanelsWithOps(root, defaultWindowsPanelOps)
}

func stopPanelsWithOps(root string, ops windowsPanelProcessOps) error {
	snapshot, err := windows.CreateToolhelp32Snapshot(windows.TH32CS_SNAPPROCESS, 0)
	if err != nil {
		return err
	}
	defer windows.CloseHandle(snapshot)
	var entry windows.ProcessEntry32
	entry.Size = uint32(unsafe.Sizeof(entry))
	err = windows.Process32First(snapshot, &entry)
	for err == nil {
		if strings.EqualFold(windows.UTF16ToString(entry.ExeFile[:]), panelExecutable) {
			if err := stopWindowsPanelWithOps(root, entry.ProcessID, ops); err != nil {
				return fmt.Errorf("close desktop panel (PID %d): %w", entry.ProcessID, err)
			}
		}
		err = windows.Process32Next(snapshot, &entry)
	}
	if errors.Is(err, windows.ERROR_NO_MORE_FILES) {
		return nil
	}
	return err
}

var postPanelMessage = windows.NewLazySystemDLL("user32.dll").NewProc("PostMessageW")

var quitPanelWindow = windows.NewCallback(func(hwnd windows.HWND, target *uint32) uintptr {
	var owner uint32
	if _, err := windows.GetWindowThreadProcessId(hwnd, &owner); err != nil || owner != *target {
		return 1
	}
	var class [64]uint16
	if _, err := windows.GetClassName(hwnd, &class[0], int32(len(class))); err == nil &&
		windows.UTF16ToString(class[:]) == "ACKWRAP_DESKTOP_FLUTTER" {
		// DesktopTray::Quit closes SSH workbenches before the main window.
		// WM_CLOSE on its own just hides the panel in the tray.
		const quitPanel = 0x8000 + 6 // WM_APP + 6 in desktop_tray.cpp
		postPanelMessage.Call(uintptr(hwnd), quitPanel, 0, 0)
	}
	return 1
})

type windowsPanelProcessOps struct {
	beforeQuit  func(uint32)
	openProcess func(desiredAccess uint32, inheritHandle bool, pid uint32) (windows.Handle, error)
	closeHandle func(windows.Handle) error
	imageName   func(windows.Handle) (string, error)
	requestQuit func(pid uint32) error
	waitExit    func(windows.Handle, uint32) (uint32, error)
	terminate   func(windows.Handle, uint32) error
}

var defaultWindowsPanelOps = windowsPanelProcessOps{
	openProcess: windows.OpenProcess,
	closeHandle: windows.CloseHandle,
	imageName: func(process windows.Handle) (string, error) {
		path := make([]uint16, 32768)
		length := uint32(len(path))
		if err := windows.QueryFullProcessImageName(process, 0, &path[0], &length); err != nil {
			return "", err
		}
		return windows.UTF16ToString(path[:length]), nil
	},
	requestQuit: func(pid uint32) error {
		return windows.EnumWindows(quitPanelWindow, unsafe.Pointer(&pid))
	},
	waitExit:  windows.WaitForSingleObject,
	terminate: windows.TerminateProcess,
}

func stopWindowsPanelWithOps(root string, pid uint32, ops windowsPanelProcessOps) error {
	// A preview can allow path queries but deny synchronization. Keep the
	// inspection handle open across subsequent opens to pin the process ID.
	inspect, err := ops.openProcess(windows.PROCESS_QUERY_LIMITED_INFORMATION, false, pid)
	if errors.Is(err, windows.ERROR_INVALID_PARAMETER) {
		return nil // Already exited after the snapshot.
	}
	if err != nil {
		return err
	}
	defer ops.closeHandle(inspect)
	image, imageErr := ops.imageName(inspect)
	if imageErr == nil && !installedWindowsPanel(root, image) {
		return nil
	}
	process, err := ops.openProcess(windows.SYNCHRONIZE, false, pid)
	if errors.Is(err, windows.ERROR_INVALID_PARAMETER) {
		return nil
	}
	if err != nil {
		return errors.Join(imageErr, err)
	}
	defer ops.closeHandle(process)
	if imageErr != nil {
		if state, waitErr := ops.waitExit(process, 0); waitErr == nil && state == windows.WAIT_OBJECT_0 {
			return nil
		}
		return imageErr
	}
	// An installer in the service session may have no interactive desktop.
	// A failed window enumeration does not establish whether the verified
	// panel is still alive. Keep the same wait and pinned-process checks.
	if ops.beforeQuit != nil {
		ops.beforeQuit(pid)
	}
	quitErr := ops.requestQuit(pid)
	// The workbench close timer allows 12 seconds. Older panels do not
	// implement the quit message, and other sessions have separate desktops.
	state, err := ops.waitExit(process, 20000)
	if err != nil || state == windows.WAIT_OBJECT_0 {
		return err
	}
	if state != uint32(windows.WAIT_TIMEOUT) {
		return fmt.Errorf("unexpected panel wait result %d", state)
	}
	killHandle, killErr := ops.openProcess(windows.PROCESS_TERMINATE, false, pid)
	if killErr == nil {
		defer ops.closeHandle(killHandle)
		killErr = ops.terminate(killHandle, 1)
	}
	state, err = ops.waitExit(process, 5000)
	if err != nil || state == windows.WAIT_OBJECT_0 {
		return err
	}
	return errors.Join(errors.New("desktop panel is still running"), quitErr, killErr)
}
