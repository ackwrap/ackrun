package main

import (
	"crypto/rand"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"unsafe"

	"golang.org/x/sys/windows"
)

const windowsPanelDirectory = "PanelConnections"

type windowsPanelConnection struct {
	PID   int    `json:"pid"`
	Port  int    `json:"port"`
	Token string `json:"token"`
}

func publishWindowsPanelConnection(address net.Addr, args []string) error {
	tcp, ok := address.(*net.TCPAddr)
	if !ok || !tcp.IP.IsLoopback() || tcp.Port <= 0 || tcp.Port > 65535 {
		return errors.New("invalid Windows management address")
	}
	accounts, err := windowsPanelInstallAccounts(args)
	if err != nil {
		return err
	}
	executable, err := os.Executable()
	if err != nil {
		return err
	}
	dir := filepath.Join(filepath.Dir(executable), windowsPanelDirectory)
	if err := os.MkdirAll(dir, 0700); err != nil {
		return fmt.Errorf("create Windows panel connection directory: %w", err)
	}
	dirPath, err := windows.UTF16PtrFromString(dir)
	if err != nil {
		return err
	}
	attributes, err := windows.GetFileAttributes(dirPath)
	if err != nil {
		return err
	}
	if attributes&windows.FILE_ATTRIBUTE_REPARSE_POINT != 0 {
		return errors.New("Windows panel connection directory must not be a link")
	}
	accountsPath := filepath.Join(serviceDataDir(), "panel-accounts.json")
	saved, err := os.ReadFile(accountsPath)
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		return fmt.Errorf("read Windows panel authorization list: %w", err)
	}
	var authorized []string
	if err == nil {
		if err := json.Unmarshal(saved, &authorized); err != nil {
			return fmt.Errorf("decode Windows panel authorization list: %w", err)
		}
	}
	added := false
	for account := range accounts {
		if !slices.Contains(authorized, account) {
			authorized = append(authorized, account)
			added = true
		}
	}
	if added {
		if err := saveWindowsPanelAccounts(accountsPath, authorized); err != nil {
			return fmt.Errorf("save Windows panel authorization list: %w", err)
		}
	}
	token, err := readServiceToken(filepath.Join(serviceDataDir(), "management-token"))
	if err != nil {
		return fmt.Errorf("read the Windows panel management credential: %w", err)
	}
	value, err := json.Marshal(windowsPanelConnection{PID: os.Getpid(), Port: tcp.Port, Token: token})
	if err != nil {
		return err
	}
	for _, account := range authorized {
		if sid, err := windows.StringToSid(account); err != nil || sid.String() != account {
			return errors.New("invalid Windows panel account in the authorization list")
		}
		if err := writeWindowsPanelConnection(dir, account, value); err != nil {
			return fmt.Errorf("publish a Windows panel connection file: %w", err)
		}
	}
	return nil
}

func saveWindowsPanelAccounts(path string, accounts []string) error {
	file, err := os.CreateTemp(filepath.Dir(path), ".panel-accounts-*")
	if err != nil {
		return err
	}
	defer os.Remove(file.Name())
	writeErr := json.NewEncoder(file).Encode(accounts)
	if err := errors.Join(writeErr, file.Close()); err != nil {
		return err
	}
	return os.Rename(file.Name(), path)
}

func windowsPanelInstallAccounts(args []string) (map[string]struct{}, error) {
	accounts := make(map[string]struct{}, 2)
	// The SCM supplies the service name followed by the two installer arguments.
	if len(args) <= 1 {
		return accounts, nil
	}
	if len(args) != 3 {
		return nil, errors.New("invalid Ackwrap service installation arguments")
	}
	installer, err := windows.StringToSid(args[1])
	if err != nil {
		return nil, fmt.Errorf("identify the Windows installer account: %w", err)
	}
	if !installer.IsWellKnown(windows.WinLocalSystemSid) {
		accounts[installer.String()] = struct{}{}
	}
	session, err := strconv.ParseUint(args[2], 10, 32)
	if err != nil {
		return nil, fmt.Errorf("identify the Windows installer session: %w", err)
	}
	if session == 0 {
		return accounts, nil
	}
	// With over-the-shoulder UAC the administrator and signed-in user differ.
	var desktopToken windows.Token
	if err := windows.WTSQueryUserToken(uint32(session), &desktopToken); err != nil {
		if errors.Is(err, windows.ERROR_NO_TOKEN) {
			return accounts, nil
		}
		return nil, fmt.Errorf("identify the desktop account for Ackwrap: %w", err)
	}
	defer desktopToken.Close()
	desktop, err := desktopToken.GetTokenUser()
	if err != nil {
		return nil, fmt.Errorf("read the desktop account for Ackwrap: %w", err)
	}
	accounts[desktop.User.Sid.String()] = struct{}{}
	return accounts, nil
}

func writeWindowsPanelConnection(dir, account string, value []byte) error {
	descriptor, err := windows.SecurityDescriptorFromString(
		"D:P(A;;FA;;;SY)(A;;FA;;;BA)(A;;FR;;;" + account + ")",
	)
	if err != nil {
		return err
	}
	security := windows.SecurityAttributes{SecurityDescriptor: descriptor}
	security.Length = uint32(unsafe.Sizeof(security))
	temporary := filepath.Join(dir, "."+rand.Text()+".tmp")
	temporaryPath, err := windows.UTF16PtrFromString(temporary)
	if err != nil {
		return err
	}
	destination, err := windows.UTF16PtrFromString(filepath.Join(dir, account+".json"))
	if err != nil {
		return err
	}
	handle, err := windows.CreateFile(temporaryPath, windows.GENERIC_WRITE, 0, &security,
		windows.CREATE_NEW, windows.FILE_ATTRIBUTE_NORMAL, 0)
	if err != nil {
		return err
	}
	defer os.Remove(temporary)
	file := os.NewFile(uintptr(handle), temporary)
	_, writeErr := file.Write(value)
	if err := errors.Join(writeErr, file.Close()); err != nil {
		return err
	}
	return windows.MoveFileEx(temporaryPath, destination, windows.MOVEFILE_REPLACE_EXISTING)
}
