package main

import (
	"errors"
	"fmt"
	"path/filepath"
	"strconv"
	"strings"
	"unsafe"

	"github.com/ackwrap/ackrun/internal/buildinfo"
	"golang.org/x/sys/windows"
)

// Only the automatic installer runs as LocalSystem. Interactive setup uses
// its existing runasoriginaluser action. Never launch the GUI as the service.
func systemInstaller() bool {
	user, err := windows.GetCurrentProcessToken().GetTokenUser()
	return err == nil && user.User.Sid.IsWellKnown(windows.WinLocalSystemSid)
}

type panelSessions map[uint32]string

func (sessions panelSessions) remember(pid uint32) {
	var id uint32
	if windows.ProcessIdToSessionId(pid, &id) != nil || id == 0 || sessions[id] != "" {
		return
	}
	var user windows.Token
	if windows.WTSQueryUserToken(id, &user) != nil {
		return
	}
	defer user.Close()
	if owner, err := user.GetTokenUser(); err == nil {
		sessions[id] = owner.User.Sid.String()
	}
}

func (sessions panelSessions) encode() string {
	var entries []string
	for id, owner := range sessions {
		entries = append(entries, fmt.Sprintf("%d:%s", id, owner))
	}
	return strings.Join(entries, ",")
}

func reopenPanels(list string) error {
	if !systemInstaller() {
		return errors.New("panel restoration requires the system installer")
	}
	root, err := installationRoot()
	if err != nil {
		return err
	}
	if err := checkUpgradePaths(root, buildinfo.Version); err != nil {
		return err
	}
	dir := filepath.Join(root, "Panel", buildinfo.Version)
	if !panelBundle(dir) {
		return errors.New("incomplete desktop panel")
	}
	var failed error
	for _, entry := range strings.Split(list, ",") {
		session, owner, ok := strings.Cut(entry, ":")
		id, err := strconv.ParseUint(session, 10, 32)
		if !ok || err != nil || id == 0 || owner == "" {
			return errors.New("invalid panel session")
		}
		if err := reopenPanel(dir, uint32(id), owner); err != nil {
			failed = errors.Join(failed, err)
		}
	}
	return failed
}

func reopenPanel(dir string, id uint32, owner string) error {
	var user windows.Token
	if err := windows.WTSQueryUserToken(id, &user); err != nil {
		return err
	}
	defer user.Close()
	account, err := user.GetTokenUser()
	if err != nil {
		return err
	}
	if account.User.Sid.String() != owner || account.User.Sid.IsWellKnown(windows.WinLocalSystemSid) {
		return errors.New("desktop session changed during upgrade")
	}
	var env *uint16
	if err := windows.CreateEnvironmentBlock(&env, user, false); err != nil {
		return err
	}
	defer windows.DestroyEnvironmentBlock(env)
	// All paths come from the installed binary, never the command line.
	panel := filepath.Join(dir, panelExecutable)
	start := windows.StartupInfo{Desktop: windows.StringToUTF16Ptr(`winsta0\default`)}
	start.Cb = uint32(unsafe.Sizeof(start))
	var process windows.ProcessInformation
	if err := windows.CreateProcessAsUser(user, windows.StringToUTF16Ptr(panel),
		windows.StringToUTF16Ptr(windows.ComposeCommandLine([]string{panel, "--managed-service"})),
		nil, nil, false, windows.CREATE_UNICODE_ENVIRONMENT, env, windows.StringToUTF16Ptr(dir),
		&start, &process); err != nil {
		return err
	}
	windows.CloseHandle(process.Thread)
	return windows.CloseHandle(process.Process)
}
