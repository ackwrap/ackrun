<p align="center">
  <strong>English</strong> &middot; <a href="./GettingStarted.zh-CN.md">简体中文</a>
</p>

# 1. Installation, First Access & Initial Setup

> **Embedded Core**: Every platform package bundles the Go service, management UI, and embedded `sing-box` core (plus statically linked Cronet for NaiveProxy on OpenWrt). No separate `sing-box` binary installation is required.

---

## Platform Ports, Services & Data Directories

| Platform | Package | Service Manager | Default Management URL | Service Data Directory | Install Guide |
| --- | --- | --- | --- | --- | --- |
| **OpenWrt** | `ackwrap_<ver>-1_<arch>.ipk` | `procd` (`/etc/init.d/ackwrap`) | `http://<router-ip>:8080/` (UCI-configurable) | `/etc/ackwrap` | [Install on OpenWrt](../install/openwrt.md) |
| **Windows** | `ackwrap_<ver>_windows_amd64.exe` | Windows service `Ackwrap` | System-assigned loopback port; the panel finds it automatically | `%SystemRoot%\System32\config\systemprofile\Ackwrap` | [Install on Windows](../install/windows.md) |
| **Linux** | `ackwrap_<ver>_linux_amd64.deb` / `.rpm` | `systemd` (`ackwrap.service`) | `http://127.0.0.1:18080/` (loopback-only) | `/var/lib/ackwrap` | [Install on Linux](../install/linux.md) |
| **macOS** | `ackwrap_<ver>_macos_<arch>.pkg` | `launchd` (`com.ackwrap.service`) | `http://127.0.0.1:18080/` (loopback-only) | `/Library/Application Support/Ackwrap` | [Install on macOS](../install/macos.md) |

> OpenWrt architecture selection: use `x86_64` for amd64 devices and `aarch64_generic` for arm64 devices. Package details, logs, and removal steps are documented in [Platform Overview](../install/README.md).

---

## First Access by Platform

### OpenWrt Router

1. Install the `.ipk` package and navigate to **LuCI → Services → Ackwrap** in your router administration console.
2. Note the distinction between LuCI actions: **Save** stages UCI edits without applying them, whereas **Save & Apply** writes the configuration and updates the running service.
3. Click **Open Web Interface**. LuCI injects the UCI management token (`ackwrap.main.api_token`) into an authenticated browser session without exposing credentials in URL query strings.
4. To grant another trusted administrator full access, click **复制管理地址** (Copy management address) and share the complete link privately. The recipient can open it without a LuCI login if they can reach the router and management port over a trusted network or VPN. The WebUI clears the token from the address bar, but the original link remains usable. To revoke it, change the token and click **Save & Apply**. Update other clients that use the old token as well.

### Desktop App (Windows / Linux / macOS)

1. On initial startup, the background service generates a 64-hex-character management token in `<serviceDataDir>/management-token`.
2. Launch the **Ackwrap** desktop application. Desktop packages set up a protected connection for the installing account; no address or token needs to be entered. For manual connections, retrieve the token with elevated privileges:
   - **Windows (Admin PowerShell)**:
     ```powershell
     & "C:\Program Files\Ackwrap\ackwrap.exe" service-token
     ```
   - **Linux**:
     ```sh
     sudo /usr/bin/ackwrap service-token
     ```
   - **macOS**:
     ```sh
     sudo "/Library/Ackwrap/ackwrap" service-token
     ```
3. Enter the token under **Settings → Connection Settings** in the desktop client (held in session memory only).
4. **Window Close Behavior**: Closing the desktop window minimizes to the system tray (Windows/Linux) or leaves the background service and core running. Stop the core explicitly from **Dashboard** or the tray menu when you intend to stop proxying.

### Standalone CLI Execution (Advanced)

Running the standalone `ackwrap` binary defaults to `0.0.0.0:8080`. For access control, Ackwrap **refuses to bind to any non-loopback address unless `ACKWRAP_API_TOKEN` is configured**. Set `ACKWRAP_LISTEN_ADDR=127.0.0.1:8080` for local-only operation.

---

## Initial Setup Checklist (7 Steps)

1. **Generate default configuration**: Open **Dashboard**. If a banner indicates that no configuration exists, click **Generate Default Config** to initialize built-in routing rules and DNS defaults.
2. **Import nodes**: Navigate to **Subscriptions**. Click **`+`** to add a remote `https://...` URL, or click **Import Local Subscription** to paste single node URIs (`vless://`, `hy2://`, `ss://`, etc.) or Clash/sing-box snippets.
3. **Verify sync**: Wait until the subscription status displays `Updated` with a node count greater than 0 (click the node count badge to filter directly to those nodes).
4. **Test and group nodes**: Open **Nodes** and click **Test Nodes** (TCPing) to identify unreachable servers and disable them. Switch to **Node Groups** and click **Smart Quick Setup** to create regional groups.
5. **Review rules and strategies**: Open **Routing rules**, verify **Final Policy** at the bottom (`proxy` or `direct`), and click **Edit Strategy** on proxied rules (such as OpenAI or YouTube) to bind your regional group.
6. **Generate and validate**: Open **Config generation**, wait for the green **Validation passed** indicator, and click **Save the current generation** (e.g., `config.json`).
7. **Reload and start core**: Return to **Dashboard**, click **Reload Configuration** (or **Start Core** if stopped), wait for the **Running** status, and verify **Connectivity Checks** and **IP Address** readings.

---

<p align="center">
  <a href="./UsageGuide.md">&larr; Back to Index</a> &middot;
  <a href="./ControlPanel.md">Next: 2. Control Panel (Dashboard) &rarr;</a>
</p>
