# Application MCP

Ackwrap exposes a built-in **Streamable HTTP** MCP endpoint for application control. It runs inside the existing backend process; no separate MCP server is needed.

## Enable

Open **Settings > MCP** in the web console to enable application control and generate a dedicated token. The endpoint is `/mcp` on the backend's existing port.

```json
{
  "mcpServers": {
    "ackrun": {
      "url": "http://127.0.0.1:8080/mcp",
      "headers": { "Authorization": "Bearer <MCP_TOKEN>" }
    }
  }
}
```

Use the actual listener port, or the server's LAN IP when connecting from another device. The settings page copies the current address and a client configuration. A newly generated token is shown once; only its hash is stored.

## Security model

- The service is disabled by default and requires its own bearer token on every request.
- It accepts direct local and LAN IP connections only. Public or domain `Host` headers, cross-origin requests, and forwarded requests are rejected.
- The management API token, browser cookies, and the SSH MCP token do not authenticate this endpoint.
- HTTP provides no transport encryption. Use a trusted LAN or a local connection.
- This token grants read and write access to application management, including core control and updates.
- Disabling or rotating the token rejects subsequent requests; an operation already running may finish.

## Tools

Tools prefixed `ackrun_` cover:

- runtime and core control
- subscriptions
- node imports and management
- region groups and node entries
- route rules and their strategies
- rule subscriptions and Geo assets
- DNS
- configuration generation, apply, and backup
- logs and settings

Rule, strategy, DNS and node changes are validated and applied automatically. Changes to fixed device exits, device rule priority, direct allowlists or protection scope require confirmation in the management panel. Omit `device_protection_enabled` when updating general settings. The traffic exclusion tool cannot approve protected interface changes. A stopped core stays stopped and uses the approved configuration on its next start. Creating a proxy rule requires its strategy in the same call.

Subscription synchronization and software installation return a started state; query the relevant status tool for the final outcome. Ordinary results omit raw node payloads and credential fields. Explicit share tools return complete credential-bearing links.

SSH commands and file transfers use the separate [SSH MCP](SshMcp.md) endpoint.
