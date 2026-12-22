# Install on Linux

The Linux build installs the Go service and embedded core as a systemd unit, the native Flutter panel under `/usr/lib/ackwrap/panel`, and a desktop entry in the application menu.

## Requirements

- x86_64 Linux with systemd.
- GTK 3 and an AppIndicator-compatible tray host for the desktop panel.
- Root privileges to install the package and manage the service.

The service runs with the privileges needed for TUN and firewall changes.

### Build requirements

Build on Linux with:

- Go and Python 3.10+ on `PATH`
- Node.js 22 and npm
- Flutter with the Linux desktop toolchain (GTK 3 development headers, CMake, Ninja, pkg-config, Clang)
- `rpmbuild` and `dpkg-deb` — the script produces both package formats

Initialize the submodules and run:

```sh
git submodule update --init -- sing-box acktier
python build_desktop.py --target linux --arch amd64 --version 1.0.10
```

The artifacts are written to `dist/`:

- `ackwrap_1.0.10_linux_amd64.deb`
- `ackwrap_1.0.10_linux_amd64.rpm`

## Install

Debian or Ubuntu:

```sh
sudo apt install ./ackwrap_1.0.10_linux_amd64.deb
```

Fedora, RHEL, or a compatible distribution:

```sh
sudo dnf install ./ackwrap_1.0.10_linux_amd64.rpm
```

The post-install script enables `ackwrap.service` and starts it.

## First access

Open **Ackwrap** from the application menu. The panel reads the address and management token from a protected connection file for the installing user. If a graphical installer does not supply an account, the first installation can authorize the only active graphical session.

For a manual connection, read the token as root:

```sh
sudo /usr/bin/ackwrap service-token
```

Turn off **Use the installed service** under **Settings > Connection Settings** to enter the address and token manually.

## Installed paths

| Item | Path |
|---|---|
| Service binary | `/usr/bin/ackwrap` |
| Desktop panel | `/usr/lib/ackwrap/panel/ackwrap_desktop` |
| systemd unit | `/usr/lib/systemd/system/ackwrap.service` |
| Desktop entry | `/usr/share/applications/com.ackwrap.ackwrap_desktop.desktop` |
| Service data | `/var/lib/ackwrap` |
| Protected panel connection | `/run/ackwrap-panel/<uid>.json` |
| Management token | `/var/lib/ackwrap/management-token` |

## Service management

```sh
systemctl status ackwrap
sudo systemctl restart ackwrap
journalctl -u ackwrap -e
```

The unit restarts on failure after 3 seconds and allows up to 45 seconds for shutdown.

Closing the panel hides the window and keeps the tray icon active. Use the tray menu or the application launcher to reopen it. **Quit panel** closes only the desktop panel.

## TUN and networking

TUN mode requires the service to create and configure a network interface. Keep the management listener on loopback unless you intentionally expose it. If you change the listener, review the firewall rules for the proxy and management ports.

## Upgrade

Install the newer package over the existing one:

```sh
sudo apt install ./ackwrap_<new-version>_linux_amd64.deb
# or
sudo dnf install ./ackwrap_<new-version>_linux_amd64.rpm
```

Save any SSH work before upgrading. The package closes the installed panel and stops the service before replacing program files. Proxy traffic may pause. On a running systemd host, the installer checks the active process and the new management socket before discarding its backup. The desktop entry continues to launch the installed panel. Service data under `/var/lib/ackwrap` and user preferences are preserved.

If configuration or startup fails, the installer attempts to restore the previous files and the previous running state. Package manager records may still reflect the incoming version. Reinstall the desired package after correcting the failure. If recovery was interrupted, preserve `/var/lib/ackwrap-upgrade` and check the package manager output before retrying.

## Network repair

Stop the service before a forced repair:

```sh
sudo systemctl stop ackwrap
sudo /usr/bin/ackwrap network-repair --force
```

`--force-reset` also disables saved device leak protection and removes its persistent policy. Services stay stopped after repair; start them again with `systemctl start ackwrap`.

## Uninstall

```sh
sudo apt remove ackwrap
# or
sudo dnf remove ackwrap
```

The package scripts stop and disable the unit. Data under `/var/lib/ackwrap` is kept; remove it manually only if you want to discard subscriptions, nodes, rules, and settings.

## Troubleshooting

- Service status and startup errors: `journalctl -u ackwrap -e`.
- Panel cannot connect: check that the service is running and open the panel with the account that installed it.
- Tray icon missing: install an AppIndicator-compatible host for your desktop environment.
