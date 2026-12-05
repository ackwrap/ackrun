package main

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"runtime"
	"strings"

	"github.com/ackwrap/ackrun/internal/paths"
)

const managedListenAddr = "127.0.0.1:18080"

type panelConnection struct {
	PID   int    `json:"pid"`
	Port  int    `json:"port"`
	Token string `json:"token"`
}

// This exit code is also consumed by the Windows installer.
const managedAddressInUseExitCode = 2

var errManagedAddressInUse = errors.New("could not allocate a loopback management port")

func serviceDataDir() string {
	switch runtime.GOOS {
	case "windows":
		// LocalSystem's profile is protected by the OS, including on a
		// multi-user system. Go's Unix file modes alone do not set Windows ACLs.
		return filepath.Join(os.Getenv("SystemRoot"), "System32", "config", "systemprofile", "Ackwrap")
	case "darwin":
		return "/Library/Application Support/Ackwrap"
	default:
		return "/var/lib/ackwrap"
	}
}

func readServiceToken(path string) (string, error) {
	value, err := os.ReadFile(path)
	if err != nil {
		return "", err
	}
	token := strings.TrimSpace(string(value))
	if len(token) < 32 {
		return "", errors.New("invalid system service token file")
	}
	return token, nil
}

func printServiceToken() error {
	token, err := readServiceToken(filepath.Join(serviceDataDir(), "management-token"))
	if err != nil {
		return fmt.Errorf("read service token (run as administrator after starting the service): %w", err)
	}
	_, err = fmt.Fprintln(os.Stdout, token)
	return err
}

func startManagedBackend(ctx context.Context, listenAddr string, publishAddress func(net.Addr) error) error {
	dir := serviceDataDir()
	if !filepath.IsAbs(dir) {
		return errors.New("system service data directory must be absolute")
	}
	if err := os.MkdirAll(dir, 0700); err != nil {
		return fmt.Errorf("create system service data directory: %w", err)
	}
	if err := os.Chmod(dir, 0700); err != nil {
		return fmt.Errorf("protect system service data directory: %w", err)
	}
	token, err := ensureServiceToken(dir)
	if err != nil {
		return fmt.Errorf("initialize system service token: %w", err)
	}
	if err := os.Setenv("ACKWRAP_MANAGED_SERVICE", "1"); err != nil {
		return err
	}
	return run(ctx, serverConfig{ListenAddr: listenAddr, APIToken: token}, paths.ForDataDir(dir), publishAddress)
}

func ensureServiceToken(dir string) (string, error) {
	path := filepath.Join(dir, "management-token")
	token, err := readServiceToken(path)
	if !errors.Is(err, os.ErrNotExist) {
		return token, err
	}

	var entropy [32]byte
	rand.Read(entropy[:])
	token = hex.EncodeToString(entropy[:])
	// Keep the active token intact even if first-time setup is interrupted.
	file, err := os.CreateTemp(dir, ".token-*")
	if err != nil {
		return "", err
	}
	defer os.Remove(file.Name())
	_, writeErr := fmt.Fprintln(file, token)
	if err := errors.Join(writeErr, file.Sync(), file.Close()); err != nil {
		return "", err
	}
	// Link is atomic and, unlike Rename on Unix, never overwrites another
	// successful first-start request. The supported filesystems support links.
	if err := os.Link(file.Name(), path); err != nil {
		if errors.Is(err, os.ErrExist) {
			return readServiceToken(path)
		}
		return "", err
	}
	return token, nil
}
