package service

import (
	"errors"

	"golang.org/x/sys/windows"
)

func (embeddedLibrary) CheckTUNStartPermissions() error {
	if !windows.GetCurrentProcessToken().IsElevated() {
		return errors.New("TUN 模式需要管理员权限；请以管理员身份运行 Ackwrap，或直接切换到 Mixed")
	}
	return nil
}
