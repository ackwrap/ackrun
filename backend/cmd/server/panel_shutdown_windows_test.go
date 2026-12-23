package main

import (
	"errors"
	"testing"

	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/svc"
	"golang.org/x/sys/windows/svc/mgr"
)

func TestUninstallTargetsOnlyInstalledWindowsPanels(t *testing.T) {
	const root = "C:\\Program Files\\Ackwrap"
	for _, tc := range []struct {
		image string
		want  bool
	}{
		{root + "\\Panel\\1.0.10\\ackwrap_desktop.exe", true},
		{"\\\\?\\C:\\PROGRAM FILES\\ACKWRAP\\Panel\\1.6.2-beta.1\\Ackwrap_Desktop.exe", true},
		{root + "\\ackwrap.exe", false},
		{root + "\\Panel\\Debug\\ackwrap_desktop.exe", false},
		{root + "\\Panel\\1.6.2\\other.exe", false},
		{root + "\\Panel\\1.6.2\\copy\\ackwrap_desktop.exe", false},
		{root + "-preview\\Panel\\1.6.2\\ackwrap_desktop.exe", false},
		{"D:\\dev\\build\\Release\\ackwrap_desktop.exe", false},
	} {
		if got := installedWindowsPanel(root, tc.image); got != tc.want {
			t.Errorf("installedWindowsPanel(%q) = %v, want %v", tc.image, got, tc.want)
		}
	}
}

type uninstallServiceStub struct {
	states  []svc.State
	stops   int
	failure error
}

func (s *uninstallServiceStub) Query() (svc.Status, error) {
	if len(s.states) == 0 {
		return svc.Status{}, errors.New("unexpected service query")
	}
	state := s.states[0]
	s.states = s.states[1:]
	return svc.Status{State: state}, nil
}

func (s *uninstallServiceStub) Control(cmd svc.Cmd) (svc.Status, error) {
	if cmd != svc.Stop {
		return svc.Status{}, errors.New("unexpected service control")
	}
	s.stops++
	return svc.Status{}, s.failure
}

func TestWindowsUninstallWaitsForServiceStop(t *testing.T) {
	for _, tc := range []struct {
		states  []svc.State
		stops   int
		failure error
	}{
		{[]svc.State{svc.Stopped}, 0, nil},
		{[]svc.State{svc.StopPending, svc.Stopped}, 0, nil},
		{[]svc.State{svc.StartPending, svc.Running, svc.Running, svc.StopPending, svc.Stopped}, 1, nil},
		{[]svc.State{svc.Running}, 1, windows.ERROR_ACCESS_DENIED},
	} {
		stub := &uninstallServiceStub{states: tc.states, failure: tc.failure}
		err := stopWindowsService(stub)
		if !errors.Is(err, tc.failure) || stub.stops != tc.stops || len(stub.states) != 0 {
			t.Errorf("states %v: stops=%d remaining=%v err=%v", tc.states, stub.stops, stub.states, err)
		}
	}
}

func TestRememberOnlyVerifiedInstalledWindowsPanels(t *testing.T) {
	const root = `C:\Program Files\Ackwrap`
	for image, want := range map[string]bool{
		root + `\Panel\1.6.4\ackwrap_desktop.exe`: true,
		`D:\other\ackwrap_desktop.exe`:            false,
	} {
		remembered := false
		ops := windowsPanelProcessOps{
			openProcess: func(uint32, bool, uint32) (windows.Handle, error) { return 1, nil },
			closeHandle: func(windows.Handle) error { return nil },
			imageName:   func(windows.Handle) (string, error) { return image, nil },
			beforeQuit:  func(pid uint32) { remembered = pid == 42 },
			requestQuit: func(uint32) error {
				if !remembered {
					t.Fatal("panel not recorded before quit")
				}
				return nil
			},
			waitExit: func(windows.Handle, uint32) (uint32, error) { return windows.WAIT_OBJECT_0, nil },
		}
		if err := stopWindowsPanelWithOps(root, 42, ops); err != nil || remembered != want {
			t.Fatalf("remembered=%t want=%t err=%v", remembered, want, err)
		}
	}
}

func TestStopWindowsPanelDefersTerminateAccessUntilTimeout(t *testing.T) {
	const root = "C:\\Program Files\\Ackwrap"
	const inspectAccess = windows.PROCESS_QUERY_LIMITED_INFORMATION

	t.Run("unrelated panel only permits image queries", func(t *testing.T) {
		var opened []uint32
		var quitCalled, termCalled bool
		ops := windowsPanelProcessOps{
			openProcess: func(access uint32, _ bool, _ uint32) (windows.Handle, error) {
				opened = append(opened, access)
				if access != inspectAccess {
					return 0, windows.ERROR_ACCESS_DENIED
				}
				return windows.Handle(10), nil
			},
			closeHandle: func(windows.Handle) error { return nil },
			imageName:   func(windows.Handle) (string, error) { return "D:\\preview\\ackwrap_desktop.exe", nil },
			requestQuit: func(uint32) error { quitCalled = true; return nil },
			waitExit:    func(windows.Handle, uint32) (uint32, error) { return windows.WAIT_OBJECT_0, nil },
			terminate:   func(windows.Handle, uint32) error { termCalled = true; return nil },
		}
		if err := stopWindowsPanelWithOps(root, 42, ops); err != nil {
			t.Fatalf("unrelated panel blocked uninstall: %v", err)
		}
		if len(opened) != 1 || opened[0] != inspectAccess || quitCalled || termCalled {
			t.Fatalf("unexpected operations: opened=%v quit=%v term=%v", opened, quitCalled, termCalled)
		}
	})

	t.Run("graceful exit does not require terminate rights", func(t *testing.T) {
		var closed []windows.Handle
		ops := windowsPanelProcessOps{
			openProcess: func(access uint32, _ bool, _ uint32) (windows.Handle, error) {
				switch access {
				case inspectAccess:
					return 10, nil
				case windows.SYNCHRONIZE:
					return 11, nil
				default:
					t.Fatal("requested extra rights before timeout")
					return 0, windows.ERROR_ACCESS_DENIED
				}
			},
			closeHandle: func(h windows.Handle) error { closed = append(closed, h); return nil },
			imageName:   func(windows.Handle) (string, error) { return root + "\\Panel\\1.6.1\\ackwrap_desktop.exe", nil },
			requestQuit: func(uint32) error { return nil },
			waitExit:    func(windows.Handle, uint32) (uint32, error) { return windows.WAIT_OBJECT_0, nil },
		}
		if err := stopWindowsPanelWithOps(root, 42, ops); err != nil || len(closed) != 2 || closed[0] != 11 || closed[1] != 10 {
			t.Fatalf("graceful exit: closed=%v err=%v", closed, err)
		}
	})

	t.Run("installed panel requests terminate only after graceful timeout", func(t *testing.T) {
		var opened []uint32
		var inspectOpen bool
		var termHandle windows.Handle
		waits := 0
		ops := windowsPanelProcessOps{
			openProcess: func(access uint32, _ bool, _ uint32) (windows.Handle, error) {
				opened = append(opened, access)
				if access == inspectAccess {
					inspectOpen = true
					return windows.Handle(10), nil
				}
				if !inspectOpen {
					t.Error("inspect handle closed before shutdown finished")
				}
				if access == windows.SYNCHRONIZE {
					return windows.Handle(11), nil
				}
				if waits == 0 {
					t.Error("terminate access requested before timeout")
				}
				return windows.Handle(20), nil
			},
			closeHandle: func(h windows.Handle) error {
				if h == windows.Handle(10) {
					inspectOpen = false
				}
				return nil
			},
			imageName:   func(windows.Handle) (string, error) { return root + "\\Panel\\1.6.1\\ackwrap_desktop.exe", nil },
			requestQuit: func(uint32) error { return nil },
			waitExit: func(h windows.Handle, _ uint32) (uint32, error) {
				if h != windows.Handle(11) {
					t.Errorf("waited on handle %v, want synchronization handle", h)
				}
				waits++
				if waits == 1 {
					return uint32(windows.WAIT_TIMEOUT), nil
				}
				return windows.WAIT_OBJECT_0, nil
			},
			terminate: func(h windows.Handle, _ uint32) error { termHandle = h; return nil },
		}
		if err := stopWindowsPanelWithOps(root, 42, ops); err != nil {
			t.Fatalf("installed panel stop failed: %v", err)
		}
		if len(opened) != 3 || opened[0] != inspectAccess || opened[1] != windows.SYNCHRONIZE || opened[2] != windows.PROCESS_TERMINATE || termHandle != windows.Handle(20) {
			t.Fatalf("unexpected terminate flow: opened=%v termHandle=%v", opened, termHandle)
		}
	})
}

func TestUpgradeAfterPartialUninstall(t *testing.T) {
	calls := 0
	_, err := openManagedService(func(name string) (*mgr.Service, error) {
		calls++
		if calls == 1 {
			return nil, windows.ERROR_SERVICE_MARKED_FOR_DELETE
		}
		return nil, windows.ERROR_SERVICE_DOES_NOT_EXIST
	})
	if !errors.Is(err, windows.ERROR_SERVICE_DOES_NOT_EXIST) || calls != 2 {
		t.Fatal(err, calls)
	}
	for _, tc := range []struct {
		states []svc.State
		want   string
	}{
		{[]svc.State{svc.StopPending, svc.Stopped}, "stopped"},
		{[]svc.State{svc.StartPending, svc.Running}, "running"},
	} {
		state, err := upgradeServiceState(&uninstallServiceStub{states: tc.states})
		if err != nil || state != tc.want {
			t.Fatal(state, err)
		}
	}
	if err := checkUpgradePaths(t.TempDir(), "1.6.4"); err != nil {
		t.Fatal(err)
	}
}

func TestUninstallPanelExitedWhileRequestingQuit(t *testing.T) {
	root := t.TempDir()
	ops := windowsPanelProcessOps{
		openProcess: func(uint32, bool, uint32) (windows.Handle, error) { return 42, nil },
		closeHandle: func(windows.Handle) error { return nil },
		imageName:   func(windows.Handle) (string, error) { return root + "\\Panel\\1.6.2\\ackwrap_desktop.exe", nil },
		requestQuit: func(uint32) error { return windows.ERROR_ACCESS_DENIED },
		waitExit:    func(windows.Handle, uint32) (uint32, error) { return windows.WAIT_OBJECT_0, nil },
	}
	if err := stopWindowsPanelWithOps(root, 42, ops); err != nil {
		t.Fatal(err)
	}
}
