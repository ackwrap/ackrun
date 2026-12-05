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
	"syscall"
	"time"
)

const linuxPanelRuntimeDir = "/run/ackwrap-panel"
const macOSPanelConnectionDir = "/Library/Ackwrap/PanelConnections"

func listenUnixPanel(dir string) (net.Listener, error) {
	if dir == macOSPanelConnectionDir {
		if err := checkUnixPanelDirectory(filepath.Dir(dir)); err != nil {
			return nil, err
		}
	}
	if err := checkUnixPanelDirectory(dir); err != nil {
		return nil, err
	}
	path := filepath.Join(dir, "management.sock")
	if info, err := os.Lstat(path); err == nil {
		if info.Mode()&os.ModeSocket == 0 {
			return nil, fmt.Errorf("panel socket path is not a socket: %s", path)
		}
		conn, err := net.DialTimeout("unix", path, time.Second)
		if err == nil {
			_ = conn.Close()
			return nil, fmt.Errorf("panel socket is already listening: %s", path)
		}
		if !errors.Is(err, syscall.ECONNREFUSED) {
			return nil, fmt.Errorf("check existing panel socket: %w", err)
		}
		if err := os.Remove(path); err != nil {
			return nil, fmt.Errorf("remove stale panel socket: %w", err)
		}
	} else if !errors.Is(err, os.ErrNotExist) {
		return nil, fmt.Errorf("check panel socket path: %w", err)
	}
	listener, err := net.Listen("unix", path)
	if err != nil {
		return nil, fmt.Errorf("listen on panel socket: %w", err)
	}
	// Authorized users read their protected Token file. The socket itself still
	// uses the same HTTP authentication as the TCP listener.
	if err := os.Chmod(path, 0666); err != nil {
		_ = listener.Close()
		return nil, fmt.Errorf("set panel socket permissions: %w", err)
	}
	return unixPanelListener{Listener: listener}, nil
}

func checkUnixPanelDirectory(dir string) error {
	info, err := os.Lstat(dir)
	if err != nil {
		return fmt.Errorf("check panel socket directory: %w", err)
	}
	if !info.IsDir() || info.Mode().Perm()&0022 != 0 || info.Sys().(*syscall.Stat_t).Uid != 0 {
		return fmt.Errorf("panel socket directory must be root-owned and protected: %s", dir)
	}
	return nil
}

type unixPanelListener struct{ net.Listener }

func (listener unixPanelListener) Accept() (net.Conn, error) {
	conn, err := listener.Listener.Accept()
	if err != nil {
		return nil, err
	}
	return unixPanelConn{Conn: conn}, nil
}

type unixPanelConn struct{ net.Conn }

// Local-only management routes also work over the protected Unix listener.
func (unixPanelConn) RemoteAddr() net.Addr {
	return &net.TCPAddr{IP: net.IPv4(127, 0, 0, 1)}
}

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
