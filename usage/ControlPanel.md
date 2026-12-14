<p align="center">
  <strong>English</strong> &middot; <a href="./ControlPanel.zh-CN.md">简体中文</a>
</p>

# 2. Control Panel (Dashboard)

The Dashboard consolidates core lifecycle controls, proxy and inbound mode switching, connectivity probes, live traffic metrics, connection tracking, and the built-in Policy Groups Workbench.

![Ackwrap desktop app live preview](../image/demo.gif)

![Ackwrap dashboard dark theme screenshot](../image/desktop.png)

> Light theme preview: [Light theme screenshot](../image/desktop-light.png)

---

## Top Status Bar

| Item | Description |
| --- | --- |
| **Service uptime** | Elapsed uptime of the Ackwrap management service. |
| **Core uptime** | Elapsed uptime of the embedded `sing-box` core (`Stopped` when inactive). |
| **Theme** | Choose Light, Night or Liquid Glass in the header. Liquid Glass follows the system light/dark setting. On mobile, drag across the glass navigation bar and release to switch pages. Drag away from the bar and release to cancel. Desktop also offers the standard system theme. Each client remembers its choice locally. |
| **Status pill (`Connected` / `Connecting`)** | WebSocket stream status; displays background `config.reconcile` failure notifications when applicable. |

---

## Core Status & Control Card

1. **Status & Version**: Displays `Running`, `Starting`, `Stopping`, `Stopped`, `Error`, or `No Config` alongside the embedded `sing-box` version.
2. **Scheduled Restart (defaults to Daily at `04:00`)**: Click **Scheduled restart** to configure `Off`, `Daily`, or `Weekly` automatic restarts. *Behavior: if the core is stopped at the scheduled time, Ackwrap skips the restart and leaves it stopped.*
3. **Primary Commands**:
   - **Start Core / Restart Core**: Starts or restarts `sing-box`.
   - **Reload Configuration**: Pre-validates your newly saved configuration before stopping the running core, automatically rolling back if startup fails.
4. **More Actions (`...` menu)**:
   - **Stop Core**
   - **Check for Updates**: Opens the package updater dialog on supported platforms (such as OpenWrt).
   - **Mixed Authentication**: Configures a username and password for the Mixed HTTP/SOCKS5 port (`7890`), with a **Generate Random** option. When saved in `Mixed` or `TUN + Mixed` mode, generates a copyable `http://user:pass@host:port` URL. Leave both fields blank to disable authentication.

---

## Quota Summary, Proxy Mode & Inbound Mode

### Traffic Used This Month & Expiring Subscription
Aggregates local core upload and download usage against subscription-reported quotas and highlights subscriptions expiring within 7 days.

### Proxy Mode

| Mode | Behavior | Use Case |
| --- | --- | --- |
| **Rule (Recommended)** | Routes traffic according to [Routing Rules](RulesAndDns.md) (LAN/CN direct, targets proxied) | Standard daily operation. |
| **Global** | Proxies all non-exempt traffic through the final outbound | Verifying whether a connection failure is caused by an unconfigured routing rule. |
| **Direct** | Connects directly without proxy nodes | Temporarily bypassing proxy forwarding while keeping local DNS active. |

### Inbound Mode

| Mode | Behavior | Use Case |
| --- | --- | --- |
| **TUN + Mixed (Default)** | Enables both the virtual TUN interface and Mixed port (`7890`) | Standard default on Desktop and OpenWrt, supporting both transparent capture and explicit proxy ports. |
| **TUN** | Virtual interface only | Router transparent proxy or environments avoiding local proxy port listeners. |
| **Mixed** | HTTP + SOCKS5 port (`7890`) only | Environments without TUN privileges or browser-only proxying (`127.0.0.1:7890`). |

> **Mode Lock Indicator**  
> A padlock icon indicates that the core is currently running. Stop the core (`... → Stop Core`) before switching Proxy Mode or Inbound Mode, then start the core again.

---

## IP Address, Connectivity Checks & Runtime Statistics

- **IP Address Card**: Browser probes every 60s (or manual refresh) across `IPIFY`, `IP.SB`, `IDENT.ME`, and `IPv6` with GeoIP details and click-to-copy chips.
- **Connectivity Checks Card**: Probes **Baidu Search, ChatGPT, GitHub, and YouTube** (`<100ms` green, `<=300ms` amber, `>300ms` red). If domestic sites show low latency while proxied sites fail, verify your proxy nodes and routing rules.
- **Runtime Statistics Card**: Live upload/download throughput charts (hover for cumulative totals), active connections count, core memory usage, policy group count, and Mixed proxy port.

---

## Connections Table & Built-in Policy Groups Workbench

- **Connections Table**: Toggle between **Live connections** and **Recent connections** (last 200) and filter by process, destination, IP, rule, or outbound.
- **Policy Groups Workbench**:
  > **Architecture Note**: External Clash dashboards (MetaCubeXD, Yacd, Zashboard) have been **removed**. Group switching and latency checks are handled natively within Ackwrap.
  - Expand **Proxy Groups** (modal in WebUI, full-screen page in Desktop) to filter `All` / `Policy` / `Node Group`, search nodes, **sort by latency**, run **Test All** (core HTTP delay checks, `5000ms` timeout), or click any node in a `Selector` group to switch immediately.

---

<p align="center">
  <a href="./GettingStarted.md">&larr; Prev: 1. Installation &amp; Initial Setup</a> &middot;
  <a href="./UsageGuide.md">Index</a> &middot;
  <a href="./SubscriptionsAndNodes.md">Next: 3. Subscriptions &amp; Node List &rarr;</a>
</p>
