package mcpserver

import (
	"context"
	"encoding/json"
	"errors"
	"time"

	"github.com/modelcontextprotocol/go-sdk/mcp"

	"github.com/ackwrap/ackrun/internal/buildinfo"
	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/service"
)

type hostInput struct {
	HostID int64 `json:"host_id" jsonschema:"SSH host ID from ssh_list_servers"`
}

func NewSSHServer(svc *service.SSHHostService, uploads *service.SSHMCPService, desktopUpload bool) *mcp.Server {
	desktopUpload = desktopUpload && service.SSHMCPDesktopUploadSupported
	instructions := "Operate hosts returned by ssh_list_servers. When local access is enabled in the AckWrap MCP settings, the built-in host_id=-1 (connection_mode=local) is the machine RUNNING ACKWRAP, not the MCP caller. It executes commands and file operations directly as the AckWrap process account, without SSH credentials, host-key trust, SFTP or packet probing. Unix commands use /bin/sh; Windows commands use PowerShell. Local relative paths resolve from that service account's home; prefer absolute paths. This built-in target is configured only through MCP settings and cannot be added, updated or deleted using SSH host CRUD tools. Saved SSH hosts reuse existing credentials and connection paths. Unknown or changed SSH host keys must be confirmed by the user in Ackwrap."
	if desktopUpload {
		instructions += " For a file on a local drive of this same Windows machine, use ssh_upload_local with its absolute source_path after enabling local access."
	}
	instructions += " For other files on the MCP caller's machine, first call upload_file with the target host_id and destination path, then run curl/Bash, PowerShell or Python ON THE CALLER'S MACHINE to PUT the local file's raw binary stream to the returned upload_url using ALL returned headers. OpenWrt cannot open the caller's desktop paths. Upload file checksums use SHA-1: the optional sha1 argument and returned sha1 contain 40 hexadecimal characters. This is a scoped single-attempt URL: use its temporary Authorization header, not the MCP token. Never use ssh_exec to read a file on the caller's machine: ssh_exec runs on the selected target. Do not put large file contents in MCP arguments, Base64, JSON or multipart. ready means no bytes have been uploaded; report completion only after the upload returns success=true, bytes and sha1. Request a fresh URL after a failed PUT attempt or expiry. ssh_upload without content/source_url is an alias of upload_file. For a publicly hosted source, ssh_upload with source_url streams it through Ackwrap instead. For download, call ssh_download and use a local HTTP/file tool to save its HTTP GET response with the MCP bearer token."
	server := mcp.NewServer(&mcp.Implementation{Name: "ackwrap-ssh", Version: buildinfo.Version}, &mcp.ServerOptions{
		Instructions: instructions,
	})
	addTool(server, "ssh_list_servers", "List available hosts without passwords or private keys. When local access is enabled, host_id=-1 and connection_mode=local identify the device running Ackwrap. When address hiding is enabled, remote host addresses are redacted.", func(_ context.Context, _ struct{}) (any, error) {
		return svc.ListMCPHosts()
	})
	addTool(server, "ssh_list_credentials", "Lists the documented IDs and metadata that can be used for host configurations, without returning the supporting content.", func(_ context.Context, _ struct{}) (any, error) {
		return svc.ListCredentials()
	})
	addTool(server, "ssh_add_server", "Add host, credential_id references saved; set enabled = True.", func(_ context.Context, input model.SSHHostRequest) (any, error) {
		return svc.CreateHost(input)
	})
	addTool(server, "ssh_update_server", "Replace the host configuration. Read the existing fields with ssh_list_servers first. If the address is hidden, set keep_host_address=true and leave host empty to keep it. Other omitted fields revert to their defaults.", func(_ context.Context, input struct {
		HostID int64                `json:"host_id"`
		Config model.SSHHostRequest `json:"config"`
	}) (any, error) {
		return svc.UpdateHost(input.HostID, input.Config)
	})
	addTool(server, "ssh_delete_server", "Deletes the specified SSH host.", func(_ context.Context, input hostInput) (any, error) {
		err := svc.DeleteHost(input.HostID)
		return map[string]any{"success": err == nil}, err
	})
	addTool(server, "ssh_test_connection", "Test if the target is available; host_id=1 check the access switch, remote host test SSH connectivity, unknown Host Key needs confirmation on the Ackwrap page.", func(ctx context.Context, input hostInput) (any, error) {
		ctx, cancel := context.WithTimeout(ctx, 15*time.Second)
		defer cancel()
		return svc.TestMCPHost(ctx, input.HostID)
	})
	addTool(server, "ssh_exec", "The specified host executes the command, returns the stdout, stderr and exit codes; non-zero exit code means failure. timeout is connected, agent, SSH shakes, creates a common total time for the session and command execution, default 30 seconds, maximum 600 seconds; caller cancels or the earlier deadline still prevails.", func(ctx context.Context, input model.SSHMCPExecRequest) (any, error) {
		return svc.ExecuteMCP(ctx, input)
	})
	addTool(server, "ssh_exec_multi", "Execute the same command on a case-by-case basis at up to 10 hosts, without prejudice to the remaining hosts.timeout is the total time frame for each host to connect to the end of the command, default 30 seconds, maximum 600 seconds; the call is still subject to the caller's deadline.", func(ctx context.Context, input struct {
		HostIDs []int64 `json:"host_ids"`
		Command string  `json:"command"`
		Timeout int     `json:"timeout,omitempty" jsonschema:"Per-host total timeout in seconds, shared by connection, SSH handshake, session creation and command execution; default 30, maximum 600. The caller's earlier deadline still takes precedence across the entire multi-host call"`
	}) (any, error) {
		if len(input.HostIDs) == 0 || len(input.HostIDs) > 10 {
			return nil, errors.New("Must select 1 to 10 SSH hosts")
		}
		results := make([]any, 0, len(input.HostIDs))
		for _, id := range input.HostIDs {
			if err := ctx.Err(); err != nil {
				return results, err
			}
			result, err := svc.ExecuteMCP(ctx, model.SSHMCPExecRequest{HostID: id, Command: input.Command, Timeout: input.Timeout})
			item := map[string]any{"host_id": id, "result": result, "success": err == nil}
			if err != nil {
				item["error"] = toolError(err)
			}
			results = append(results, item)
		}
		return results, nil
	})
	for _, action := range []string{"read_file", "list_dir", "stat"} {
		descriptions := map[string]string{
			"read_file": "Read UTF-8 text on the selected target, max 1 MiB.",
			"list_dir":  "Lists the directory on the selected target, returns up to 1000 items, marked more times.",
			"stat":      "Read the file size, privileges and modification times on the selected target.",
		}
		addTool(server, "ssh_"+action, descriptions[action], func(ctx context.Context, input model.SSHMCPFileRequest) (any, error) {
			return svc.ReadMCPFile(ctx, input, action)
		})
	}
	addTool(server, "ssh_write_file", "Write UTF-8 text to the selected target, max. 1 MiB; overwrite = True.", func(ctx context.Context, input model.SSHMCPWriteRequest) (any, error) {
		err := svc.WriteMCPFile(ctx, input, false)
		return map[string]any{"success": err == nil}, err
	})
	addTool(server, "upload_file", sshUploadFileDescription, func(ctx context.Context, input model.SSHMCPTransferRequest) (any, error) {
		return prepareSSHUpload(ctx, uploads, input)
	})
	addTool(server, "ssh_upload", sshUploadFileDescription+"The same as upload_file when you leave contact/source_url. There are already public files available, source_url, backed by Ackwrap to write to SSH hosts, and private sources will be rejected.content is only small files that fit old clients. Base64, coded up to 1 miB, big files are banned.", func(ctx context.Context, input model.SSHMCPUploadRequest) (any, error) {
		if input.Content == nil && input.SourceURL == "" {
			return prepareSSHUpload(ctx, uploads, input.SSHMCPTransferRequest)
		}
		return svc.UploadMCP(ctx, input)
	})
	if desktopUpload {
		addTool(server, "ssh_upload_local", "Upload normal file stream from the local Windows disk to the selected target. source_path is the absolute path on the computer that runs Ackwrap, which is the destination path on the selected target. This machine needs MCP access; web-sharing or other device files should be enabled. return to access, bytes and SHA-1.", func(ctx context.Context, input model.SSHMCPDesktopUploadRequest) (any, error) {
			return svc.UploadMCPFromDesktop(ctx, input)
		})
	}
	addTool(server, "ssh_download", "Returns the large file stream HTTP GET address, no total size limit; the client needs to save the response to local.ready does not mean downloaded. Only small files can be used inline=true back to Base64 (maximum 1 MiB).", func(ctx context.Context, input model.SSHMCPDownloadRequest) (any, error) {
		if input.Inline {
			return svc.ReadMCPFile(ctx, model.SSHMCPFileRequest{HostID: input.HostID, Path: input.Path}, "download")
		}
		return svc.PrepareMCPTransfer(model.SSHMCPTransferRequest{HostID: input.HostID, Path: input.Path}, false)
	})
	return server
}

func addTool[Input any](server *mcp.Server, name, description string, call func(context.Context, Input) (any, error)) {
	mcp.AddTool(server, &mcp.Tool{Name: name, Description: description}, func(ctx context.Context, _ *mcp.CallToolRequest, input Input) (*mcp.CallToolResult, any, error) {
		value, err := call(ctx, input)
		payload := map[string]any{"data": value}
		if err != nil {
			payload["error"] = toolError(err)
			logging.Error("ssh_mcp.tool", "MCP tool call failed: tool=%s", name)
		} else {
			logging.Info("ssh_mcp.tool", "MCP tool call complete: tool=%s", name)
		}
		text, marshalErr := json.Marshal(payload)
		if marshalErr != nil {
			return nil, nil, errors.New("Unable to encode MCP tool result")
		}
		return &mcp.CallToolResult{IsError: err != nil, Content: []mcp.Content{&mcp.TextContent{Text: string(text)}}}, payload, nil
	})
}

func toolError(err error) string {
	var sshErr *service.SSHServiceError
	if errors.As(err, &sshErr) {
		return sshErr.Code + ": " + sshErr.Message
	}
	if errors.Is(err, context.Canceled) || errors.Is(err, context.DeadlineExceeded) {
		return "MCP operation cancelled or timed out"
	}
	return "MCP operation failed, check parameters and Ackwrap service state"
}
