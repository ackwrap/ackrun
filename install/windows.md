# Install on Windows

The Windows build installs three pieces:

- `ackwrap.exe` — the Go service and embedded sing-box core
- `wintun.dll` — the TUN driver used by the service
- `Ackwrap` — the native Flutter control panel and tray

The installer registers the service as **Ackwrap**, starts it, and adds a Start menu shortcut. The service uses a Windows-assigned loopback port and writes a protected connection file for the Windows account that installed it. The panel reads the updated connection after a restart.

## Requirements

- 64-bit Windows 10 or later.
- Administrator rights for installation and uninstallation.
- The Windows service runs as `LocalSystem`, so TUN does not require starting the panel as administrator.

### Build requirements

Build on Windows with:

- Go and Python 3.10+ on `PATH`
- Node.js 22 and npm
- Flutter with the Visual Studio **Desktop development with C++** workload
- [Inno Setup 6](https://jrsoftware.org/isinfo.php)

Initialize the submodules and run:

```powershell
git submodule update --init -- sing-box acktier
python build_desktop.py --target windows --arch amd64 --version 1.0.10
```

The installer is written to `dist\ackwrap_1.0.10_windows_amd64.exe`. The script also downloads Wintun 0.14.1 and verifies its SHA-256 before packaging.

## Install

1. Open the installer and approve the Windows administrator prompt.
2. Review and accept the licenses for Ackwrap and the bundled components.
3. Choose whether to create a desktop shortcut and review the installation location.
4. Click **Install**. Setup installs the panel and starts the background service.
5. Choose whether to open Ackwrap from the completion page.

The installer is not code-signed. Windows SmartScreen may ask you to confirm the publisher before running it.

## First access

Open **Start > Ackwrap** using the Windows account that ran the installer. The panel connects without asking for a port number or token.

For a manual API connection, read the token in an elevated PowerShell window:

```powershell
& "C:\Program Files\Ackwrap\ackwrap.exe" service-token
```

Use **Settings > Connection Settings** to switch to a manual address and token. Developers can also set `ACKWRAP_DESKTOP_URL` and `ACKWRAP_API_TOKEN` before launching the panel.

## Installed paths

| Item | Path |
|---|---|
| Service binary | `C:\Program Files\Ackwrap\ackwrap.exe` |
| Desktop panel | `C:\Program Files\Ackwrap\Panel\<version>\ackwrap_desktop.exe` |
| Wintun driver | `C:\Program Files\Ackwrap\wintun.dll` |
| Service data | `%SystemRoot%\System32\config\systemprofile\Ackwrap` |
| Desktop preferences and AI profiles | `%APPDATA%\Ackwrap Desktop` |
| Protected panel connection | `C:\Program Files\Ackwrap\PanelConnections\<Windows account SID>.json` |
| Management token | `%SystemRoot%\System32\config\systemprofile\Ackwrap\management-token` |
| Service log | `%SystemRoot%\System32\config\systemprofile\Ackwrap\service.log` |

## Service management

```powershell
Get-Service Ackwrap
Restart-Service Ackwrap   # elevated
```

Closing the panel hides it to the tray. Quitting from the tray leaves the service and core running. Use the control panel to stop the core; use the Windows service controls only when you need to restart the backend itself.

## TUN and networking

TUN mode uses the bundled Wintun driver through the `LocalSystem` service. No separate driver installation is required. Changing TUN interfaces or traffic exclusions requires stopping the core first.

The service binds to loopback, so Windows Firewall does not need an inbound rule for the console. If you expose an additional listener from Ackwrap, restrict it to trusted networks.

## Upgrade

Save any SSH work and run the new installer over the existing installation. Setup closes the installed panel and tray, stops the service, replaces the service binary and Wintun, and installs the new panel. Proxy traffic may pause during the restart. The existing Windows service keeps its startup policy, including a disabled setting.

Setup checks service startup and the new panel files before removing old versioned bundles. It updates the Start menu and desktop shortcuts and retargets existing managed Ackwrap startup entries. It keeps subscriptions, rules, the database, desktop preferences and AI profiles.

If service startup or panel installation fails, Setup attempts to restore the old binaries and restart a previously running service. If recovery is interrupted, keep the `*.previous` files in the installation directory and any panel backup. Check the service log before retrying. A rollback restores application files only. Reopen the panel and SSH sessions manually.

## Uninstall

Use **Settings > Apps > Installed apps > Ackwrap > Uninstall**, or **Control Panel > Programs and Features**. Save any work in SSH sessions before confirming.

After the initial confirmation, choose whether to **Also delete local Ackwrap data**, then click **Uninstall**. Canceling here leaves the panel, service and data untouched.

- Leave the box unchecked (the default) to keep data for a reinstall. Silent uninstalls also keep data.
- Check the box to permanently delete the shared service data for **all users** (including subscriptions, nodes, rules, credentials and logs) and the desktop preferences and AI profiles of the Windows account running the uninstaller. Other accounts' preferences and files outside these two directories are left alone.

The uninstaller asks the installed desktop panel to quit, including its tray icon and SSH windows. It allows 20 seconds for each panel to exit before ending a remaining process from the same installation. It then stops and removes the Windows service before deleting application files and protected panel connection files. If shutdown fails, the uninstaller reports the error and leaves the application files and data in place for a retry.

Optional data cleanup runs last. If a file is in use, close it and retry. Canceling a cleanup retry leaves the remaining files in that directory in place. Files already deleted cannot be restored.

## Troubleshooting

- Service does not start: check `service.log` in the service data directory.
- Panel cannot connect: confirm `Get-Service Ackwrap` reports `Running` and open the panel under the Windows account used to install it.
- Token rejected: run `ackwrap.exe service-token` again after the service has started.
