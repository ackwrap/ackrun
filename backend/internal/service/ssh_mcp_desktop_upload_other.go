//go:build !windows

package service

import (
	"context"

	"github.com/ackwrap/ackrun/internal/model"
)

const SSHMCPDesktopUploadSupported = false

func (*SSHHostService) UploadMCPFromDesktop(context.Context, model.SSHMCPDesktopUploadRequest) (*model.SSHMCPTransferResult, error) {
	return nil, sshError("SSH_MCP_INVALID", "此平台不支持直接读取 Windows 桌面文件，请使用 upload_file", nil)
}
