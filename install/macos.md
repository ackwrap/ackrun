# Install on macOS

The macOS build installs the Go service as a launch daemon, the embedded sing-box core, and the native Flutter app in `/Applications`.

## Requirements

- Apple silicon or Intel Mac.
- Administrator rights for installation.
- The daemon runs as `root`, which is required for TUN and PF-based protection.

### Build requirements

Build on macOS with:

- Xcode and the command line tools
- Go and Python 3.10+ on `PATH`
- Node.js 22 and npm
- Flutter with macOS desktop support
- `pkgbuild` (included with Xcode)

Initialize the submodules and build the architecture you need:

```sh
git submodule update --init -- sing-box acktier
python build_desktop.py --target macos --arch arm64 --version 1.0.10
python build_desktop.py --target macos --arch amd64 --version 1.0.10
```

The packages are written to `dist/ackwrap_1.0.10_macos_arm64.pkg` and `dist/ackwrap_1.0.10_macos_amd64.pkg`.

The script verifies the app's architecture with `lipo` and runs `codesign --verify` when `codesign` is available. The generated package is not signed or notarized for distribution unless you add your own signing and notarization steps.

## Install

```sh
sudo installer -pkg ackwrap_1.0.10_macos_arm64.pkg -target /
```

The preinstall script requires the startup volume. The postinstall script enables and loads `com.ackwrap.service`, then checks that the service owns the management listener and rejects requests without a token.

If Gatekeeper blocks an unsigned package, open **System Settings > Privacy & Security**, review the blocked item, and choose **Open Anyway**. Only do this for a package you built yourself or obtained from a source you trust.

## First access

Open **Ackwrap** from `/Applications` or Launchpad. The app reads the protected local connection set up for the installing account, without asking you to paste a token.

For a manual connection, read the token as root:

```sh
sudo "/Library/Ackwrap/ackwrap" service-token
```

Turn off **Use the installed service** under **Settings > Connection Settings** to enter an address and token manually.

## Installed paths

| Item | Path |
|---|---|
| Service binary | `/Library/Ackwrap/ackwrap` |
| Launch daemon | `/Library/LaunchDaemons/com.ackwrap.service.plist` |
| Desktop app | `/Applications/Ackwrap.app` |
| Service data | `/Library/Application Support/Ackwrap` |
| Protected panel connection | `/Library/Ackwrap/PanelConnections/<uid>.json` |
| Management token | `/Library/Application Support/Ackwrap/management-token` |
| Service log | `/Library/Logs/Ackwrap.log` |

## Service management

```sh
sudo launchctl print system/com.ackwrap.service
sudo launchctl kickstart -k system/com.ackwrap.service
```

To stop and restart the daemon explicitly:

```sh
sudo launchctl bootout system/com.ackwrap.service
sudo launchctl bootstrap system /Library/LaunchDaemons/com.ackwrap.service.plist
```

Closing the window hides the panel and leaves its menu-bar icon available. Use the menu bar to reopen or quit the panel. Quitting the panel does not stop the daemon or the core.

## TUN and networking

The launch daemon runs as root, so TUN and PF-based traffic protection work without elevating the app. If you change listeners or add firewall rules, keep the management port on loopback unless you intentionally expose it.

## Upgrade

Save any SSH work before running the new package on the startup volume. The installer closes the installed panel, unloads the previous daemon and replaces the application at `/Applications/Ackwrap.app`. Proxy traffic may pause. The new daemon must own the management listener and respond to a local readiness check. The installer keeps data in `/Library/Application Support/Ackwrap`, panel preferences and account grants.

If configuration or startup fails, the installer attempts to restore the old app, backend and LaunchDaemon definition, and reloads the daemon if it was previously loaded. If installation was interrupted, keep `/Library/Ackwrap/.upgrade` and check the installer log before retrying. Reopen the panel and SSH sessions manually.

## Uninstall

There is no separate uninstaller. Stop the daemon and remove the installed files:

```sh
sudo launchctl bootout system/com.ackwrap.service
sudo rm /Library/LaunchDaemons/com.ackwrap.service.plist
sudo rm -rf /Library/Ackwrap /Applications/Ackwrap.app
```

The service data directory is not removed by these commands. Delete `/Library/Application Support/Ackwrap` manually only if you also want to discard subscriptions, nodes, rules, and logs.

## Network repair

Stop the daemon first, then run the standalone repair command:

```sh
sudo launchctl bootout system/com.ackwrap.service
sudo "/Library/Ackwrap/ackwrap" network-repair --force
```

`--force-reset` also disables saved device leak protection and removes its persistent policy. Services stay stopped after repair; load the daemon again when you are ready.

## Troubleshooting

- Startup errors: `sudo launchctl print system/com.ackwrap.service` and `/Library/Logs/Ackwrap.log`.
- App cannot connect: confirm the daemon is running and `http://127.0.0.1:18080` is reachable locally.
- Gatekeeper warning: verify the package source before allowing it in **Privacy & Security**.
