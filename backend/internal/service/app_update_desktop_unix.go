//go:build !windows

package service

import (
	_ "embed"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
)

const desktopUpdateScriptExtension = ".sh"

//go:embed app_update_installer.sh
var desktopUpdateScript string

func desktopUpdateProcess(launcher string, args []string) *exec.Cmd {
	name := strings.TrimSuffix(filepath.Base(args[0]), desktopUpdateScriptExtension)
	switch runtime.GOOS {
	case "darwin":
		return exec.Command(launcher, append([]string{"submit", "-l", "com.ackwrap." + name, "--", "/bin/sh"}, args...)...)
	default:
		return exec.Command(launcher, append([]string{"--quiet", "--collect", "--unit=" + name, "/bin/sh"}, args...)...)
	}
}
