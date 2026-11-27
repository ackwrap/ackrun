# Getting Started

## Prerequisites

- An OpenWrt device with fw4/nftables and TUN support.
- Access to the Ackwrap web interface.
- Access to GitHub Releases and your subscription URLs, or node definitions ready to import.
- Administrative or root privileges and permission to create a TUN interface when using TUN mode.
- An OpenWrt device configured as the LAN clients' default gateway and DNS server when using transparent proxying.

The recommended minimum is one CPU core, 512 MB of RAM, and about 100 MB of free storage. Allow additional space for rule caches and Geo databases.

## Install Ackwrap

### OpenWrt

The Ackwrap IPK includes the web interface, backend, and sing-box core. Upload the IPK through LuCI or install it over SSH.

```sh
opkg install ./ackwrap_<version>-1_<arch>.ipk
```

In LuCI, open **Services > Ackwrap** to enable or disable the service, set its listen port, view or regenerate the API token, configure the data directory and logging, or select **Open Web Interface**.

The default data directory is `/etc/ackwrap`. Keep its `ackwrap.db` database and its `config`, `rules`, and `geo` directories.

The first installation generates an API token. Launching the web interface through LuCI authenticates the same-host session automatically. Keep the token out of the URL.

Before using TUN for transparent proxying on OpenWrt, check these requirements.

- `/dev/net/tun` exists.
- OpenWrt uses fw4/nftables.
- `kmod-nfnetlink-queue` and `kmod-nft-queue` match the running kernel.
- IPv4 forwarding is enabled. Enable IPv6 forwarding if you proxy IPv6 traffic.
- The management and proxy ports are restricted to trusted networks such as the LAN.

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

Open the [Control Panel](ControlPanel.md) and generate the default configuration. The IPK already supplies sing-box.
