package service

import (
	"errors"
	"fmt"
	"os"
	"runtime"
	"strings"
)

type coreRecoveryIntent string

const (
	recoverRunning coreRecoveryIntent = "running"
	recoverStopped coreRecoveryIntent = "stopped"
)

// procd can respawn the process, not the Box. Keep the last acknowledged
// intent across daemon restarts on the same boot. A machine reboot forgets it.
func coreRecoveryBootID() (string, error) {
	data, err := os.ReadFile("/proc/sys/kernel/random/boot_id")
	if err != nil {
		return "", fmt.Errorf("Reading system startup identifier failed: %w", err)
	}
	id := strings.TrimSpace(string(data))
	if len(id) != 36 || strings.ContainsAny(id, " \t\n\r") {
		return "", errors.New("The system launch mark is not working.")
	}
	return id, nil
}

func (svc *SingboxService) readCoreRecoveryIntent() (coreRecoveryIntent, error) {
	if svc.paths == nil || svc.paths.DataDir == "" || runtime.GOOS != "linux" {
		return "", nil
	}
	data, err := os.ReadFile(svc.paths.CoreRecoveryIntentPath())
	if os.IsNotExist(err) {
		return "", nil
	}
	if err != nil {
		return "", fmt.Errorf("Reading embedded core recovery failed: %w", err)
	}
	boot, value, ok := strings.Cut(strings.TrimSpace(string(data)), " ")
	intent := coreRecoveryIntent(value)
	if !ok || len(boot) != 36 || intent != recoverRunning && intent != recoverStopped {
		return "", errors.New("Embedded core recovery is invalid, not automatically activated")
	}
	current, err := coreRecoveryBootID()
	if err != nil || boot != current {
		return "", err
	}
	return intent, nil
}

// The caller owns the instance lease. Write before returning success, so an
// interrupted stop is not rolled back by the next Ackwrap process.
func (svc *SingboxService) writeCoreRecoveryIntent(intent coreRecoveryIntent) error {
	if svc.paths == nil || svc.paths.DataDir == "" || runtime.GOOS != "linux" {
		return nil
	}
	boot, err := coreRecoveryBootID()
	if err != nil {
		return err
	}
	if err := writePrivateStateFile(svc.paths.CoreRecoveryIntentPath(), []byte(boot+" "+string(intent)+"\n")); err != nil {
		return fmt.Errorf("Saving embedded core recovery failed: %w", err)
	}
	return nil
}

func (svc *SingboxService) recoverySnapshotRequired() error {
	if svc.paths == nil || svc.paths.DataDir == "" || runtime.GOOS != "linux" {
		return nil
	}
	// Only the desired state expires across a reboot. The record still
	// establishes that this is not a legacy installation without a snapshot.
	if _, err := os.Stat(svc.paths.CoreRecoveryIntentPath()); err != nil {
		if os.IsNotExist(err) {
			return nil
		}
		return fmt.Errorf("Checking for embedded core recovery failed: %w", err)
	}
	return errors.New("Missing applied configuration snapshots; unloaded candidate configuration is not used, check and reload significantly")
}
