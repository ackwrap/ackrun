package service

import (
	"context"
	"os"
	"path/filepath"
	"strings"

	"golang.org/x/sys/windows"

	"github.com/ackwrap/ackrun/internal/model"
)

const SSHMCPDesktopUploadSupported = true

// UploadMCPFromDesktop is exposed only by the authenticated loopback transport.
func (svc *SSHHostService) UploadMCPFromDesktop(ctx context.Context, request model.SSHMCPDesktopUploadRequest) (*model.SSHMCPTransferResult, error) {
	if _, err := getSSHMCPHost(svc.store, SSHMCPLocalHostID); err != nil {
		return nil, err
	}
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	source, size, err := openMCPDesktopUploadSource(request.SourcePath)
	if err != nil {
		return nil, err
	}
	return svc.UploadMCPStream(ctx, request.SSHMCPTransferRequest, source, size)
}

func openMCPDesktopUploadSource(name string) (*os.File, int64, error) {
	volume := filepath.VolumeName(name)
	if len(name) > sshMaximumSFTPPathSize || !filepath.IsAbs(name) ||
		len(volume) != 2 || volume[1] != ':' || strings.ContainsAny(name[len(volume):], ":\x00\r\n") {
		return nil, 0, sshError("SSH_MCP_INVALID", "source_path 必须是 Windows 本地磁盘的绝对文件路径；其他文件请使用 upload_file", nil)
	}
	drive := volume + `\`
	driveName, err := windows.UTF16PtrFromString(drive)
	if err != nil {
		return nil, 0, sshError("SSH_MCP_INVALID", "source_path 的盘符无效", err)
	}
	switch windows.GetDriveType(driveName) {
	case windows.DRIVE_FIXED, windows.DRIVE_REMOVABLE:
	default:
		return nil, 0, sshError("SSH_MCP_INVALID", "source_path 不支持网络盘或设备；请使用 upload_file", nil)
	}

	// Opening relative to the drive also prevents a symlink from redirecting
	// an otherwise local-looking path to a network share or another volume.
	root, err := os.OpenRoot(drive)
	if err != nil {
		return nil, 0, sshError("SSH_MCP_SOURCE_FAILED", "无法打开本地磁盘", err)
	}
	defer root.Close()
	file, err := root.Open(strings.TrimLeft(name[len(volume):], `\/`))
	if err != nil {
		return nil, 0, sshError("SSH_MCP_SOURCE_FAILED", "无法打开本地源文件", err)
	}
	info, err := file.Stat()
	if err != nil || !info.Mode().IsRegular() {
		_ = file.Close()
		return nil, 0, sshError("SSH_MCP_SOURCE_FAILED", "源文件必须是普通文件", err)
	}
	return file, info.Size(), nil
}
