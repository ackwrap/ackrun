<p align="center">
  <strong>English</strong> &middot; <a href="./GettingStarted.zh-CN.md">简体中文</a>
</p>

# 1. Installation, First Access & 5-Minute Quick Start

> **No separate sing-box installation required**: Every platform package bundles the Go service, WebUI/Desktop UI, and embedded `sing-box` core (plus statically linked Cronet for NaiveProxy on OpenWrt).

---

## Platform Ports, Services & Data Directories

| Platform | Package | Service Manager | Default Management URL | Service Data Directory | Install Guide |
| --- | --- | --- | --- | --- | --- |
| **OpenWrt** | `ackwrap_<ver>-1_<arch>.ipk` | `procd` (`/etc/init.d/ackwrap`) | `http://<router-ip>:8080/` (UCI-configurable) | `/etc/ackwrap` | [Install on OpenWrt](../install/openwrt.md) |
| **Windows** | `ackwrap_<ver>_windows_amd64.exe` | Windows service `Ackwrap` | `http://127.0.0.1:18080/` (loopback-only) | `%SystemRoot%\System32\config\systemprofile\Ackwrap` | [Install on Windows](../install/windows.md) |
| **Linux** | `ackwrap_<ver>_linux_amd64.deb` / `.rpm` | `systemd` (`ackwrap.service`) | `http://127.0.0.1:18080/` (loopback-only) | `/var/lib/ackwrap` | [Install on Linux](../install/linux.md) |
| **macOS** | `ackwrap_<ver>_macos_<arch>.pkg` | `launchd` (`com.ackwrap.service`) | `http://127.0.0.1:18080/` (loopback-only) | `/Library/Application Support/Ackwrap` | [Install on macOS](../install/macos.md) |

> OpenWrt architecture tip: use `x86_64` for amd64 routers and `aarch64_generic` for arm64 routers. Full details live in [Platform Overview](../install/README.md).

---

## First Access by Platform

### OpenWrt Router

1. Install the `.ipk` package and open **LuCI → Services → Ackwrap** in your router admin page.
2. Know the two LuCI buttons: **Save** only stages UCI fields; click **Save & Apply** to write and start the service.
3. Click the launch button (**Open Web Interface**). LuCI sends the UCI management token (`ackwrap.main.api_token`) into an authenticated browser session automatically without putting secrets in shared URLs.

### Desktop App (Windows / Linux / macOS)

1. On first service startup, Ackwrap creates a 64-hex-character management token inside `<serviceDataDir>/management-token`.
2. Open the **Ackwrap** desktop app (connects to `http://127.0.0.1:18080`). When prompted for an API token, fetch it with elevated privileges:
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
3. Paste the token into **Settings → Connection Settings** in the desktop app (kept in memory for the session).
4. **Closing window ≠ stopping proxy**: Closing the desktop window hides to tray (Windows/Linux) or leaves the background service/core running. Always stop the core from **Dashboard** (or the tray menu) when you want to stop proxying.

### Standalone CLI Run (Advanced)

Running the standalone `ackwrap` binary defaults to `0.0.0.0:8080`. For security, Ackwrap **refuses to bind to any non-loopback IP unless `ACKWRAP_API_TOKEN` is set**. Set `ACKWRAP_LISTEN_ADDR=127.0.0.1:8080` for local-only use.

---

## 5-Minute Quick-Start Checklist (7 Steps)

1. **Generate default template**: Open **Dashboard**. If a warning banner says no config exists yet, click **Generate Default Config** to initialize built-in routing rules and DNS defaults.
2. **Import your nodes**: Go to **Subscriptions** — click **`+`** to add a remote `https://...` URL, or click **Local Import** to paste single node URIs (`vless://`, `hy2://`, `ss://`, etc.) or Clash/sing-box configs.
3. **Confirm sync**: Wait until status reads `Updated` with node count > 0 (click the node count badge to jump straight to those nodes).
4. **Speed-test & auto-group**: Open **Nodes**, click **Test Nodes** (TCPing) to spot dead nodes and toggle them off; then open **Node Groups** and click **Smart Quick Setup** for instant regional groups.
5. **Check rules & strategies**: Open **Routing rules**, verify **Final Policy** at the bottom (`proxy` or `direct`), and click **Edit Strategy** on proxied rules (like OpenAI or YouTube) to pick your regional group.
6. **Generate & validate**: Open **Config generation**, wait for the green **Validation passed** badge, then click **Save the current generation** (e.g. `config.json`).
7. **Reload & launch**: Return to **Dashboard**, click **Reload Configuration** (or **Start Core** if stopped), wait for green **Running**, and verify **Connectivity Checks** and **IP Address**!

---

<p align="center">
  <a href="./UsageGuide.md">&larr; Back to Index</a> &middot;
  <a href="./ControlPanel.md">Next: 2. Control Panel (Dashboard) &rarr;</a>
</p>
