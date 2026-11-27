<p align="center">
  <img src="./frontend/public/favicon.png" width="112" alt="Ackwrap logo">
</p>

<h1 align="center">Ackwrap</h1>

<p align="center">
  <strong>A local-first control plane for sing-box.</strong><br>
  Turn subscriptions, nodes, policies, DNS, and routes into a validated runtime configuration.
</p>

<p align="center">
  <a href="https://github.com/ackwrap/ackrun/releases/latest"><img alt="Latest release" src="https://img.shields.io/github/v/release/ackwrap/ackrun?display_name=tag&style=for-the-badge&label=Release&color=2563eb"></a>
  <a href="./LICENSE"><img alt="MIT License" src="https://img.shields.io/github/license/ackwrap/ackrun?style=for-the-badge&color=0f766e"></a>
  <img alt="OpenWrt x86_64" src="https://img.shields.io/badge/OpenWrt-x86__64-00B5E2?style=for-the-badge&logo=openwrt&logoColor=white">
  <img alt="Go and Vue" src="https://img.shields.io/badge/Go%20%2B%20Vue-Local--first-334155?style=for-the-badge">
</p>

<p align="center">
  <a href="#download">Download</a> &middot;
  <a href="#features">Features</a> &middot;
  <a href="#how-it-works">How it works</a> &middot;
  <a href="#development">Development</a> &middot;
  <a href="./README.zh-CN.md">简体中文</a>
</p>

<p align="center">
  <a href="./image/preview.png"><img src="./image/preview.png" width="100%" alt="Ackwrap control panel preview"></a>
</p>

<p align="center"><sub>Core control, policy modes, health checks, traffic, and maintenance in one dashboard.</sub></p>

## Why Ackwrap

sing-box is powerful, but a production-sized JSON configuration is not pleasant to operate by hand. Ackwrap puts the full configuration lifecycle behind one focused web console:

| | |
|---|---|
| **One node pipeline** | Parse remote subscriptions and local imports, apply filters, preserve node identity, and manage availability in one place. |
| **Policy without JSON wrestling** | Build selector, URLTest, and fallback strategies from dynamic node groups and route rules. |
| **Safer configuration changes** | Validate candidates with the embedded core. Save a candidate and explicitly reload it before changing the running configuration. |
| **Runtime visibility** | Inspect core state, logs, connections, traffic, synchronization progress, and failures from the browser. |
| **OpenWrt-native packaging** | A single IPK includes the service, procd integration, LuCI entry, and iStoreOS metadata. |
| **Local by design** | SQLite and cache files stay on your device. No cloud account or external database is required. |

## Features

- **Subscriptions**: remote sources, local/manual imports, scheduled synchronization, custom User-Agent, and sync failure reporting.
- **Nodes**: Clash YAML, sing-box JSON, base64 URI lists, plain URI lists, filters, stable UIDs, flags, latency checks, batch rename, and enable/prefer controls.
- **Groups and strategies**: dynamic subscription/protocol filters, manual membership, selector, URLTest, fallback, and strategy health checks.
- **Routing**: manual rules, rule subscriptions, GeoIP/GeoSite assets, Clash rule-provider conversion, priority ordering, and generated previews.
- **DNS and TUN**: DNS servers, real-IP rules, FakeIP, leak protection, inbound modes, and traffic bypass rules.
- **Configuration**: modular preview, complete JSON preview, validation, backup, restore, apply, reload, and process/direct-loop protection.
- **Operations**: core lifecycle control, WebSocket events, logs, connections, traffic, diagnostics, and update checks.
- **Embedded runtime**: [pinned upstream sing-box and Ackwrap patches](core/README.md), including Ackwrap-specific VLESS encryption support.

## Ackrun MCP

Open **Settings > MCP** to enable application control and generate a dedicated token. The built-in Streamable HTTP endpoint is `/mcp` on the existing backend port; no separate process is needed.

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

Use the actual listener port (8081 for the local test backend), or the server's LAN IP when connecting from another device. The settings page copies the current address and a client configuration. A newly generated token is shown once; only its hash is stored. This token grants read and write access to application management, including core control and updates. The service is disabled by default, requires its own bearer token on every request, and accepts direct local/LAN IP connections only. Public/domain Host headers, cross-origin and forwarded requests are rejected. Use a trusted LAN or local connection; this endpoint does not add transport encryption. The management API token, browser cookies and SSH MCP token do not authenticate it.

Tools prefixed `ackrun_` cover runtime and core control, subscriptions, node imports and management, region groups, node entries, route rules and their strategies, rule subscriptions and Geo assets, DNS, configuration generation/apply/backup, logs and settings. They reuse existing API validation and runtime behavior. Rule and strategy changes remain database drafts until explicit generation; creating a proxy rule requires its strategy in the same call. Subscription synchronization and software installation return a started state; query the relevant status tool for the final outcome. Ordinary results omit raw node payloads and credential fields. Explicit share tools return complete credential-bearing links. Disabling or rotating the token rejects subsequent requests; an operation already running may finish.

SSH commands and file transfers continue to use the separately configured `/mcp/ssh` service below.

## SSH MCP over HTTP

Open **SSH Hosts > MCP Configuration** to enable the built-in MCP service and generate a dedicated token. No separate ssh-mcp2 process is required. The endpoint is `/mcp/ssh` on Ackwrap's existing HTTP port. A client configuration looks like:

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

The service is disabled by default. Each request requires the dedicated MCP bearer token, including requests from localhost. The management API token and browser cookies cannot authenticate MCP requests. Direct peers must use loopback, private IPv4/IPv6, or link-local addresses; public peers, public/domain Host headers, foreign Origins, query parameters and forwarded requests are rejected. Use the LAN IP directly. HTTP provides no transport encryption, so use this endpoint only on a trusted LAN; do not forward it through a public proxy or router port mapping.

Available tools: `ssh_list_servers`, `ssh_list_credentials` (metadata only), `ssh_add_server`, `ssh_update_server`, `ssh_delete_server`, `ssh_test_connection`, `ssh_exec`, `ssh_exec_multi`, `ssh_read_file`, `ssh_write_file`, `upload_file`, `ssh_upload`, `ssh_download`, `ssh_list_dir`, and `ssh_stat`. Direct Windows loopback clients also see `ssh_upload_local`. Hosts are addressed by `host_id`, and host creation references an existing `credential_id`. Host updates take a complete `config` object. Jump chains from ssh-mcp2 are not imported; Ackwrap's saved direct or node-exposure connection paths and Host Key verification remain authoritative. Confirm unknown or changed Host Keys in the host page.

Command timeout defaults to 30 seconds (maximum 600), with stdout and stderr each capped at 1 MiB and truncation reported. Batch execution accepts up to 10 hosts. Directory results return at most 1000 entries and indicate truncation. Operation logs record tool names, host IDs and results without command text, file content or credentials.

Large files stream between HTTP and SFTP with no total file-size cap, a bounded copy buffer, and no intermediate file on Ackwrap. Transfers have a one-hour timeout and share SSH session limits; disk space and client timeouts still apply. The 2 MiB MCP JSON request limit applies to control messages only. UTF-8 `ssh_read_file` / `ssh_write_file` and legacy inline Base64 remain limited to 1 MiB.

- **Same Windows desktop:** Connect directly over loopback and enable local MCP access. Call `ssh_upload_local` with `host_id`, the destination `path`, and a regular file's absolute `source_path` on the Windows machine running Ackwrap. The Ackwrap process opens the file using its own permissions and streams it to the destination. Paths on network shares, mapped network drives, or other devices use the upload ticket workflow.
- **OpenWrt or another device:** Call `upload_file` with `host_id` and the destination `path`, then send a raw binary `PUT` from the machine that holds the file, using the returned `upload_url` and all returned headers. `status: ready` only means the ticket was issued. OpenWrt cannot open the desktop path; `host_id: -1`, when enabled, refers to the machine running Ackwrap (the router in this case).
- `ssh_upload` with `host_id`, destination `path`, and `source_url` streams a public HTTP(S) source to the target. Loopback, private, link-local, carrier-grade NAT, unspecified, and multicast destinations are rejected after DNS resolution and on every redirect. The MCP token is never forwarded to that source. Without `source_url` or legacy `content`, `ssh_upload` is an alias for `upload_file`.
- `ssh_download` returns the corresponding HTTP GET descriptor. Save that response with a local HTTP/file tool. `inline: true` retains the small-file Base64 response; upload's legacy `content` accepts small Base64 files only.

An upload ticket uses its own temporary `Authorization` header. Begin within 15 minutes and request a new ticket after any failed attempt or expiry. Uploads accept `overwrite: true` and optional `sha1` (40 hexadecimal characters) in the MCP call. Send raw bytes, not JSON or multipart form data; chunked uploads without Content-Length are supported. Downloads use the returned endpoint and path header with the MCP bearer token. For example:

```sh
curl --fail-with-body -H "Authorization: $UPLOAD_AUTHORIZATION" -H "Content-Type: application/octet-stream" --upload-file ./package.ipk "$UPLOAD_URL"
curl --fail -H "Authorization: Bearer $MCP_TOKEN" -H "X-SSH-Path: /tmp/package.ipk" --output ./package.ipk http://192.168.1.1:8080/mcp/ssh/files/1
```

Uploads write a temporary file, verify the received length when provided and optional SHA-1, then publish it. Failure before publication preserves the destination. On SFTP, replacement requires `overwrite: true` and `posix-rename@openssh.com`; creating without overwrite requires `hardlink@openssh.com` to avoid overwriting a concurrently created file. Unsupported SFTP servers fail before file data is read. Temporary files are removed on failure when the SSH connection remains available; a broken connection may leave a hidden `.ackwrap-mcp-*` file in the destination directory. Upload completion returns `success: true`, `bytes`, and `sha1`; interrupted downloads fail with an incomplete HTTP body.

## How It Works

```mermaid
flowchart LR
    A[Remote subscriptions<br/>Local imports] --> B[Parsers and filters]
    B --> C[(SQLite node pool)]
    C --> D[Node groups]
    D --> E[Strategy groups]
    E --> F[Routes, DNS, and TUN]
    F --> G[Config generator]
    G --> H{Embedded core validation}
    H -->|pass| I[Active config]
    H -->|fail| J[Keep previous config]
    I --> K[Custom sing-box runtime]
```

Ackwrap keeps the browser thin and the backend authoritative. Parsing, filtering, synchronization, persistence, config generation, validation, and runtime control all happen in the Go service. REST triggers actions; WebSocket events report progress and final state.

## Download

Download the latest build from [GitHub Releases](https://github.com/ackwrap/ackrun/releases/latest).

| Artifact | Target | Filename |
|---|---|---|
| Combined IPK | OpenWrt x86_64 | `ackwrap_VERSION-1_x86_64.ipk` |
| Standalone binary | OpenWrt amd64 | `ackwrap-openwrt-amd64` |
| Combined IPK | OpenWrt ARM64 | `ackwrap_VERSION-1_aarch64_generic.ipk` |
| Standalone binary | OpenWrt arm64 | `ackwrap-openwrt-arm64` |

### OpenWrt Quick Install

```bash
scp ackwrap_VERSION-1_x86_64.ipk root@ROUTER_IP:/tmp/ackwrap.ipk
ssh root@ROUTER_IP 'opkg install /tmp/ackwrap.ipk'
```

After installation, open **LuCI > Services > Ackwrap** and use the launch button to establish an authenticated Ackwrap session.

Use the `x86_64` IPK for amd64 routers and `aarch64_generic` for arm64 routers.

## Architecture

```text
Browser
  Vue 3 + TypeScript + Vite
              |
       REST + WebSocket
              |
Go service (Gin)
  handlers -> services -> stores -> SQLite
                  |
          config generator
                  |
          library validation
                  |
   in-process patched sing-box
```

| Layer | Technology |
|---|---|
| Backend | Go, Gin, modernc SQLite, Gorilla WebSocket, robfig/cron |
| Frontend | Vue 3, TypeScript, Vite, Vue Router, Tailwind CSS 4, DaisyUI |
| Runtime | sing-box-compatible JSON with an Ackwrap-maintained custom core |
| Storage | Local SQLite database plus filesystem caches |
| OpenWrt | procd, UCI, LuCI, and iStoreOS app metadata |

## Development

### Validate

Builds require Go 1.26.3+, Python 3.10+, and the initialized `sing-box` and `acktier` submodules.
See the [embedded-core migration and acceptance plan](backend/EMBEDDED-CORE.md).

```bash
# From the repository root
git submodule update --init -- sing-box acktier
npm --prefix frontend ci
npm --prefix frontend run build
python backend/scripts/embedded-core.py build ./...
python backend/scripts/embedded-core.py test ./...
python backend/scripts/embedded-core.py vet ./...
```

### Run Locally

```bash
# Terminal 1 (repository root)
ACKWRAP_LISTEN_ADDR=127.0.0.1:8080 python backend/scripts/embedded-core.py run ./cmd/server

# Terminal 2
cd frontend
npm run dev
```

The frontend development server runs on `http://127.0.0.1:5173` and proxies API requests to the backend on port `8080`.

### AckTier Center Management

Enable API delegation for your controller in the AckTier center console. Set the following environment variables on the machine running Ackrun and restart it.

| Variable | Value |
| --- | --- |
| `ACKWRAP_ACKTIER_CENTER_URL` | URL of the AckTier management listener. Use HTTPS for a remote center. |
| `ACKWRAP_ACKTIER_CONTROLLER_DIR` | Directory containing `controller-signer.json` and `controller-trust.json` from `acktier owner controller-init`. |
| `ACKWRAP_ACKTIER_CENTER_TLS_CA` | Optional PEM CA file for a center that uses a private CA. |

Open **异地组网 → 中心管理** to view devices and join requests and manage enrollment codes after the center accepts the controller credentials. Update the AckTier center to the revision pinned by this repository for **ACL 与策略** and publication previews. The policy page edits center drafts, adds verified join requests, and shows the center's validation and compiled rules.

Export `policy.json` from a valid draft and sign it on the owner's device. Upload the resulting `authorization.json` under **签名发布** to verify the signature, review the changes, and publish. The owner's signing key stays on the owner's device.

### Build Release Artifacts

OpenWrt is the release target. See the [OpenWrt build prerequisites](openwrt/README.md#build-locally).

```bash
# OpenWrt x86_64 binary and IPK (default)
python build.py

# OpenWrt aarch64_generic binary and IPK
python build.py --arch arm64
```

The frontend is embedded into the Go binary. OpenWrt source templates live under `openwrt/`, and generated artifacts are written to `dist/`.

## Project Layout

```text
backend/          Go API, business services, persistence, parsers, and embedded UI
frontend/         Vue web console
openwrt/          UCI, procd, LuCI, iStoreOS, and package control files
core/             Ackwrap's ordered patches
sing-box/         Official sing-box source submodule
```

<details>
<summary><strong>Upstream projects and references</strong></summary>

- [SagerNet/sing-box](https://github.com/SagerNet/sing-box) - runtime and configuration model
- [MetaCubeX/mihomo](https://github.com/MetaCubeX/mihomo) - protocol behavior and Clash compatibility reference
- [MetaCubeX/metacubexd](https://github.com/MetaCubeX/metacubexd) - dashboard interaction reference
- [SagerNet/sing-geoip](https://github.com/SagerNet/sing-geoip) and [sing-geosite](https://github.com/SagerNet/sing-geosite) - Geo databases
- [XTLS/Xray-core](https://github.com/XTLS/Xray-core) - VLESS and Reality ecosystem reference

</details>

## Interface Preview

<table>
  <tr>
    <td width="50%" align="center">
      <a href="./image/ip.png"><img src="./image/ip.png" width="100%" alt="IP intelligence and connectivity checks"></a><br>
      <sub>IP intelligence and connectivity checks</sub>
    </td>
    <td width="50%" align="center">
      <a href="./image/rules.png"><img src="./image/rules.png" width="100%" alt="Routing rules and rule subscriptions"></a><br>
      <sub>Routing rules and rule subscriptions</sub>
    </td>
  </tr>
  <tr>
    <td colspan="2" align="center">
      <a href="./image/traceroute.png"><img src="./image/traceroute.png" width="100%" alt="Visual route tracing"></a><br>
      <sub>Visual route tracing</sub>
    </td>
  </tr>
</table>

## License

Ackwrap's own code is under the [MIT License](./LICENSE). Third-party code and assets retain their licenses. Builds that link sing-box are subject to its GPLv3 distribution requirements; see the [embedded-core notes](backend/EMBEDDED-CORE.md) before distributing them.
