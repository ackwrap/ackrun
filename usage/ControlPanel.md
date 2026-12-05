<p align="center">
  <strong>English</strong> &middot; <a href="./ControlPanel.zh-CN.md">简体中文</a>
</p>

# 2. Control Panel (Dashboard)

Think of the Dashboard as your car's instrument cluster: start/stop the core, switch modes, check real latency, inspect live connections, and switch active nodes from the built-in Policy Groups Workbench.

![Ackwrap desktop app live preview](../image/demo.gif)

![Ackwrap dashboard dark theme screenshot](../image/desktop.png)

> Light theme preview: [Light theme screenshot](../image/desktop-light.png)

---

## Top Status Bar

| Item | Purpose |
| --- | --- |
| **Service uptime** | How long the Ackwrap backend service has been running. |
| **Core uptime** | How long the embedded `sing-box` core has been running (`Stopped` when off). |
| **Day / Night toggle** | Switches between warm obsidian dark mode and warm cream light mode. |
| **Status pill (`Connected` / `Connecting`)** | Real-time WebSocket stream health; surfaces background `config.reconcile` failures immediately. |

---

## Core Status & Control Card

1. **Status & Version**: Shows `Running`, `Starting`, `Stopping`, `Stopped`, `Error`, or `No Config` plus the embedded `sing-box` version.
2. **Scheduled Restart (defaults to Daily at `04:00`)**: Click **Scheduled restart** to choose `Off`, `Daily`, or `Weekly`. *Safety rule: if the core is stopped at the scheduled time, Ackwrap skips the restart and leaves it stopped.*
3. **Primary Commands**:
   - **Start Core / Restart Core**: Starts or restarts `sing-box`.
   - **Reload Configuration**: Validates your newly saved configuration before stopping the running core, rolling back automatically on launch errors.
4. **More Actions (`...` menu)**:
   - **Stop Core**
   - **Check for Updates**: One-click package updater on supported platforms (e.g. OpenWrt).
   - **Mixed Authentication**: Set username & password for the Mixed HTTP/SOCKS5 port (`7890`), or click **Generate Random**. When saved in `Mixed` or `TUN + Mixed` mode, copies a ready-to-use `http://user:pass@host:port` URL. Leave both fields blank to disable auth.

---

## Quota Summary, Proxy Mode & Inbound Mode

### Traffic Used This Month & Expiring Subscription
Tracks local upload + download usage against subscription-reported quotas and highlights subscriptions expiring within 7 days.

### Proxy Mode

| Mode | Behavior | When to Use |
| --- | --- | --- |
| **Rule (Recommended)** | Routes traffic via [Routing Rules](RulesAndDns.md) (LAN/CN direct, targets proxied) | Daily default—fast domestic access, proxied targets. |
| **Global** | Proxies nearly all traffic through the final outbound | Quick check to see if a broken site is caused by a missing rule. |
| **Direct** | Sends traffic directly without proxy nodes | Temporarily bypass proxying while keeping core DNS active. |

### Inbound Mode

| Mode | Behavior | When to Use |
| --- | --- | --- |
| **TUN + Mixed (Default)** | Runs virtual TUN NIC + Mixed port (`7890`) together | Best all-around default for Desktop and OpenWrt. |
| **TUN** | Virtual interface only | Router transparent proxy or avoiding local proxy ports. |
| **Mixed** | HTTP + SOCKS5 port (`7890`) only | Environments without TUN privileges or browser-only proxy (`127.0.0.1:7890`). |

> **Why is there a padlock icon on mode buttons?**  
> Mode changes require stopping the core first (`... → Stop Core`), switching modes, and starting again.

---

## IP Address, Connectivity Checks & Runtime Statistics

- **IP Address Card**: Browser probes every 60s across `IPIFY`, `IP.SB`, `IDENT.ME`, and `IPv6` with GeoIP summary and click-to-copy chips.
- **Connectivity Checks Card**: Probes **Baidu Search, ChatGPT, GitHub, and YouTube** (`<100ms` green, `<=300ms` amber, `>300ms` red). *Tip: Baidu green + YouTube red isolates the issue to your proxy node/rules rather than local internet.*
- **Runtime Statistics Card**: Live upload/download sparklines (hover for totals), active connections count, core memory usage, policy group count, and Mixed proxy port.

---

## Connections Table & Built-in Policy Groups Workbench

- **Connections Table**: Switch between **Live connections** and **Recent connections** (last 200) and filter by process, domain, IP, rule, or outbound.
- **Policy Groups Workbench**:
  > **Important Change**: External Clash dashboards (MetaCubeXD, Yacd, Zashboard) have been **removed**. All group switching and speed tests live natively inside Ackwrap!
  - Click the expand icon on **Proxy Groups** (modal in WebUI, full-screen page in Desktop) to filter `All` / `Policy` / `Node Group`, search nodes, **sort by latency**, run **Test All** (real core HTTP delay checks, `5000ms` timeout), or click any node in a `Selector` group to switch immediately.

---

<p align="center">
  <a href="./GettingStarted.md">&larr; Prev: 1. Getting Started</a> &middot;
  <a href="./UsageGuide.md">Index</a> &middot;
  <a href="./SubscriptionsAndNodes.md">Next: 3. Subscriptions &amp; Node List &rarr;</a>
</p>
