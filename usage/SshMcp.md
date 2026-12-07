# SSH MCP over HTTP

Ackwrap includes a built-in SSH MCP service. It runs on the existing HTTP port; a separate `ssh-mcp2` process is not required.

## Enable

Open **SSH Hosts > MCP Configuration** to enable the service and generate a dedicated token. The endpoint is `/mcp/ssh` on Ackwrap's existing HTTP port.

```json
{
  "mcpServers": {
    "ackwrap-ssh": {
      "url": "http://192.168.1.1:8080/mcp/ssh",
      "headers": { "Authorization": "Bearer <MCP_TOKEN>" }
    }
  }
}
```

Replace the example address with Ackwrap's LAN IP. The page can copy the complete configuration when a token is generated; later visits show a template. Only a token hash is stored. Token rotation rejects the previous token on subsequent requests, and disabling MCP rejects new requests. Already running operations may finish within their timeout.

The service is disabled by default. Each request requires the dedicated MCP bearer token, including requests from localhost. The management API token and browser cookies cannot authenticate MCP requests.

Direct peers must use loopback, private IPv4/IPv6, or link-local addresses. Public peers, public or domain `Host` headers, foreign origins, query parameters, and forwarded requests are rejected. Use the LAN IP directly.

HTTP provides no transport encryption. Use this endpoint only on a trusted LAN; do not forward it through a public proxy or router port mapping.

## Tools

`ssh_list_servers`, `ssh_list_credentials` (metadata only), `ssh_add_server`, `ssh_update_server`, `ssh_delete_server`, `ssh_test_connection`, `ssh_exec`, `ssh_exec_multi`, `ssh_read_file`, `ssh_write_file`, `upload_file`, `ssh_upload`, `ssh_download`, `ssh_list_dir`, and `ssh_stat`.

Direct Windows loopback clients also see `ssh_upload_local`.

Hosts are addressed by `host_id`, and host creation references an existing `credential_id`. Host updates take a complete `config` object. Jump chains from ssh-mcp2 are not imported; Ackwrap's saved direct or node-exposure connection paths and Host Key verification remain authoritative. Confirm unknown or changed Host Keys in the host page.

Command timeout defaults to 30 seconds (maximum 600), with stdout and stderr each capped at 1 MiB and truncation reported. Batch execution accepts up to 10 hosts. Directory results return at most 1000 entries and indicate truncation. Operation logs record tool names, host IDs, and results without command text, file content, or credentials.

SSH MCP accepts up to 32 active HTTP requests, including file streams. Commands and transfers share the SSH session pool with interactive terminals: MCP can use up to 8 slots in total and 4 per host, including the built-in local target. New interactive terminals still require fewer than 4 total and 2 per-host slots in use.

## File transfers

Large files stream between HTTP and SFTP with no total file-size cap, a bounded copy buffer, and no intermediate file on Ackwrap. Transfers have a one-hour timeout and share SSH session limits; disk space and client timeouts still apply.

The 2 MiB MCP JSON request limit applies to control messages only. UTF-8 `ssh_read_file` / `ssh_write_file` and legacy inline Base64 remain limited to 1 MiB.

- **Same Windows desktop:** Connect directly over loopback and enable local MCP access. Call `ssh_upload_local` with `host_id`, the destination `path`, and a regular file's absolute `source_path` on the Windows machine running Ackwrap. The Ackwrap process opens the file using its own permissions and streams it to the destination. Paths on network shares, mapped network drives, or other devices use the upload ticket workflow.
- **OpenWrt or another device:** Call `upload_file` with `host_id` and the destination `path`, then send a raw binary `PUT` from the machine that holds the file, using the returned `upload_url` and all returned headers. `status: ready` only means the ticket was issued. OpenWrt cannot open the desktop path; `host_id: -1`, when enabled, refers to the machine running Ackwrap (the router in this case).
- `ssh_upload` with `host_id`, destination `path`, and `source_url` streams a public HTTP(S) source to the target. Loopback, private, link-local, carrier-grade NAT, unspecified, and multicast destinations are rejected after DNS resolution and on every redirect. The MCP token is never forwarded to that source. Without `source_url` or legacy `content`, `ssh_upload` is an alias for `upload_file`.
- `ssh_download` returns the corresponding HTTP GET descriptor. Save that response with a local HTTP/file tool. `inline: true` retains the small-file Base64 response; upload's legacy `content` accepts small Base64 files only.

An upload ticket uses its own temporary `Authorization` header. Begin within 15 minutes and request a new ticket after any failed attempt or expiry. Uploads accept `overwrite: true` and optional `sha1` (40 hexadecimal characters) in the MCP call. Send raw bytes, not JSON or multipart form data; chunked uploads without `Content-Length` are supported. Downloads use the returned endpoint and path header with the MCP bearer token.

```sh
curl --fail-with-body -H "Authorization: $UPLOAD_AUTHORIZATION" -H "Content-Type: application/octet-stream" --upload-file ./package.ipk "$UPLOAD_URL"
curl --fail -H "Authorization: Bearer $MCP_TOKEN" -H "X-SSH-Path: /tmp/package.ipk" --output ./package.ipk http://192.168.1.1:8080/mcp/ssh/files/1
```

Uploads write a temporary file, verify the received length when provided and optional SHA-1, then publish it. Failure before publication preserves the destination. On SFTP, replacement requires `overwrite: true` and `posix-rename@openssh.com`; creating without overwrite requires `hardlink@openssh.com` to avoid overwriting a concurrently created file. Unsupported SFTP servers fail before file data is read. Temporary files are removed on failure when the SSH connection remains available; a broken connection may leave a hidden `.ackwrap-mcp-*` file in the destination directory. Upload completion returns `success: true`, `bytes`, and `sha1`; interrupted downloads fail with an incomplete HTTP body.
