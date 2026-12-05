# Install Ackwrap

Ackwrap ships as one local service per platform. The OpenWrt package and the desktop installers bundle the same Go backend and embedded sing-box core; the desktop app is a native window that connects to the local service.

## Choose a platform

| Platform | Artifact | Service | Data directory | Guide |
|---|---|---|---|---|
| OpenWrt | `ackwrap_<version>-1_<arch>.ipk` | procd | `/etc/ackwrap` | [OpenWrt](openwrt.md) |
| Windows | `ackwrap_<version>_windows_amd64.exe` | Windows service `Ackwrap` | `%SystemRoot%\System32\config\systemprofile\Ackwrap` | [Windows](windows.md) |
| Linux | `ackwrap_<version>_linux_amd64.deb` / `.rpm` | `ackwrap.service` | `/var/lib/ackwrap` | [Linux](linux.md) |
| macOS | `ackwrap_<version>_macos_<arch>.pkg` | `com.ackwrap.service` | `/Library/Application Support/Ackwrap` | [macOS](macos.md) |
OpenWrt builds are published on [GitHub Releases](https://github.com/ackwrap/ackrun/releases/latest). Desktop installers are built from source on the target OS with [`build_desktop.py`](../build_desktop.py).

## Management addresses

| Platform | Console | Notes |
|---|---|---|
| OpenWrt | `http://<router-ip>:8080/` | Port is configurable in LuCI. The launch button signs in automatically. |
| Windows | System-assigned loopback port | The desktop app reads the protected connection file for the installing Windows account. |
| Linux | `http://127.0.0.1:18080/` | The desktop panel opens this address. The service binds to loopback. |
| macOS | `http://127.0.0.1:18080/` | The app opens this address. The launch daemon binds to loopback. |

The management API token is created on first service start. Desktop installs print it with the bundled binary; OpenWrt stores it in UCI and injects it when you launch from LuCI. See each platform page for the exact command.

## Requirements

- **OpenWrt:** firewall4/nftables, TUN support, and the package dependencies listed on the [OpenWrt page](openwrt.md).
- **Windows:** 64-bit Windows 10 or later. TUN uses the bundled Wintun driver.
- **Linux:** x86_64 with systemd. The desktop panel needs GTK 3 and an AppIndicator-compatible tray host.
- **macOS:** Apple silicon or Intel. The package installs on the startup volume.

Building any desktop installer requires Go, Python 3.10+, Node.js 22, Flutter, and the target platform's packaging tools. See [DEVELOPMENT.md](../DEVELOPMENT.md).

## After installation

1. Open the console for your platform.
2. Generate the default configuration from the control panel.
3. Add a subscription or import nodes.
4. Build your routing strategy, generate a candidate configuration, save it, and reload it.
5. Start the core and verify traffic.

The [User Guide](../usage/UsageGuide.md) walks through each step.
