<p align="center">
  <strong>English</strong> &middot; <a href="./AdvancedTools.zh-CN.md">简体中文</a>
</p>

# 8. Advanced Tools & Platform Differences

The collapsible **Advanced** sidebar group provides **Node Inbounds**, **AckTier Mesh Networking**, and **SSH Hosts & Workbench**.

---

## 1. Node Inbounds (`/advanced/routing`)

![Ackwrap node inbounds view](../image/web-node-inbounds.png)

> Light theme preview: [Light theme screenshot](../image/web-node-inbounds-light.png)

**When to use**: Pin a specific CLI tool, script, or browser to **one fixed proxy node** on its own dedicated Mixed (HTTP+SOCKS5) port (default `127.0.0.1:18080`) without touching global routing rules.
- Click **`+ Add Inbound`**, pick the target node, and set the listen IP/port (non-loopback listeners require full username/password auth).
- Once enabled, click **Copy Link** on the row and point your client at it.

---

## 2. Mesh Networking — AckTier (`/advanced/acktier`)

![Ackwrap AckTier mesh view](../image/web-acktier.png)

> Light theme preview: [Light theme screenshot](../image/web-acktier-light.png)

> Exposed in the **WebUI sidebar**; `sing-box` TUN automatically bypasses AckTier mesh interfaces and pools.

- **Two interface modes**: **Shared TUN** (with sing-box) or **Standalone Interface**.
- **Enrollment**: Click **Start Mesh**, enter the controller URL and **Auth Key** (or leave blank + upload an owner trust `.json` ≤ 64 KiB for a keyless join request).
- **Center Management**: Authorized owners see Devices, Join Requests, ACL & Policy, Auth Keys, and Signed Publication. See [AckTier Mesh Guide](AckTier.md).

---

## 3. SSH Hosts, Workbench & 1-Click sing-box Server Deploy (`/advanced/ssh`)

![Ackwrap SSH hosts view](../image/web-ssh.png)

> Light theme preview: [Light theme screenshot](../image/web-ssh-light.png)

Includes a global **Hide IP** toggle in the header (masks full IPs across both WebUI and SSH MCP responses):

### Hosts, Encrypted Credentials & TOFU Security
- **Credentials Tab**: Stores passwords and private keys encrypted with `.ssh-secrets-key`.
- **Connection Mode**: Choose **Direct** or **Via Node Inbound** (explicitly fails if the chosen exposure or core is down—never silently leaks your real IP by falling back to direct).
- **TOFU Host Keys**: Prompts for SHA-256 fingerprint verification on first connect or key rotation before sending secrets.
- **Encrypted Share / Import**: Share up to 100 hosts securely with a passphrase.

### Recipe: 3-Step 1-Click sing-box Server Deploy on a Blank VPS

Click **`sing-box`** on any host row to deploy a server with zero manual shell commands:
1. **Detect Environment**: Checks OS/arch and installs `sing-box` if missing.
2. **Choose Protocol (7 supported protocols)**:

| Protocol | Default Port/Transport | When to Choose |
| --- | --- | --- |
| **`VLESS + REALITY`** | TCP / `443` (uTLS Chrome) | **Best with no domain**—zero TLS cert needed, strong anti-censorship |
| **`Hysteria2`** | UDP / `443` (ACME + Salamander) | **High packet-loss / long-haul links**, ultra fast |
| **`TUIC v5`** | UDP / `443` (ACME + BBR) | Modern QUIC low-latency multiplexing |
| **`AnyTLS`** | TCP / `443` (ACME) | Next-gen multiplexed TLS (requires sing-box ≥ 1.12) |
| **`Trojan + TLS`** | TCP / `443` (ACME) | Classic domain + automatic ACME TLS |
| **`VMess + WebSocket + TLS`** | TCP / `443` (ACME) | CDN / reverse-proxy friendly |
| **`Shadowsocks 2022`** | TCP+UDP / `8388` (AES-128-GCM) | Lightweight, great for relays |

3. **Validate & Deploy**: Auto-generates UUIDs/keys/passwords, starts the server, and outputs ready-to-import share links & JSON for **Subscriptions → Local Import**.

### Interactive Workbench & SSH MCP

- **Workbench** (`/ssh-terminal/:hostId` browser tab or separate Desktop window): Left **SFTP File Manager** (upload, download, create, copy/cut/rename/delete, inline text editor) + Right **`xterm-256color` Terminal** + Bottom **Live Resource Monitor** (CPU, RAM, disk, Rx/Tx, uptime).
- **SSH MCP (`MCP Configuration` tab)**:

![Ackwrap SSH MCP configuration view](../image/web-ssh-mcp.png)

Independent `/mcp/ssh` endpoint (disabled by default, separate token, optional **Allow Local Host** execution). See [SSH MCP](SshMcp.md).

---

## 4. WebUI vs. Desktop Feature Comparison

| Feature | WebUI (Browser / OpenWrt) | Desktop App (Windows / Linux / macOS) |
| --- | --- | --- |
| **Tray & Window Chrome** | Browser access | System tray (`Open` / `Stop Core` / `Quit`), custom Windows title bar |
| **Policy Groups Workbench** | Modal opened from Dashboard | Dedicated full-screen page |
| **Device Rules (`source_ip_cidr`)** | **Supported** (incl. OpenWrt anti-leak) | **Excluded** (WebUI-only per platform boundary) |
| **Config Switching & Backups** | Generate, validate, preview, save | Adds **Config File Switcher** & **Backup / Restore** dialog |
| **Simplified Motion** | Standard CSS | Extra **Simplified Motion** toggle + background ticker pause |
| **SSH Workbench Window** | New browser tab (`/ssh-terminal/:id`) | Separate native Desktop window |
| **AckTier Sidebar Entry** | Visible under **Advanced** | Currently omitted from Desktop sidebar |

---

<p align="center">
  <a href="./Settings.md">&larr; Prev: 7. Settings</a> &middot;
  <a href="./UsageGuide.md">Index</a> &middot;
  <a href="./TroubleshootingAndMaintenance.md">Next: 9. Troubleshooting &amp; Recovery &rarr;</a>
</p>
