# Install on OpenWrt

The OpenWrt package is a single IPK that contains the Ackwrap binary, the web console, the embedded sing-box core, procd integration, a LuCI page, and iStoreOS metadata. You do not need to install sing-box separately.

## Requirements

- OpenWrt with firewall4 (nftables) and TUN support.
- One of the published architectures:
  - `x86_64` for amd64 routers
  - `aarch64_generic` for arm64 routers
- About 100 MB of free storage for the package, rule caches, and Geo databases.
- Root access over LuCI or SSH.

For TUN transparent proxying, also confirm:

- `/dev/net/tun` exists.
- `kmod-nfnetlink-queue` and `kmod-nft-queue` match the running kernel.
- IPv4 forwarding is enabled; enable IPv6 forwarding if you proxy IPv6 traffic.
- The management port and proxy ports are reachable only from trusted networks.

## Download

Take the IPK for your architecture from [GitHub Releases](https://github.com/ackwrap/ackrun/releases/latest):

| Architecture | File |
|---|---|
| amd64 | `ackwrap_<version>-1_x86_64.ipk` |
| arm64 | `ackwrap_<version>-1_aarch64_generic.ipk` |

## Install

Copy the package to the router and install it:

```sh
scp ackwrap_<version>-1_x86_64.ipk root@192.168.1.1:/tmp/ackwrap.ipk
ssh root@192.168.1.1 'opkg install /tmp/ackwrap.ipk'
```

You can also upload the IPK through **LuCI > System > Software**.

The post-install script applies UCI defaults, registers the LuCI entry, and starts the service.

## First access

1. Open **LuCI > Services > Ackwrap**.
2. Use the launch button to open the web console with an authenticated session.
3. Generate the default configuration from the control panel.

The LuCI page also lets you enable or disable the service, change the listen port, view or regenerate the API token, set the data directory, and choose whether to log.

| Setting | Default |
|---|---|
| Listen port | `8080` |
| Data directory | `/etc/ackwrap` |
| UCI configuration | `/etc/config/ackwrap` |
| Init script | `/etc/init.d/ackwrap` |
| Service user | `root` (needed for TUN and firewall changes) |

Keep `ackwrap.db` and the `config`, `rules`, and `geo` directories under the data directory. The management token is stored in UCI as `ackwrap.main.api_token`.

To give another trusted administrator full access, use **复制管理地址** (Copy management address) beside the launch button. Apply any port or token changes first. The recipient must be able to reach the same router hostname and Ackwrap HTTP port over a trusted network or VPN. The link includes the management token in its URL fragment. The WebUI removes the fragment before signing in. The copied link remains reusable until you change the token and apply the change. Share it privately.

## Service management

```sh
/etc/init.d/ackwrap status
/etc/init.d/ackwrap restart
logread -e ackwrap
```

**Save & Apply** in LuCI commits the settings and applies the service state. **Save** only stages them.

## Upgrade

Install the newer IPK over the existing package:

```sh
opkg install /tmp/ackwrap_<new-version>-1_x86_64.ipk
```

`/etc/config/ackwrap` is a conffile and is preserved. Subscriptions, nodes, rules, and settings remain in the data directory. The embedded core is replaced with the package, so no separate core update is required.

## Recovery and network repair

Use **LuCI > Services > Ackwrap > Network Repair** to restore Ackwrap-owned DNS, routes, and firewall state without starting the backend or core. **Force Repair** also stops procd respawn and removes stale ownership records.

From SSH:

```sh
/etc/init.d/ackwrap network_repair --force
/etc/init.d/ackwrap network_repair --force-reset
```

`--force-reset` also disables saved device leak protection and removes its persistent policy. Services stay stopped after either command; start them again from LuCI.

## Uninstall

```sh
opkg remove ackwrap
```

This stops the service and removes the package files. The data directory (`/etc/ackwrap` by default) is created at runtime and is not removed automatically; delete it only if you also want to discard subscriptions, nodes, rules, and settings.
