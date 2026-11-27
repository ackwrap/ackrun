package service

import (
	"context"
	"crypto/sha256"
	"crypto/subtle"
	"errors"
	"io"
	"os"
	"path"
	"sort"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/pkg/sftp"

	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/model"
)

const sshMaximumSFTPPathSize = 4096

type SSHSFTPDownload struct {
	Reader     io.ReadCloser
	Name       string
	Size       int64
	ModifiedAt time.Time
}

func (svc *SSHHostService) ListSFTP(ctx context.Context, sessionID, token, requestedPath string) (*model.SSHSFTPListResponse, error) {
	managed, client, err := svc.sftpClient(sessionID, token)
	if err != nil {
		return nil, err
	}
	defer managed.sftpOps.Done()
	remotePath, err := normalizeSFTPPath(requestedPath, true)
	if err != nil {
		return nil, err
	}
	realPath, err := client.RealPath(remotePath)
	if err != nil {
		return nil, svc.sftpOperationError(managed, "list", "Failed to read SFTP directory", err)
	}
	entries, err := client.ReadDirContext(ctx, realPath)
	if err != nil {
		return nil, svc.sftpOperationError(managed, "list", "Failed to read SFTP directory", err)
	}
	home, err := client.RealPath(".")
	if err != nil {
		return nil, svc.sftpOperationError(managed, "list", "Failed to read SFTP home directory", err)
	}
	sort.Slice(entries, func(left, right int) bool {
		if entries[left].IsDir() != entries[right].IsDir() {
			return entries[left].IsDir()
		}
		return strings.ToLower(entries[left].Name()) < strings.ToLower(entries[right].Name())
	})
	items := make([]model.SSHSFTPEntry, 0, len(entries))
	for _, entry := range entries {
		items = append(items, model.SSHSFTPEntry{
			Name:       entry.Name(),
			Path:       path.Join(realPath, entry.Name()),
			IsDir:      entry.IsDir(),
			IsSymlink:  entry.Mode()&os.ModeSymlink != 0,
			Size:       entry.Size(),
			Mode:       entry.Mode().String(),
			ModifiedAt: entry.ModTime().UnixMilli(),
		})
	}
	managed.lastActive.Store(svc.now().UnixMilli())
	logging.Info("ssh_sftp.list", "Read SFTP directory: host_id=%d entries=%d", managed.host.ID, len(items))
	return &model.SSHSFTPListResponse{
		Path: realPath, Parent: path.Dir(realPath), Home: home, Entries: items,
	}, nil
}

func (svc *SSHHostService) CreateSFTPDirectory(sessionID, token, requestedPath string) error {
	managed, client, err := svc.sftpClient(sessionID, token)
	if err != nil {
		return err
	}
	defer managed.sftpOps.Done()
	remotePath, err := normalizeSFTPPath(requestedPath, false)
	if err != nil {
		return err
	}
	if err := client.Mkdir(remotePath); err != nil {
		return svc.sftpOperationError(managed, "mkdir", "Failed to create SFTP directory", err)
	}
	managed.lastActive.Store(svc.now().UnixMilli())
	logging.Info("ssh_sftp.mkdir", "Create SFTP directory: host_id=%d", managed.host.ID)
	return nil
}

func (svc *SSHHostService) CreateSFTPFile(sessionID, token, requestedPath string) error {
	managed, client, err := svc.sftpClient(sessionID, token)
	if err != nil {
		return err
	}
	defer managed.sftpOps.Done()
	if strings.Contains(requestedPath, "\\") {
		return sshError("SSH_SFTP_INVALID_PATH", "New file path cannot contain backslash", nil)
	}
	remotePath, err := normalizeSFTPPath(requestedPath, false)
	if err != nil {
		return err
	}
	if _, err := client.Lstat(remotePath); err == nil {
		return sshError("SSH_SFTP_EXISTS", "A file with the same name already exists at a remote end", nil)
	} else if !errors.Is(err, os.ErrNotExist) && !errors.Is(err, sftp.ErrSSHFxNoSuchFile) {
		return svc.sftpOperationError(managed, "create", "Failed to read remote SFTP file information", err)
	}
	file, err := client.OpenFile(remotePath, os.O_WRONLY|os.O_CREATE|os.O_EXCL)
	if err != nil {
		return svc.sftpOperationError(managed, "create", "Failed to create SFTP file", err)
	}
	if err := file.Close(); err != nil {
		return svc.sftpOperationError(managed, "create", "File created, but the save result is not confirmed. Please update the directory", err)
	}
	managed.lastActive.Store(svc.now().UnixMilli())
	logging.Info("ssh_sftp.create", "Create SFTP file: host_id=%d", managed.host.ID)
	return nil
}

func (svc *SSHHostService) RenameSFTP(sessionID, token, oldPath, newPath string) error {
	managed, client, err := svc.sftpClient(sessionID, token)
	if err != nil {
		return err
	}
	defer managed.sftpOps.Done()
	oldPath, err = normalizeSFTPPath(oldPath, false)
	if err != nil {
		return err
	}
	newPath, err = normalizeSFTPPath(newPath, false)
	if err != nil {
		return err
	}
	if oldPath == newPath {
		return nil
	}
	if _, err := client.Lstat(newPath); err == nil {
		return sshError("SSH_SFTP_EXISTS", "A file with the same name already exists at a remote end", nil)
	} else if !errors.Is(err, os.ErrNotExist) && !errors.Is(err, sftp.ErrSSHFxNoSuchFile) {
		return svc.sftpOperationError(managed, "rename", "Failed to read rename target", err)
	}
	if err := client.Rename(oldPath, newPath); err != nil {
		return svc.sftpOperationError(managed, "rename", "Failed to rename SFTP file", err)
	}
	managed.lastActive.Store(svc.now().UnixMilli())
	logging.Info("ssh_sftp.rename", "Rename SFTP file: host_id=%d", managed.host.ID)
	return nil
}

func (svc *SSHHostService) DeleteSFTP(sessionID, token, requestedPath string, recursive bool) error {
	managed, client, err := svc.sftpClient(sessionID, token)
	if err != nil {
		return err
	}
	defer managed.sftpOps.Done()
	remotePath, err := normalizeSFTPPath(requestedPath, false)
	if err != nil {
		return err
	}
	info, err := client.Lstat(remotePath)
	if err != nil {
		return svc.sftpOperationError(managed, "delete", "Failed to read to delete SFTP file", err)
	}
	if info.IsDir() {
		if recursive {
			err = client.RemoveAll(remotePath)
		} else {
			err = client.RemoveDirectory(remotePath)
		}
	} else {
		err = client.Remove(remotePath)
	}
	if err != nil {
		return svc.sftpOperationError(managed, "delete", "Failed to delete SFTP file", err)
	}
	managed.lastActive.Store(svc.now().UnixMilli())
	logging.Info("ssh_sftp.delete", "Delete SFTP file: host_id=%d recursive=%t", managed.host.ID, recursive)
	return nil
}

func (svc *SSHHostService) UploadSFTP(sessionID, token, requestedPath string, overwrite bool, content io.ReadCloser) (written int64, resultErr error) {
	managed, client, err := svc.sftpClient(sessionID, token)
	if err != nil {
		_ = content.Close()
		return 0, err
	}
	uploadID, registered := managed.registerSFTPUpload(content)
	if !registered {
		_ = content.Close()
		managed.sftpOps.Done()
		return 0, sshError("SSH_SESSION_NOT_FOUND", "SSH Session Closed", nil)
	}
	defer func() {
		_ = content.Close()
		managed.unregisterSFTPUpload(uploadID)
		managed.sftpOps.Done()
	}()
	remotePath, err := normalizeSFTPPath(requestedPath, false)
	if err != nil {
		return 0, err
	}
	_, statErr := client.Lstat(remotePath)
	targetExists := statErr == nil
	if statErr != nil && !errors.Is(statErr, os.ErrNotExist) && !errors.Is(statErr, sftp.ErrSSHFxNoSuchFile) {
		return 0, svc.sftpOperationError(managed, "upload", "Failed to read remote SFTP file information", statErr)
	}
	if targetExists && !overwrite {
		return 0, sshError("SSH_SFTP_EXISTS", "A file with the same name already exists at a remote end, please confirm overwrite", nil)
	}
	if targetExists && overwrite {
		if _, supported := client.HasExtension("posix-rename@openssh.com"); !supported {
			return 0, sshError("SSH_SFTP_UNSUPPORTED", "Remote SFTP service does not support secure coverage. Please rename or delete the original file", nil)
		}
	}
	tempID, err := randomHex(12)
	if err != nil {
		return 0, sshError("SSH_SFTP_FAILED", "Could not create SFTP upload temporary file", err)
	}
	tempPath := path.Join(path.Dir(remotePath), ".ackwrap-upload-"+tempID)
	file, err := client.OpenFile(tempPath, os.O_WRONLY|os.O_CREATE|os.O_EXCL)
	if err != nil {
		return 0, svc.sftpOperationError(managed, "upload", "Failed to create remote SFTP file", err)
	}
	tempExists := true
	defer func() {
		if tempExists {
			if cleanupErr := client.Remove(tempPath); cleanupErr != nil {
				logging.Error("ssh_sftp.upload", "Could not remove the temporary SFTP upload file: host_id=%d", managed.host.ID)
				cleanupErr = sshError("SSH_SFTP_FAILED", "Could not remove the temporary SFTP upload file", cleanupErr)
				if resultErr != nil {
					resultErr = errors.Join(resultErr, cleanupErr)
				} else {
					resultErr = cleanupErr
				}
			}
		}
	}()
	written, copyErr := io.Copy(file, &sshSFTPActivityReader{reader: content, active: &managed.lastActive, now: svc.now})
	closeErr := file.Close()
	if copyErr != nil {
		return written, svc.sftpOperationError(managed, "upload", "Failed to upload SFTP file", copyErr)
	}
	if closeErr != nil {
		return written, svc.sftpOperationError(managed, "upload", "Failed to save remote SFTP file", closeErr)
	}
	if targetExists {
		err = client.PosixRename(tempPath, remotePath)
	} else {
		err = client.Rename(tempPath, remotePath)
	}
	if err != nil {
		return written, svc.sftpOperationError(managed, "upload", "Failed to submit a remote SFTP file", err)
	}
	tempExists = false
	logging.Info("ssh_sftp.upload", "Upload SFTP file: host_id=%d bytes=%d", managed.host.ID, written)
	return written, nil
}

func (managed *managedSSHSession) registerSFTPUpload(content io.ReadCloser) (uint64, bool) {
	managed.mu.Lock()
	defer managed.mu.Unlock()
	if managed.terminated {
		return 0, false
	}
	managed.nextUpload++
	if managed.uploads == nil {
		managed.uploads = make(map[uint64]io.ReadCloser)
	}
	managed.uploads[managed.nextUpload] = content
	return managed.nextUpload, true
}

func (managed *managedSSHSession) unregisterSFTPUpload(id uint64) {
	managed.mu.Lock()
	delete(managed.uploads, id)
	managed.mu.Unlock()
}

func (svc *SSHHostService) OpenSFTPDownload(sessionID, token, requestedPath string) (*SSHSFTPDownload, error) {
	managed, client, err := svc.sftpClient(sessionID, token)
	if err != nil {
		return nil, err
	}
	releaseOperation := true
	defer func() {
		if releaseOperation {
			managed.sftpOps.Done()
		}
	}()
	remotePath, err := normalizeSFTPPath(requestedPath, false)
	if err != nil {
		return nil, err
	}
	file, err := client.Open(remotePath)
	if err != nil {
		return nil, svc.sftpOperationError(managed, "download", "Failed to open SFTP file", err)
	}
	info, err := file.Stat()
	if err != nil {
		_ = file.Close()
		return nil, svc.sftpOperationError(managed, "download", "Failed to read SFTP file information", err)
	}
	if info.IsDir() {
		_ = file.Close()
		return nil, sshError("SSH_SFTP_INVALID_PATH", "Directory cannot be downloaded directly", nil)
	}
	managed.lastActive.Store(svc.now().UnixMilli())
	logging.Info("ssh_sftp.download", "Download SFTP file: host_id=%d bytes=%d", managed.host.ID, info.Size())
	releaseOperation = false
	return &SSHSFTPDownload{
		Reader: &sshSFTPActivityReadCloser{
			ReadCloser: file, active: &managed.lastActive, now: svc.now, done: managed.sftpOps.Done,
		},
		Name: info.Name(), Size: info.Size(), ModifiedAt: info.ModTime(),
	}, nil
}

func (svc *SSHHostService) sftpClient(sessionID, token string) (*managedSSHSession, *sftp.Client, error) {
	if sessionID == "" || token == "" {
		return nil, nil, sshError("SSH_SESSION_NOT_FOUND", "SSH session not found or authorization is invalid", nil)
	}
	svc.sessionMu.Lock()
	managed := svc.sessions[sessionID]
	svc.sessionMu.Unlock()
	if managed == nil {
		return nil, nil, sshError("SSH_SESSION_NOT_FOUND", "SSH session not found or authorization is invalid", nil)
	}
	tokenHash := sha256.Sum256([]byte(token))
	managed.mu.Lock()
	if managed.terminated || subtle.ConstantTimeCompare(managed.sftpToken[:], tokenHash[:]) != 1 {
		managed.mu.Unlock()
		return nil, nil, sshError("SSH_SESSION_NOT_FOUND", "SSH session not found or authorization is invalid", nil)
	}
	if managed.sftp != nil {
		client := managed.sftp
		managed.sftpOps.Add(1)
		managed.mu.Unlock()
		return managed, client, nil
	}
	sshClient := managed.client
	managed.mu.Unlock()

	client, err := sftp.NewClient(sshClient)
	if err != nil {
		return nil, nil, svc.sftpOperationError(managed, "connect", "SFTP is unsupported on the remote host", err)
	}
	managed.mu.Lock()
	if managed.terminated {
		managed.mu.Unlock()
		_ = client.Close()
		return nil, nil, sshError("SSH_SESSION_NOT_FOUND", "SSH Session Closed", nil)
	}
	if managed.sftp == nil {
		managed.sftp = client
	} else {
		extraClient := client
		client = managed.sftp
		managed.sftpOps.Add(1)
		managed.mu.Unlock()
		_ = extraClient.Close()
		managed.lastActive.Store(svc.now().UnixMilli())
		return managed, client, nil
	}
	managed.sftpOps.Add(1)
	managed.mu.Unlock()
	managed.lastActive.Store(svc.now().UnixMilli())
	return managed, client, nil
}

func (svc *SSHHostService) sftpOperationError(managed *managedSSHSession, operation, message string, err error) error {
	code := "SSH_SFTP_FAILED"
	if operation == "connect" {
		code = "SSH_SFTP_UNAVAILABLE"
	}
	switch {
	case errors.Is(err, os.ErrNotExist), errors.Is(err, sftp.ErrSSHFxNoSuchFile):
		code, message = "SSH_SFTP_NOT_FOUND", "SFTP file or directory does not exist"
	case errors.Is(err, os.ErrPermission), errors.Is(err, sftp.ErrSSHFxPermissionDenied):
		code, message = "SSH_SFTP_PERMISSION_DENIED", "SFTP operation rejected from a remote end"
	case errors.Is(err, sftp.ErrSSHFxOpUnsupported):
		code, message = "SSH_SFTP_UNSUPPORTED", "Remote SFTP service does not support this operation"
	}
	logging.Error("ssh_sftp."+operation, "SFTP operation failed: host_id=%d code=%s", managed.host.ID, code)
	return sshError(code, message, err)
}

func normalizeSFTPPath(value string, allowCurrent bool) (string, error) {
	if value == "" {
		if allowCurrent {
			return ".", nil
		}
		return "", sshError("SSH_SFTP_INVALID_PATH", "SFTP path cannot be empty", nil)
	}
	if len(value) > sshMaximumSFTPPathSize || strings.ContainsAny(value, "\x00\r\n") {
		return "", sshError("SSH_SFTP_INVALID_PATH", "SFTP path invalid or too long", nil)
	}
	cleaned := path.Clean(value)
	if !allowCurrent && (cleaned == "." || cleaned == "/" || cleaned == ".." || strings.HasPrefix(cleaned, "../")) {
		return "", sshError("SSH_SFTP_INVALID_PATH", "Prohibit changes to the SFTP root directory or current directory", nil)
	}
	return cleaned, nil
}

type sshSFTPActivityReader struct {
	reader io.Reader
	active *atomic.Int64
	now    func() time.Time
}

func (reader *sshSFTPActivityReader) Read(content []byte) (int, error) {
	count, err := reader.reader.Read(content)
	if count > 0 {
		reader.active.Store(reader.now().UnixMilli())
	}
	return count, err
}

type sshSFTPActivityReadCloser struct {
	io.ReadCloser
	active *atomic.Int64
	now    func() time.Time
	done   func()
	once   sync.Once
}

func (reader *sshSFTPActivityReadCloser) Read(content []byte) (int, error) {
	count, err := reader.ReadCloser.Read(content)
	if count > 0 {
		reader.active.Store(reader.now().UnixMilli())
	}
	if err != nil {
		reader.once.Do(reader.done)
	}
	return count, err
}

func (reader *sshSFTPActivityReadCloser) Close() error {
	err := reader.ReadCloser.Close()
	reader.once.Do(reader.done)
	return err
}
