//go:build linux && !android

package service

import (
	"errors"
	"fmt"
	"net"
	"os"
	"slices"
	"strconv"
	"time"

	"golang.org/x/sys/unix"

	"github.com/ackwrap/ackrun/internal/logging"
)

// The pinned sing-tun opens the control device without O_CLOEXEC and doesn't
// expose its fd. Keep the running core's descriptors open, but don't pass them
// to the detached shell, opkg, or its children. The caller holds lifecycleMu.
func protectUpdateTUNDescriptors() error {
	entries, err := os.ReadDir("/proc/self/fd")
	if err != nil {
		return err
	}
	for _, entry := range entries {
		fd, err := strconv.Atoi(entry.Name())
		if err != nil || fd < 3 {
			continue
		}
		flags, err := unix.FcntlInt(uintptr(fd), unix.F_GETFD, 0)
		if errors.Is(err, unix.EBADF) {
			continue // A short-lived file or the directory itself already closed.
		}
		if err != nil {
			return err
		}
		if flags&unix.FD_CLOEXEC != 0 {
			continue
		}
		path, err := os.Readlink("/proc/self/fd/" + entry.Name())
		if errors.Is(err, os.ErrNotExist) {
			continue
		}
		if err != nil {
			return err
		}
		if path != "/dev/net/tun" && path != "/dev/tun" {
			continue
		}
		if _, err := unix.FcntlInt(uintptr(fd), unix.F_SETFD, flags|unix.FD_CLOEXEC); err != nil {
			return err
		}
		logging.Info("app_update.install", "Isolated the running TUN from the update installer")
	}
	return nil
}

// Installers through 1.5.7 can keep the old TUN alive for the remainder of
// their 10s opkg heartbeat, even after the old daemon released its core lease.
// Wait before Box.Start: once it fails we can't prove its cleanup succeeded.
func (svc *SingboxService) waitForUpdateTUN(state activeTUNState) error {
	if !state.Enabled || state.InterfaceName == "" || svc.dnsmasqSupported == nil || !svc.dnsmasqSupported() {
		return nil
	}
	lock, err := os.Stat(svc.paths.AppUpdateLockPath())
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return fmt.Errorf("Check OpenWrt update lock: %w", err)
	}
	if time.Since(lock.ModTime()) > appUpdateLockMaxAge {
		return nil
	}
	return svc.waitForTUNRelease(state.InterfaceName, 15*time.Second)
}

func (svc *SingboxService) waitForTUNRelease(name string, timeout time.Duration) error {
	start := time.Now()
	waiting := false
	for {
		if svc.closing.Load() {
			return errors.New("Ackwrap is closing")
		}
		interfaces, err := net.Interfaces()
		if err != nil {
			return fmt.Errorf("Check TUN availability during OpenWrt update: %w", err)
		}
		if !slices.ContainsFunc(interfaces, func(iface net.Interface) bool { return iface.Name == name }) {
			if waiting {
				logging.Info("app_update.restore", "Previous TUN released; resuming core startup")
			}
			return nil
		}
		if !waiting {
			logging.Info("app_update.restore", "Waiting for the previous installer to release the TUN")
			waiting = true
		}
		if time.Since(start) >= timeout {
			return errors.New("The TUN is still in use after the OpenWrt update. Check the interface and retry starting the core")
		}
		time.Sleep(100 * time.Millisecond)
	}
}
