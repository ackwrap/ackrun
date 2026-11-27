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
	addTool(server, "ssh_list_servers", "列出可操作的主机，不返回密码或私钥；启用本机访问后包含内置 host_id=-1、connection_mode=local 的本机目标，指 AckWrap 服务所在设备。启用地址隐藏时远程主机只返回脱敏地址。", func(_ context.Context, _ struct{}) (any, error) {
		return svc.ListMCPHosts()
	})
	addTool(server, "ssh_list_credentials", "列出可用于主机配置的凭据 ID 和元数据，不返回凭据内容。", func(_ context.Context, _ struct{}) (any, error) {
		return svc.ListCredentials()
	})
	addTool(server, "ssh_add_server", "添加主机，credential_id 引用已保存凭据；需要启用时设置 enabled=true。", func(_ context.Context, input model.SSHHostRequest) (any, error) {
		return svc.CreateHost(input)
	})
	addTool(server, "ssh_update_server", "完整更新主机配置，先从 ssh_list_servers 获取现有字段；地址已隐藏时设置 keep_host_address=true 并留空 host，保留原地址。其余省略字段会恢复默认值。", func(_ context.Context, input struct {
		HostID int64                `json:"host_id"`
		Config model.SSHHostRequest `json:"config"`
	}) (any, error) {
		return svc.UpdateHost(input.HostID, input.Config)
	})
	addTool(server, "ssh_delete_server", "删除指定 SSH 主机。", func(_ context.Context, input hostInput) (any, error) {
		err := svc.DeleteHost(input.HostID)
		return map[string]any{"success": err == nil}, err
	})
	addTool(server, "ssh_test_connection", "测试目标是否可用；本机 host_id=-1 检查本机访问开关，远程主机测试 SSH 连通性，未知 Host Key 需要在 Ackwrap 页面确认。", func(ctx context.Context, input hostInput) (any, error) {
		ctx, cancel := context.WithTimeout(ctx, 15*time.Second)
		defer cancel()
		return svc.TestMCPHost(ctx, input.HostID)
	})
	addTool(server, "ssh_exec", "在指定主机执行命令，返回 stdout、stderr 和退出码；非零退出码表示失败。timeout 是连接、代理、SSH 握手、创建会话及命令执行共用的总时限，默认 30 秒，最大 600 秒；调用方取消或更早的截止时间仍优先。", func(ctx context.Context, input model.SSHMCPExecRequest) (any, error) {
		return svc.ExecuteMCP(ctx, input)
	})
	addTool(server, "ssh_exec_multi", "逐个在最多 10 台主机执行相同命令，单台失败不影响其余主机。timeout 为每台主机连接至命令结束的总时限，默认 30 秒，最大 600 秒；整次调用仍受调用方截止时间约束。", func(ctx context.Context, input struct {
		HostIDs []int64 `json:"host_ids"`
		Command string  `json:"command"`
		Timeout int     `json:"timeout,omitempty" jsonschema:"Per-host total timeout in seconds, shared by connection, SSH handshake, session creation and command execution; default 30, maximum 600. The caller's earlier deadline still takes precedence across the entire multi-host call"`
	}) (any, error) {
		if len(input.HostIDs) == 0 || len(input.HostIDs) > 10 {
			return nil, errors.New("必须选择 1 到 10 台 SSH 主机")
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
			"read_file": "读取所选目标上的 UTF-8 文本，最大 1 MiB。",
			"list_dir":  "列出所选目标上的目录，最多返回 1000 项，更多时标记 truncated。",
			"stat":      "读取所选目标上的文件大小、权限和修改时间。",
		}
		addTool(server, "ssh_"+action, descriptions[action], func(ctx context.Context, input model.SSHMCPFileRequest) (any, error) {
			return svc.ReadMCPFile(ctx, input, action)
		})
	}
	addTool(server, "ssh_write_file", "在所选目标上写入 UTF-8 文本，最大 1 MiB；覆盖已有文件需要 overwrite=true。", func(ctx context.Context, input model.SSHMCPWriteRequest) (any, error) {
		err := svc.WriteMCPFile(ctx, input, false)
		return map[string]any{"success": err == nil}, err
	})
	addTool(server, "upload_file", sshUploadFileDescription, func(ctx context.Context, input model.SSHMCPTransferRequest) (any, error) {
		return prepareSSHUpload(ctx, uploads, input)
	})
	addTool(server, "ssh_upload", sshUploadFileDescription+" 不传 content/source_url 时与 upload_file 相同。已有公网文件可传 source_url，由 Ackwrap 拉取后流式写入 SSH 主机，私网来源会被拒绝。content 仅为兼容旧客户端的小文件 Base64，解码后最多 1 MiB，大文件禁止使用。", func(ctx context.Context, input model.SSHMCPUploadRequest) (any, error) {
		if input.Content == nil && input.SourceURL == "" {
			return prepareSSHUpload(ctx, uploads, input.SSHMCPTransferRequest)
		}
		return svc.UploadMCP(ctx, input)
	})
	if desktopUpload {
		addTool(server, "ssh_upload_local", "把同机 Windows 本地磁盘上的普通文件流式上传到所选目标。source_path 是运行 Ackwrap 的电脑上的绝对路径，path 是所选目标上的目的路径。需要启用本机 MCP 访问；网络共享或其他设备上的文件请用 upload_file。返回 success、bytes 和 SHA-1。", func(ctx context.Context, input model.SSHMCPDesktopUploadRequest) (any, error) {
			return svc.UploadMCPFromDesktop(ctx, input)
		})
	}
	addTool(server, "ssh_download", "返回大文件流式 HTTP GET 地址，无总大小限制；客户端需使用同一个 MCP Bearer Token 将响应保存到本地。ready 不表示已下载。仅小文件可用 inline=true 返回 Base64（最大 1 MiB）。", func(ctx context.Context, input model.SSHMCPDownloadRequest) (any, error) {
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
			logging.Error("ssh_mcp.tool", "MCP 工具调用失败: tool=%s", name)
		} else {
			logging.Info("ssh_mcp.tool", "MCP 工具调用完成: tool=%s", name)
		}
		text, marshalErr := json.Marshal(payload)
		if marshalErr != nil {
			return nil, nil, errors.New("无法编码 MCP 工具结果")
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
		return "MCP 操作已取消或超时"
	}
	return "MCP 操作失败，请检查参数和 Ackwrap 服务状态"
}
