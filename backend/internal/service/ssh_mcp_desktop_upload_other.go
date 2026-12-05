//go:build !windows

package service

import (
	"context"

	"github.com/ackwrap/ackrun/internal/model"
)

const SSHMCPDesktopUploadSupported = false

func (*SSHHostService) UploadMCPFromDesktop(context.Context, model.SSHMCPDesktopUploadRequest) (*model.SSHMCPTransferResult, error) {
	return nil, sshError("SSH_MCP_INVALID", "This platform does not support direct reading of Windows desktop files, please use upload_file", nil)
}
