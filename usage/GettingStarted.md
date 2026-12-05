# Getting Started

## Prerequisites

- A supported platform: OpenWrt, Windows, Linux, or macOS.
- Access to the Ackwrap console for your platform.
- Access to GitHub Releases (or a local build), your subscription URLs, or node definitions ready to import.
- The privileges required by your platform for the service, TUN, and firewall changes.

The recommended minimum is one CPU core, 512 MB of RAM, and about 100 MB of free storage. Allow additional space for rule caches and Geo databases.

Platform-specific requirements (nftables, TUN kernel modules, Wintun, launchd, and packaging tools) are in the [installation guides](../install/README.md).

## Install Ackwrap

Choose the guide for your platform:

- [OpenWrt](../install/openwrt.md) — install the IPK and open the console from LuCI.
- [Windows](../install/windows.md) — run the installer and connect the desktop app.
- [Linux](../install/linux.md) — install the deb or rpm and start the systemd unit.
- [macOS](../install/macos.md) — install the pkg and open the app.

Every package bundles the backend and the embedded sing-box core. You do not need a separate sing-box installation.

### OpenWrt quick install

```sh
opkg install ./ackwrap_<version>-1_<arch>.ipk
```

In LuCI, open **Services > Ackwrap** to enable or disable the service, set its listen port, view or regenerate the API token, configure the data directory and logging, or select **Open Web Interface**.

## First Access

1. Start the Ackwrap service.
2. Open the service address in a browser.
3. If the browser prompts for an API token, enter the token configured on the server.
4. Open the control panel to check the embedded core's version and status.

After successful authentication, the browser holds the session in an `HttpOnly` cookie. Keep the token out of script-readable storage and limit it to authorized users.

## Secure Remote Access

Binding to `127.0.0.1` restricts access to the local machine by default.

To allow access from another device, use these settings.

- Set `ACKWRAP_LISTEN_ADDR` to the required address and port.
- Set `ACKWRAP_API_TOKEN` to a long, randomly generated token.
- Prefer a VPN, SSH tunnel, or HTTPS reverse proxy.
- Keep the management, Mixed proxy, and Clash API ports off the public internet.

## Next Steps

Open the [Control Panel](ControlPanel.md) and generate the default configuration. Every package supplies the embedded sing-box core.
