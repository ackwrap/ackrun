<p align="center">
  <strong>English</strong> &middot; <a href="./README.zh-CN.md">简体中文</a>
</p>

<h1 align="center">Ackwrap</h1>

<p align="center">
  <strong>A local-first control plane for sing-box.</strong><br>
  One console for subscriptions, nodes, policies, DNS, routes, and the running core — on OpenWrt, Windows, Linux, and macOS.
</p>

<p align="center">
  <a href="https://github.com/ackwrap/ackrun/releases/latest"><img alt="Latest release" src="https://img.shields.io/github/v/release/ackwrap/ackrun?display_name=tag&style=flat-square&label=Release&color=2563eb"></a>
  <a href="./LICENSE"><img alt="MIT License" src="https://img.shields.io/github/license/ackwrap/ackrun?style=flat-square&color=0f766e"></a>
  <img alt="Stars" src="https://img.shields.io/github/stars/ackwrap/ackrun?style=flat-square&color=f59e0b">
  <img alt="Downloads" src="https://img.shields.io/github/downloads/ackwrap/ackrun/total?style=flat-square&color=10b981">
  <img alt="Go and Vue" src="https://img.shields.io/badge/Go%20%2B%20Vue-Local--first-334155?style=flat-square">
</p>

<p align="center">
  <img alt="OpenWrt" src="https://img.shields.io/badge/OpenWrt-00B5E2?style=flat-square&logo=openwrt&logoColor=white">
  <img alt="Windows" src="https://img.shields.io/badge/Windows-0078D4?style=flat-square">
  <img alt="Linux" src="https://img.shields.io/badge/Linux-FCC624?style=flat-square&logo=linux&logoColor=black">
  <img alt="macOS" src="https://img.shields.io/badge/macOS-000000?style=flat-square&logo=apple&logoColor=white">
</p>

<p align="center">
  <a href="#live-preview">Live preview</a> &middot;
  <a href="#install">Install</a> &middot;
  <a href="#features">Features</a> &middot;
  <a href="#desktop-ai-workbench">AI Workbench</a> &middot;
  <a href="#how-it-works">How it works</a> &middot;
  <a href="./usage/UsageGuide.md">User Guide</a> &middot;
  <a href="#documentation">Documentation</a> &middot;
  <a href="#development">Development</a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="./image/desktop.png">
    <source media="(prefers-color-scheme: light)" srcset="./image/desktop-light.png">
    <img src="./image/desktop.png" width="100%" alt="Ackwrap desktop app">
  </picture>
</p>

Ackwrap turns remote subscriptions and local imports into a validated sing-box runtime. The Go service owns parsing, filtering, persistence, configuration generation, validation, and core control; the Vue console stays thin. Desktop builds pair the same service with a native Flutter window and platform service integration. The OpenWrt package bundles the service, LuCI entry, and procd integration in a single IPK.

## Highlights

<table>
  <tr>
    <td width="33%" valign="top"><strong>🧩 One node pipeline</strong><br><sub>Parse remote subscriptions and local imports, apply filters, and keep stable node identity.</sub></td>
    <td width="33%" valign="top"><strong>🛡️ Validated changes</strong><br><sub>Generate candidates and validate them with the embedded core before reloading the runtime.</sub></td>
    <td width="33%" valign="top"><strong>📊 Runtime visibility</strong><br><sub>Core state, logs, connections, traffic, sync progress, and failures in one console.</sub></td>
  </tr>
  <tr>
    <td width="33%" valign="top"><strong>🌐 Routing and DNS</strong><br><sub>Geo assets, rule subscriptions, policy groups, FakeIP, TUN, and leak protection.</sub></td>
    <td width="33%" valign="top"><strong>🖥️ Four platforms</strong><br><sub>OpenWrt, Windows, Linux, and macOS with native packaging and service integration.</sub></td>
    <td width="33%" valign="top"><strong>🧠 <a href="#protocol-extensions">Embedded core</a></strong><br><sub>Ackwrap adds Tsubasa, restores ShadowsocksR (SSR), and supports VLESS encryption in sing-box.</sub></td>
  </tr>
  <tr>
    <td colspan="3"><strong>🤖 <a href="#desktop-ai-workbench">Desktop AI Workbench</a> · Beta</strong><br><sub>Trace token usage from a Git branch to individual sessions and spot conversations nearing their context limits. No AI gateway required.</sub></td>
  </tr>
</table>

## Live preview

<p align="center">
  <img src="./image/demo.gif" width="100%" alt="Ackwrap desktop app live preview">
</p>

<p align="center"><sub>Real desktop app with synthetic data: animated connectivity races, live traffic, and runtime statistics. <a href="./image/desktop.png">Full-size screenshot</a></sub></p>

## Platforms

| Platform | Package | Service model | Guide |
|---|---|---|---|
| **OpenWrt** | `ackwrap_<version>-1_<arch>.ipk` | procd + LuCI + UCI | [Install on OpenWrt](install/openwrt.md) |
| **Windows** | `ackwrap_<version>_windows_amd64.exe` | Windows service + tray | [Install on Windows](install/windows.md) |
| **Linux** | `ackwrap_<version>_linux_amd64.deb` / `.rpm` | systemd | [Install on Linux](install/linux.md) |
| **macOS** | `ackwrap_<version>_macos_<arch>.pkg` | launchd | [Install on macOS](install/macos.md) |

OpenWrt packages are published on [GitHub Releases](https://github.com/ackwrap/ackrun/releases/latest). Desktop installers are produced from this repository with [`build_desktop.py`](build_desktop.py) on the target operating system; each install guide includes the exact command and requirements.

## Screenshots

<table>
  <tr>
    <td width="50%" align="center">
      <a href="./image/web-subscriptions.png"><picture>
        <source media="(prefers-color-scheme: dark)" srcset="./image/web-subscriptions.png">
        <source media="(prefers-color-scheme: light)" srcset="./image/web-subscriptions-light.png">
        <img src="./image/web-subscriptions.png" width="100%" alt="Ackwrap web console subscriptions">
      </picture></a><br>
      <sub><strong>Web console</strong> · quotas, expiry, scheduled sync, and subscription imports</sub>
    </td>
    <td width="50%" align="center">
      <a href="./image/web-rules.png"><picture>
        <source media="(prefers-color-scheme: dark)" srcset="./image/web-rules.png">
        <source media="(prefers-color-scheme: light)" srcset="./image/web-rules-light.png">
        <img src="./image/web-rules.png" width="100%" alt="Ackwrap web console routing rules">
      </picture></a><br>
      <sub><strong>Web console</strong> · routing rules, Geo databases, and rule subscriptions</sub>
    </td>
  </tr>
</table>

<p align="center"><sub>Desktop app: Windows, Linux, and macOS. Web console: OpenWrt and any browser. Light and dark screenshots follow your system theme. Synthetic data only; no real nodes, subscriptions, or addresses are shown.</sub></p>

## Features

| Area | Capabilities |
|---|---|
| **Subscriptions** | Remote sources, local/manual imports, scheduled synchronization, custom User-Agent, and sync failure reporting. |
| **Nodes** | Import nodes across 16 protocols from Clash YAML, sing-box JSON, or plain and base64-encoded URI lists. Manage nodes with filters, stable UIDs, flags, latency checks, batch rename, and enable/prefer controls. |
| **Groups and strategies** | Dynamic subscription/protocol filters, manual membership, selector, URLTest, fallback, and strategy health checks. |
| **Routing** | Manual rules, rule subscriptions, GeoIP/GeoSite assets, Clash rule-provider conversion, priority ordering, and generated previews. |
| **DNS and TUN** | DNS servers, real-IP rules, FakeIP, leak protection, inbound modes, and traffic bypass rules. |
| **Configuration** | Modular preview, complete JSON preview, validation, backup, restore, apply, reload, and process/direct-loop protection. |
| **Operations** | Core lifecycle control, WebSocket events, logs, connections, traffic, diagnostics, and update checks. |
| **Remote access** | Built-in application MCP and SSH MCP endpoints with dedicated tokens, disabled by default. |
| **Mesh networking** | Optional AckTier node, enrollment, ACL policy review, and signed publication. |
| **[AI Workbench](#desktop-ai-workbench)** | Desktop only. Analyze local agent usage, monitor and compact context, organize sessions, and manage clients, models, and the optional local AI gateway. |
| **Embedded runtime** | [Pinned upstream sing-box and Ackwrap patches](core/README.md). No separate sing-box installation required. |

### Protocol extensions

Ackwrap extends the outbound protocols available in its pinned version of upstream sing-box.

| Protocol | Share link prefix | What Ackwrap adds |
|---|---|---|
| **Tsubasa** | `tsubasa://` | A new outbound that carries TCP and UDP traffic over UDP, with multipath transport, fallback servers, and forward error correction (FEC). |
| **ShadowsocksR (SSR)** | `ssr://` | Restored outbound support for TCP and native SSR UDP, including UDP forwarding to domain names. |
| **VLESS** | `vless://` | Support for the `encryption` parameter on the existing VLESS outbound to enable protocol-level encryption. |

## Desktop AI Workbench

On Windows, Linux, or macOS, select **AI Tools** in the sidebar to open the workbench, then choose **Overview → Scan local agents**. You can explore the current user's sessions and usage without setting up a provider, entering an API key, or starting the AI gateway.

Ackwrap reads local records from **Codex, Claude Code, OpenCode, Cursor, Antigravity CLI, Gemini CLI, and Grok Build**. Available usage and context metrics depend on what each client records.

| What do you want to know? | Where to look |
|---|---|
| Which project used the most tokens? | In **Usage**, choose a date range and group by agent, project, Git branch, model, or date. Select a row to see the sessions behind it. Cost estimates cover only models with known prices. |
| Which sessions are approaching their context limits? | In **Session monitor**, check context usage, remaining capacity, and growth per turn. Enable alerts when records change and set your own thresholds. |
| Which sessions need attention? | Open **Recommendations** to review large inputs, repeated tool calls, idle sessions, and large files. Snoozing or archiving a session preserves the original conversation and usage history. |
| How do I find a previous task? | In **Sessions**, search by title, project, branch, or model, preview the conversation, and locate its source file. |

**Native context compaction** runs in the original client. Ackwrap looks for local Codex and OpenCode services automatically. For supported sessions, you can request compaction manually or enable automatic compaction when an idle session reaches your threshold. Claude Code and Antigravity CLI support manual compaction. Compaction may consume model quota and replace part of the context with a summary.

**Client and model management** lets you check which models installed clients use, launch terminals in project directories, and assign MCP servers and skills by project. Import supported local accounts, fetch provider model lists, sync reference prices, or discover models served locally by Ollama and LM Studio. Enable the optional local AI gateway for model routing, failover, and budget alerts.

> Local scans read records without modifying them or uploading conversations. The installed app caches titles, paths, models, and usage locally so you can reopen the workbench without rescanning. Titles may come from the first prompt. Turning off the index clears the cache and leaves the original records intact.

## Install

### OpenWrt

Download the IPK for your architecture, copy it to the router, and install it:

```sh
scp ackwrap_<version>-1_x86_64.ipk root@192.168.1.1:/tmp/ackwrap.ipk
ssh root@192.168.1.1 'opkg install /tmp/ackwrap.ipk'
```

Then open **LuCI > Services > Ackwrap** and use the launch button to establish an authenticated session. Use `x86_64` for amd64 routers and `aarch64_generic` for arm64 routers. See [Install on OpenWrt](install/openwrt.md) for requirements, TUN, upgrades, and recovery.

### Windows, Linux, and macOS

Build the installer on the target OS:

```sh
python build_desktop.py --target windows --arch amd64 --version 1.5.0
python build_desktop.py --target linux   --arch amd64 --version 1.5.0
python build_desktop.py --target macos   --arch arm64 --version 1.5.0
```

Each command builds the frontend, the Go service, and the Flutter desktop app, then packages them with the platform service definition. See the per-platform guides for prerequisites, first access, token retrieval, and uninstall steps:

- [Windows](install/windows.md) — installer, service, tray, Wintun
- [Linux](install/linux.md) — deb/rpm, systemd, GTK panel
- [macOS](install/macos.md) — pkg, launchd, Gatekeeper notes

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

Parsing, filtering, synchronization, persistence, config generation, validation, and runtime control all happen in the Go service. REST triggers actions; WebSocket events report progress and final state. Rule, strategy, DNS and node changes are validated and applied automatically. Changes to fixed device exits, direct allowlists or protection scope require confirmation. A stopped core stays stopped and uses the approved configuration on its next start.

### Stack

| Layer | Technology |
|---|---|
| Console | Vue 3, TypeScript, Vite, Tailwind CSS 4, DaisyUI |
| Desktop | Flutter and Dart, with native Windows, Linux, and macOS runners |
| Service | Go, Gin, modernc SQLite, Gorilla WebSocket, robfig/cron |
| Runtime | sing-box with Ackwrap's ordered patches and embedded library |
| Storage | Local SQLite plus filesystem caches |
| OpenWrt | procd, UCI, LuCI, and iStoreOS metadata |

## Documentation

### Install

- [OpenWrt](install/openwrt.md) · [Windows](install/windows.md) · [Linux](install/linux.md) · [macOS](install/macos.md)
- [Platform overview](install/README.md) — artifacts, ports, data directories, and requirements

### User guide

Start with the [Ackwrap User Guide](usage/UsageGuide.md):

- [Getting Started](usage/GettingStarted.md) — installation summary, first access, permissions, and initial setup checklist
- [Control Panel](usage/ControlPanel.md) — core controls, modes, probes, traffic stats, and policy workbench
- [Subscriptions and Nodes](usage/SubscriptionsAndNodes.md) — remote sync, local import, protocol support, filters, latency, and diagnostics
- [Strategy Groups](usage/StrategyGroups.md) — node groups, smart setup, and rule-bound strategies
- [Rules and DNS](usage/RulesAndDns.md) — routing rules, WebUI device policies, rule subscriptions, Geo assets, and DNS / FakeIP
- [Configuration and Monitoring](usage/ConfigurationAndMonitoring.md) — config generation, validation, reload loop, and live logs
- [Settings](usage/Settings.md) — general, OpenWrt firewall/anti-leak, traffic exclusions, experimental, updates, and MCP
- [Advanced Tools & Platform Differences](usage/AdvancedTools.md) — node inbounds, AckTier mesh, SSH workbench, 1-click sing-box deploy, WebUI vs. Desktop
- [Troubleshooting and Maintenance](usage/TroubleshootingAndMaintenance.md) — common fixes, `network-repair`, backups, and recovery

### Integrations

- [Application MCP](usage/Mcp.md) — control Ackwrap from an MCP client
- [SSH MCP](usage/SshMcp.md) — remote shell and file transfer tools
- [AckTier mesh networking](usage/AckTier.md) — enrollment, policy, and signed publication

### Build and internals

- [Development](DEVELOPMENT.md) — prerequisites, local runs, packaging, release
- [Embedded core](backend/EMBEDDED-CORE.md) — patch stack, validation, and distribution notes
- [Core patches](core/README.md) — ordered patches against upstream sing-box

## Development

```sh
git submodule update --init -- sing-box acktier

cd backend
python scripts/embedded-core.py build ./...
python scripts/embedded-core.py test ./...
python scripts/embedded-core.py vet ./...

npm --prefix ../frontend ci
npm --prefix ../frontend run build
```

Run the backend and frontend in separate terminals:

```sh
# backend/
ACKWRAP_LISTEN_ADDR=127.0.0.1:8080 python scripts/embedded-core.py run ./cmd/server

# frontend/
npm run dev
```

The frontend dev server listens on `http://127.0.0.1:5173` and proxies API requests to port `8080`. Desktop development and packaging commands live in [DEVELOPMENT.md](DEVELOPMENT.md).

## Security

Ackwrap stores its database and caches on the device. Desktop services bind to loopback: Windows uses an assigned port discovered by the panel, while Linux and macOS use `127.0.0.1:18080`. The OpenWrt package listens on its configured port (`8080` by default) and should stay behind the router firewall. The management API and both MCP endpoints are separate trust boundaries: MCP is disabled by default, requires its own bearer token, and accepts direct local or LAN peers only. HTTP adds no transport encryption, so use a trusted LAN, VPN, or SSH tunnel. Read [Application MCP](usage/Mcp.md) and [SSH MCP](usage/SshMcp.md) before exposing either endpoint.

## License

Ackwrap's own code is under the [MIT License](./LICENSE). Third-party code and assets retain their licenses. Builds that link sing-box are subject to its GPLv3 distribution requirements; see the [embedded-core notes](backend/EMBEDDED-CORE.md) before distributing them.
