package mcpserver

import (
	"context"

	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/service"
)

const sshUploadFileDescription = "Upload a file from the caller's machine to the selected target. With local access enabled, host_id=-1 refers to the device running Ackwrap and the HTTP body streams directly to that device. Other targets use SSH/SFTP. First send host_id, the destination path, and optional overwrite and sha1 (a 40-digit hexadecimal SHA-1). The response provides a one-time upload_url, the PUT method, temporary headers, and the expiration time. This step does not upload the file. On the machine containing the file, use curl --upload-file, Bash, PowerShell -InFile, or a Python binary file stream to PUT the raw bytes to upload_url with all returned headers unchanged. Use the returned temporary Authorization. The URL allows one attempt, which must begin within 15 minutes and may run for up to one hour. There is no total file-size limit. Verify bytes and sha1 in the HTTP response with success=true. Request a new URL after a failed or expired attempt."

func prepareSSHUpload(ctx context.Context, uploads *service.SSHMCPService, input model.SSHMCPTransferRequest) (*model.SSHMCPUploadTicket, error) {
	baseURL, _ := ctx.Value(requestBaseURLKey{}).(string)
	if baseURL == "" {
		return nil, &service.SSHServiceError{Code: "SSH_MCP_INVALID", Message: "Could not determine the upload URL. Connect to SSH MCP directly using its LAN HTTP address"}
	}
	ticket, err := uploads.PrepareUpload(input)
	if err != nil {
		return nil, err
	}
	ticket.UploadURL = baseURL + ticket.EndpointPath
	return ticket, nil
}
