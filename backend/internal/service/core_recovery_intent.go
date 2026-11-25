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
		return "", fmt.Errorf("读取系统启动标识失败: %w", err)
	}
	id := strings.TrimSpace(string(data))
	if len(id) != 36 || strings.ContainsAny(id, " \t\n\r") {
		return "", errors.New("系统启动标识无效")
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
		return "", fmt.Errorf("读取内嵌核心恢复状态失败: %w", err)
	}
	boot, value, ok := strings.Cut(strings.TrimSpace(string(data)), " ")
	intent := coreRecoveryIntent(value)
	if !ok || len(boot) != 36 || intent != recoverRunning && intent != recoverStopped {
		return "", errors.New("内嵌核心恢复状态无效，不自动启动")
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
		return fmt.Errorf("保存内嵌核心恢复状态失败: %w", err)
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
		return fmt.Errorf("检查内嵌核心恢复状态失败: %w", err)
	}
	return errors.New("缺少已应用配置快照；不会使用未重载的候选配置，请检查并显式重载")
}
