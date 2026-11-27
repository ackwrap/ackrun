package service

import (
	"crypto/sha256"
	"crypto/subtle"
	"net/http"
	"time"

	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/model"
)

const (
	sshMCPUploadTicketTTL      = 15 * time.Minute
	sshMCPMaximumUploadTickets = 128
)

type sshMCPUploadGrant struct {
	request    model.SSHMCPTransferRequest
	secretHash [sha256.Size]byte
	configHash string
	expiresAt  time.Time
}

func (svc *SSHMCPService) PrepareUpload(request model.SSHMCPTransferRequest) (*model.SSHMCPUploadTicket, error) {
	remote, err := validateMCPTransfer(request)
	if err != nil {
		return nil, err
	}
	host, err := getSSHMCPHost(svc.store, request.HostID)
	if err != nil {
		return nil, normalizeSSHStoreError(err)
	}
	if !host.Enabled {
		return nil, sshError("SSH_HOST_DISABLED", "SSH Host disabled", nil)
	}
	request.Path = remote
	id, err := randomHex(16)
	if err != nil {
		return nil, err
	}
	secret, err := randomHex(32)
	if err != nil {
		return nil, err
	}
	svc.mu.Lock()
	defer svc.mu.Unlock()
	cfg, err := svc.store.GetSSHMCPConfig()
	if err != nil {
		return nil, err
	}
	if !cfg.Enabled || cfg.TokenHash == "" {
		return nil, sshError("SSH_MCP_DISABLED", "SSH MCP not enabled", nil)
	}
	if request.HostID == SSHMCPLocalHostID && !cfg.LocalEnabled {
		return nil, sshError("SSH_MCP_LOCAL_DISABLED", "Access to this machine MCP is not enabled", nil)
	}
	now := svc.now()
	for key, grant := range svc.uploads {
		if !now.Before(grant.expiresAt) || grant.configHash != cfg.TokenHash {
			delete(svc.uploads, key)
		}
	}
	if len(svc.uploads) >= sshMCPMaximumUploadTickets {
		return nil, sshError("SSH_MCP_BUSY", "Too many upload addresses to be used, please try again later", nil)
	}
	if svc.uploads == nil {
		svc.uploads = make(map[string]sshMCPUploadGrant)
	}
	expiresAt := now.Add(sshMCPUploadTicketTTL)
	svc.uploads[id] = sshMCPUploadGrant{request: request, secretHash: sha256.Sum256([]byte(secret)), configHash: cfg.TokenHash, expiresAt: expiresAt}
	logging.Info("ssh_mcp.upload_ready", "Generate single upload address: host_id=%d", request.HostID)
	return &model.SSHMCPUploadTicket{
		Status: "ready", EndpointPath: SSHMCPEndpoint + "/uploads/" + id, Method: http.MethodPut,
		Headers:   map[string]string{"Content-Type": "application/octet-stream", "Authorization": "Bearer " + secret},
		ExpiresAt: expiresAt.UnixMilli(), ExpiresInSeconds: int(sshMCPUploadTicketTTL.Seconds()),
		TimeoutSeconds: int(SSHMCPTransferTimeout.Seconds()), SingleUse: true,
		Instructions: "The file has not been uploaded yet. On the machine containing the file, PUT the raw file bytes to upload_url using all returned headers. Use curl --upload-file, PowerShell -InFile, or a Python file opened in rb mode. The temporary Authorization replaces the long-lived MCP token. The ticket binds the target, path, overwrite option, and SHA-1. Send the X-SSH-* headers exactly as returned. With host_id=-1 the upload writes directly to the device running Ackwrap, and other targets use SSH/SFTP. Begin within 15 minutes. Each ticket allows a single attempt lasting at most one hour, with no total file-size limit. Call upload_file again for a retry. Restarting Ackwrap or changing the MCP token invalidates old tickets. Confirm HTTP success and success=true, then verify bytes and the 40-digit hexadecimal sha1 before reporting completion.",
	}, nil
}

// ClaimUpload atomically consumes a scoped, single-attempt upload authorization.
// Invalid credentials must not consume a valid ticket.
func (svc *SSHMCPService) ClaimUpload(id, secret string) (*model.SSHMCPTransferRequest, error) {
	svc.mu.Lock()
	defer svc.mu.Unlock()
	cfg, err := svc.store.GetSSHMCPConfig()
	if err != nil {
		return nil, err
	}
	if !cfg.Enabled {
		return nil, sshError("SSH_MCP_DISABLED", "SSH MCP not enabled", nil)
	}
	grant, ok := svc.uploads[id]
	actual := sha256.Sum256([]byte(secret))
	if !ok || secret == "" || subtle.ConstantTimeCompare(actual[:], grant.secretHash[:]) != 1 {
		return nil, sshError("SSH_MCP_UPLOAD_INVALID", "Uploading address or temporary certificate is invalid, or the address is already in use. Call upload_file", nil)
	}
	delete(svc.uploads, id)
	if grant.request.HostID == SSHMCPLocalHostID && !cfg.LocalEnabled {
		return nil, sshError("SSH_MCP_LOCAL_DISABLED", "Access to this machine MCP is not enabled", nil)
	}
	if grant.configHash != cfg.TokenHash {
		return nil, sshError("SSH_MCP_UPLOAD_INVALID", "Uploading certificate is invalid, please call upload_file", nil)
	}
	if !svc.now().Before(grant.expiresAt) {
		return nil, sshError("SSH_MCP_UPLOAD_EXPIRED", "Uploading address expired, please call upload_file", nil)
	}
	return &grant.request, nil
}
