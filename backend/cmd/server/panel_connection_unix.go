//go:build !windows

package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"strconv"
)

const linuxPanelRuntimeDir = "/run/ackwrap-panel"
const macOSPanelConnectionDir = "/Library/Ackwrap/PanelConnections"

func publishUnixPanelConnection(dir string, address net.Addr) error {
	tcp, ok := address.(*net.TCPAddr)
	if !ok || !tcp.IP.IsLoopback() || tcp.Port <= 0 || tcp.Port > 65535 {
		return errors.New("invalid panel management address")
	}
	accounts, err := os.ReadDir(filepath.Join(serviceDataDir(), "panel-accounts"))
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return fmt.Errorf("read panel authorization list: %w", err)
	}
	token, err := readServiceToken(filepath.Join(serviceDataDir(), "management-token"))
	if err != nil {
		return fmt.Errorf("read the panel management credential: %w", err)
	}
	connection := panelConnection{PID: os.Getpid(), Port: tcp.Port, Token: token}
	for _, account := range accounts {
		uid, err := strconv.Atoi(account.Name())
		if err != nil || uid <= 0 || strconv.Itoa(uid) != account.Name() || !account.Type().IsRegular() {
			continue
		}
		if err := writeUnixPanelConnection(dir, uid, connection); err != nil {
			return fmt.Errorf("publish panel connection: %w", err)
		}
	}
	return nil
}

func writeUnixPanelConnection(dir string, uid int, connection panelConnection) error {
	file, err := os.CreateTemp(dir, ".connection-*")
	if err != nil {
		return err
	}
	defer os.Remove(file.Name())
	if err := json.NewEncoder(file).Encode(connection); err != nil {
		_ = file.Close()
		return err
	}
	if err := file.Chmod(0400); err != nil {
		_ = file.Close()
		return err
	}
	if err := file.Chown(uid, 0); err != nil {
		_ = file.Close()
		return err
	}
	if err := file.Close(); err != nil {
		return err
	}
	return os.Rename(file.Name(), filepath.Join(dir, strconv.Itoa(uid)+".json"))
}
