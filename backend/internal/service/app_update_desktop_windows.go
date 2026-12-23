package service

import (
	_ "embed"
	"os/exec"
	"syscall"

	"golang.org/x/sys/windows"
)

const desktopUpdateScriptExtension = ".ps1"

//go:embed app_update_installer.ps1
var desktopUpdateScript string

func desktopUpdateProcess(launcher string, args []string) *exec.Cmd {
	flags := []string{"-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File"}
	command := exec.Command(launcher, append(flags, args...)...)
	command.SysProcAttr = &syscall.SysProcAttr{
		// Windows PowerShell needs a console host to initialize, even for
		// -NonInteractive scripts. Allocate one without a visible window.
		CreationFlags: windows.CREATE_NO_WINDOW | windows.CREATE_NEW_PROCESS_GROUP,
	}
	return command
}
