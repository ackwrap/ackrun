package main

import (
	"errors"
	"testing"

	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/svc"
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
