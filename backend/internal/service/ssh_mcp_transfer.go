package service

import (
	"bytes"
	"context"
	"crypto/sha1"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"os"
	"path"
	"strconv"
	"strings"
	"time"

	"github.com/pkg/sftp"
	"golang.org/x/crypto/ssh"

	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/model"
)

const (
	SSHMCPTransferTimeout   = time.Hour
	sshMCPUploadConcurrency = 16
)

// ReadFromWithConcurrency treats io.ErrUnexpectedEOF as the normal final short
// chunk. Preserve errors from the source itself so truncated HTTP streams cannot
// be published when their length is unknown.
type sshMCPUploadSource struct {
	io.Reader
	err error
}

func (source *sshMCPUploadSource) Read(data []byte) (int, error) {
	n, err := source.Reader.Read(data)
	if err != nil && err != io.EOF {
		source.err = err
	}
	return n, err
}

var (
	errMCPSourceAddressDenied = errors.New("MCP source address is not public")
	mcpSourceCGNATPrefix      = netip.MustParsePrefix("100.64.0.0/10")
)

func (svc *SSHHostService) UploadMCP(ctx context.Context, request model.SSHMCPUploadRequest) (any, error) {
	if request.Content != nil && request.SourceURL != "" {
		return nil, sshError("SSH_MCP_INVALID", "Grant and source_url cannot be supplied simultaneously", nil)
	}
	if request.Content != nil {
		if len(*request.Content) > base64.StdEncoding.EncodedLen(sshMCPMaxContent) {
			return nil, sshError("SSH_MCP_FILE_LIMIT", "Inline files exceeding 1 MiB, use current HTTP to upload or source_url", nil)
		}
		content, err := base64.StdEncoding.DecodeString(*request.Content)
		if err != nil {
			return nil, sshError("SSH_MCP_INVALID", "Contact must be effective", nil)
		}
		if len(content) > sshMCPMaxContent {
			return nil, sshError("SSH_MCP_FILE_LIMIT", "Inline files exceeding 1 MiB, use current HTTP to upload or source_url", nil)
		}
		return svc.UploadMCPStream(ctx, request.SSHMCPTransferRequest, io.NopCloser(bytes.NewReader(content)), int64(len(content)))
	}
	if request.SourceURL != "" {
		return svc.UploadMCPFromURL(ctx, request.SSHMCPTransferRequest, request.SourceURL)
	}
	return svc.PrepareMCPTransfer(request.SSHMCPTransferRequest, true)
}

func validateMCPTransfer(request model.SSHMCPTransferRequest) (string, error) {
	remote, err := normalizeMCPPath(request.HostID, request.Path, false)
	if err != nil {
		return "", err
	}
	if request.SHA1 != "" {
		decoded, err := hex.DecodeString(request.SHA1)
		if err != nil || len(decoded) != sha1.Size {
			return "", sshError("SSH_MCP_INVALID", "SHA-1 must be a 40-bit hexadecimal string", nil)
		}
	}
	return remote, nil
}

func (svc *SSHHostService) PrepareMCPTransfer(request model.SSHMCPTransferRequest, upload bool) (any, error) {
	remote, err := validateMCPTransfer(request)
	if err != nil {
		return nil, err
	}
	host, err := getSSHMCPHost(svc.store, request.HostID)
	if err != nil {
		return nil, err
	}
	if !host.Enabled {
		return nil, sshError("SSH_HOST_DISABLED", "SSH Host disabled", nil)
	}
	method := http.MethodGet
	headers := map[string]string{"X-SSH-Path": remote}
	if upload {
		method = http.MethodPut
		headers["Content-Type"] = "application/octet-stream"
		headers["X-SSH-Overwrite"] = strconv.FormatBool(request.Overwrite)
		if request.SHA1 != "" {
			headers["X-SSH-SHA1"] = request.SHA1
		}
	}
	return map[string]any{
		"status": "ready", "method": method,
		"endpoint_path": SSHMCPEndpoint + "/files/" + strconv.FormatInt(request.HostID, 10),
		"headers":       headers,
		"instructions":  "No file has been transferred yet. Resolve endpoint_path against the same origin as the MCP URL and send Authorization: Bearer <your MCP token>. Stream raw file bytes with HTTP PUT for upload, or save the HTTP GET response to a local file for download. No file-size cap or Base64 conversion applies to this endpoint. The MCP server cannot read files from the client's local filesystem.",
	}, nil
}

func (svc *SSHHostService) UploadMCPStream(ctx context.Context, request model.SSHMCPTransferRequest, content io.ReadCloser, expectedSize int64) (*model.SSHMCPTransferResult, error) {
	defer content.Close()
	return svc.uploadMCPStream(ctx, request, func(context.Context) (io.ReadCloser, int64, error) {
		return content, expectedSize, nil
	})
}

func (svc *SSHHostService) UploadMCPFromURL(ctx context.Context, request model.SSHMCPTransferRequest, source string) (*model.SSHMCPTransferResult, error) {
	return svc.uploadMCPFromURL(ctx, request, source, newMCPSourceHTTPClient())
}

func validMCPSourceURL(value string) bool {
	parsed, err := url.Parse(value)
	return err == nil && (parsed.Scheme == "http" || parsed.Scheme == "https") && parsed.Hostname() != "" && parsed.User == nil && parsed.Fragment == ""
}

func newMCPSourceHTTPClient() *http.Client {
	dialer := &net.Dialer{}
	return newMCPSourceHTTPClientWithDial(net.DefaultResolver.LookupNetIP, dialer.DialContext)
}

func newMCPSourceHTTPClientWithDial(
	lookup func(context.Context, string, string) ([]netip.Addr, error),
	dial func(context.Context, string, string) (net.Conn, error),
) *http.Client {
	transport := directHTTPTransport()
	transport.DisableKeepAlives = true
	transport.DisableCompression = true
	transport.DialContext = func(ctx context.Context, network, address string) (net.Conn, error) {
		host, port, err := net.SplitHostPort(address)
		if err != nil {
			return nil, errors.New("invalid source address")
		}
		addresses, err := lookup(ctx, "ip", host)
		if err != nil {
			return nil, errors.New("source hostname resolution failed")
		}
		var lastErr error
		for _, candidate := range addresses {
			if isDisallowedMCPSourceAddress(candidate) {
				continue
			}
			connection, err := dial(ctx, network, net.JoinHostPort(candidate.String(), port))
			if err == nil {
				return connection, nil
			}
			lastErr = err
		}
		if lastErr != nil {
			return nil, lastErr
		}
		return nil, errMCPSourceAddressDenied
	}
	return &http.Client{Transport: transport, CheckRedirect: func(req *http.Request, via []*http.Request) error {
		if len(via) >= 10 || !validMCPSourceURL(req.URL.String()) {
			return errors.New("invalid source redirect")
		}
		return nil
	}}
}

func isDisallowedMCPSourceAddress(address netip.Addr) bool {
	address = address.Unmap()
	if !address.IsValid() || !address.IsGlobalUnicast() || address.IsPrivate() || address.IsLoopback() || address.IsLinkLocalUnicast() || address.IsUnspecified() || address.IsMulticast() {
		return true
	}
	return mcpSourceCGNATPrefix.Contains(address)
}

func (svc *SSHHostService) uploadMCPFromURL(ctx context.Context, request model.SSHMCPTransferRequest, source string, client *http.Client) (*model.SSHMCPTransferResult, error) {
	if !validMCPSourceURL(source) {
		return nil, sshError("SSH_MCP_INVALID", "Download must be from an HTTP(S) address and cannot contain user information or description", nil)
	}
	return svc.uploadMCPStream(ctx, request, func(ctx context.Context) (io.ReadCloser, int64, error) {
		req, err := http.NewRequestWithContext(ctx, http.MethodGet, source, nil)
		if err != nil {
			return nil, 0, sshError("SSH_MCP_SOURCE_FAILED", "Could not create file download request", nil)
		}
		response, err := client.Do(req)
		if err != nil {
			if errors.Is(err, errMCPSourceAddressDenied) {
				return nil, 0, sshError("SSH_MCP_INVALID", "Only public web IP addresses can be parsed for source_url", nil)
			}
			return nil, 0, sshError("SSH_MCP_SOURCE_FAILED", "Could not download source file", nil)
		}
		if response.StatusCode != http.StatusOK {
			_ = response.Body.Close()
			return nil, 0, sshError("SSH_MCP_SOURCE_FAILED", fmt.Sprintf("File Download returns HTTP %d", response.StatusCode), nil)
		}
		return response.Body, response.ContentLength, nil
	})
}

func (svc *SSHHostService) uploadMCPStream(ctx context.Context, request model.SSHMCPTransferRequest, openSource func(context.Context) (io.ReadCloser, int64, error)) (*model.SSHMCPTransferResult, error) {
	remote, err := validateMCPTransfer(request)
	if err != nil {
		return nil, err
	}
	if request.HostID == SSHMCPLocalHostID {
		return svc.uploadMCPLocal(ctx, request, remote, openSource)
	}
	result := &model.SSHMCPTransferResult{}
	var profile *model.SSHSFTPProfile
	reprobe := false
	err = svc.withMCPHost(ctx, request.HostID, SSHMCPTransferTimeout, "upload", func(ctx context.Context, client *ssh.Client) error {
		var packetSize, concurrency int
		var err error
		profile, packetSize, concurrency, err = svc.sftpUploadProfile(request.HostID)
		if err != nil {
			return err
		}
		files, err := sftp.NewClient(client, sftp.MaxPacketUnchecked(packetSize), sftp.MaxConcurrentRequestsPerFile(concurrency))
		if err != nil {
			reprobe = shouldReprobeSFTP(err)
			return sshError("SSH_MCP_SFTP_FAILED", "Could not start SFTP", err)
		}
		defer files.Close()
		info, err := files.Lstat(remote)
		if err != nil && !os.IsNotExist(err) {
			reprobe = shouldReprobeSFTP(err)
			return sshError("SSH_MCP_SFTP_FAILED", "Could not check remote file", err)
		}
		if info != nil && (!request.Overwrite || !info.Mode().IsRegular()) {
			return sshError("SSH_MCP_FILE_EXISTS", "Target already exists; only visible coverage of normal files is allowed", nil)
		}
		extension := "hardlink@openssh.com"
		if request.Overwrite {
			extension = "posix-rename@openssh.com"
		}
		if _, supported := files.HasExtension(extension); !supported {
			return sshError("SSH_MCP_SFTP_UNSUPPORTED", "Remote SFTP does not support secure file submission requirements"+extension, nil)
		}
		content, expectedSize, err := openSource(ctx)
		if err != nil {
			return err
		}
		defer content.Close()
		stopRead := context.AfterFunc(ctx, func() { _ = content.Close() })
		defer stopRead()
		suffix, err := randomHex(16)
		if err != nil {
			return err
		}
		temporary := path.Join(path.Dir(remote), ".ackwrap-mcp-"+suffix)
		file, err := files.OpenFile(temporary, os.O_WRONLY|os.O_CREATE|os.O_EXCL)
		if err != nil {
			reprobe = shouldReprobeSFTP(err)
			return sshError("SSH_MCP_SFTP_FAILED", "Cannot create remote temporary file", err)
		}
		committed := false
		defer func() {
			_ = file.Close()
			if !committed || !request.Overwrite {
				if err := files.Remove(temporary); err != nil {
					logging.Error("ssh_mcp.upload_cleanup", "Remote temporary file cleanup failed: host_id=%d", request.HostID)
				}
			}
		}()
		mode := os.FileMode(0o600)
		if info != nil {
			mode = info.Mode().Perm()
		}
		if err := file.Chmod(mode); err != nil {
			reprobe = shouldReprobeSFTP(err)
			return sshError("SSH_MCP_SFTP_FAILED", "Could not set remote file permissions", err)
		}
		hash := sha1.New()
		source := &sshMCPUploadSource{Reader: io.TeeReader(content, hash)}
		result.Bytes, err = file.ReadFromWithConcurrency(source, concurrency)
		writeErr := err
		err = errors.Join(err, source.err)
		closeErr := file.Close()
		if err != nil || closeErr != nil {
			reprobe = source.err == nil && ctx.Err() == nil && shouldReprobeSFTP(errors.Join(writeErr, closeErr))
			return sshError("SSH_MCP_TRANSFER_FAILED", "Stream upload aborted, original file not replaced", errors.Join(err, closeErr))
		}
		if expectedSize >= 0 && result.Bytes != expectedSize {
			return sshError("SSH_MCP_TRANSFER_INCOMPLETE", "Upload length does not match, original file is not replaced", nil)
		}
		result.SHA1 = hex.EncodeToString(hash.Sum(nil))
		if request.SHA1 != "" && !strings.EqualFold(request.SHA1, result.SHA1) {
			return sshError("SSH_MCP_CHECKSUM_MISMATCH", "SHA-1 verification failed, original file not replaced", nil)
		}
		if err := ctx.Err(); err != nil {
			return err
		}
		if request.Overwrite {
			err = files.PosixRename(temporary, remote)
		} else {
			err = files.Link(temporary, remote)
		}
		if err != nil {
			reprobe = shouldReprobeSFTP(err)
			return sshError("SSH_MCP_SFTP_FAILED", "Could not commit the remote file. The destination might already exist", err)
		}
		committed, result.Success = true, true
		logging.Info("ssh_mcp.upload", "Fluid upload complete: host_id=%d bytes=%d", request.HostID, result.Bytes)
		return nil
	})
	if reprobe && ctx.Err() == nil && profile != nil && profile.Status != "probing" {
		svc.scheduleSFTPProbe(request.HostID, profile.Generation)
	}
	return result, err
}

func (svc *SSHHostService) DownloadMCPStream(ctx context.Context, request model.SSHMCPFileRequest, consume func(context.Context, io.Reader, os.FileInfo) error) error {
	remote, err := normalizeMCPPath(request.HostID, request.Path, false)
	if err != nil {
		return err
	}
	if request.HostID == SSHMCPLocalHostID {
		return svc.downloadMCPLocal(ctx, request, remote, consume)
	}
	return svc.withMCPHost(ctx, request.HostID, SSHMCPTransferTimeout, "download", func(ctx context.Context, client *ssh.Client) error {
		files, err := sftp.NewClient(client)
		if err != nil {
			return sshError("SSH_MCP_SFTP_FAILED", "Could not start SFTP", err)
		}
		defer files.Close()
		file, err := files.Open(remote)
		if err != nil {
			return sshError("SSH_MCP_SFTP_FAILED", "Could not open remote file", err)
		}
		defer file.Close()
		info, err := file.Stat()
		if err != nil || !info.Mode().IsRegular() || info.Size() < 0 {
			return sshError("SSH_MCP_SFTP_FAILED", "Only regular files can be downloaded", err)
		}
		if err := consume(ctx, io.LimitReader(file, info.Size()), info); err != nil {
			return sshError("SSH_MCP_TRANSFER_FAILED", "Stream download aborted", err)
		}
		logging.Info("ssh_mcp.download", "Stream download complete: host_id=%d bytes=%d", request.HostID, info.Size())
		return nil
	})
}
