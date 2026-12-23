# Ackwrap OpenWrt packages

## Build locally

Use an x86_64 Linux build host (WSL is fine) with Go 1.27.4+, Python 3.10+,
Node.js 22, Git, Clang 20 and LLD 20 (`clang-20`, `lld-20`), `curl`, `tar` with
xz support, `sha256sum`, and `readelf` (binutils). Initialize the `sing-box`
and `acktier` submodules.

```sh
git submodule update --init -- sing-box acktier
python build.py --arch amd64
python build.py --arch arm64
```

Local OpenWrt builds compile and package without running backend checks. Add
`--checks` to run backend build, test, and vet before packaging.

The build verifies the SHA-256 of the pinned OpenWrt musl toolchain before
extracting it. Both architectures include NaiveProxy outbound via statically
linked Cronet, plus OpenVPN, OpenConnect and Tailscale endpoints for native
sing-box configuration files. The package `ackwrap_<version>-1_<arch>.ipk` installs one Ackwrap
binary with the UI and patched sing-box linked in, UCI defaults, procd, LuCI
and iStoreOS metadata. It does not need a separate `sing-box` or `libcronet.so`.
See the [embedded-core acceptance checklist](../backend/EMBEDDED-CORE.md) for
upgrade prerequisites and test limits.

## Upgrading routers with device protection

The WebUI can discover 1.6.6 from 1.6.5. The installed updater controls the
first upgrade. Versions 1.6.4 and 1.6.5 request a forced reinstall, which
can remove the firewall include before the old service finishes shutting
down. Routers with persistent device protection may show a cleanup error
during that transition. On those routers, schedule a maintenance window,
keep local management access and use a normal `opkg install` of the verified
newer IPK to avoid the forced reinstall. Do not uninstall the current package
first or pass `--force-reinstall`.

On a normal upgrade the incoming package's `preinst` waits up to 20 seconds for the old daemon
after its stop request. If shutdown times out, the upgrade aborts before
replacing the old files. Check the service log and protection status before
retrying. Verify the installed version, core readiness and device protection
after the upgrade. Run `python3 -m unittest openwrt.tests.test_upgrade` from
the repository root to exercise the package hooks with a simulated daemon.

## Network and service management

In the Ackwrap WebUI, open **Mesh networking** and enter the control center
URL. To request approval without an enrollment code, import the owner's
public trust JSON, leave the code blank, and select **Submit join request**.
The center must support keyless requests. After the owner approves the device,
select **Start networking** again. Enrollment codes still work; plain codes
can be used together with the owner's public trust JSON.
The embedded client includes Overview, Peers, Policy & ACL, Diagnostics,
Settings, and Logs. In a trusted-node network, the paired router can review
requests under **Policy & ACL > Members**. Delegated center management is also
available when configured. Settings do not store enrollment codes.
Ackwrap runs its own node and keeps its identity under the data directory;
you do not need to install `luci-app-acktier` or `acktierd`. Mesh networking
resumes when Ackwrap restarts if it was running. **Stop networking** keeps
it stopped across restarts.

The router keeps its own proxy routing under Ackwrap and cannot select an
AckTier exit node for itself. Other members can use the router as an exit node
when the AckTier center grants it a default route in the signed policy.
Joining does not advertise routes or publish the OpenWrt LAN. Ackwrap does
not change firewall4 zones, forwarding, or NAT for mesh access; firewall4
still controls access to router services.

The sing-box TUN automatically bypasses traffic entering or routed through
`acktier`, including member routes from custom IPv4 and IPv6 address pools.
No manual interface exclusion is required.

The General settings page includes optional device traffic leak protection. It
requires OpenWrt/firewall4, rule-mode TUN routing, enabled device bindings and
disabled flow offload. Existing installations default to off. Stop the core
before toggling protection itself; device rules can be edited while it runs.
The independent `ackwrap_device_protection` nftables table blocks protected
IPv4/IPv6 sources from forwarding outside `tun0` and keeps their DNS redirected
to the device resolver even when the daemon/core stops. Router-local management
remains reachable; independent local proxy services are outside this policy.
An IPv4 entry alone does not cover IPv6. In the device rule editor, use
**Find IPv6 addresses for this device** to look up individual IPv4 addresses
or MACs on the same interface. IPv4 subnets show a coverage warning without
being expanded into a list of clients. If the platform check fails, select
**Retry**. The lookup reads the router's neighbour cache and sends no probes.
It includes `REACHABLE`, `PERMANENT`, `DELAY` and `PROBE` entries and skips
`STALE`, `FAILED` and `INCOMPLETE`. Check the MAC and addresses, then select
**Add IPv6 addresses** to add the missing addresses for that device to the
draft in one step. The lookup results stay open.
Each rule holds up to 128 entries across MACs, IPs and subnets. Review and
apply the draft to activate it.
Avoid binding a downstream router's MAC. IP entries cover only the listed
addresses or ranges. Bind the device's own MAC to cover both address
families as temporary IPv6 addresses change. MAC binding requires device
protection and conflicts with source address bypasses. Traffic entering
an excluded interface bypasses device routing, DNS redirection and protection.
Keep the protected device's LAN interface out of the exclusion list.
The settings panel counts verified IPv4, IPv6 and MAC entries across all rules.

Persistent policy is stored at `/etc/ackwrap-protection/guard.nft`, independently
of the configurable data directory. The package's fw4 `ruleset-pre` include loads
it on boot/reload without the daemon. Enabling verifies both the live nftables
table and the fw4 include. Removing firewall rules manually or stopping/flushing
the system firewall is outside this protection; the UI reports missing rules.
Routine and forced network repair preserve device protection; explicitly disable
the switch or use **Force Reset** to release it. Review and confirm changes to device sources, fixed exits and direct
allowlists in the management panel. Until approval, the previous snapshot and
guard stay in force even after a restart. Ackwrap protects both source sets during a switch and removes
obsolete sources only after readiness. An empty device policy cannot be applied
while protection is enabled.

When sing-box is stopped, `/etc/init.d/ackwrap network_repair` safely restores Ackwrap-owned DNS, route, and firewall state without starting the backend or core.

The LuCI **Network Repair / Force Repair** button runs `/etc/init.d/ackwrap network_repair --force`. It stops Ackwrap (including procd respawn) and its embedded core, and checks for legacy sing-box processes left by an older installation. It then clears the dedicated sing-box nftables table, current/stale fw4 include, reserved policy-rule priorities 9000–9010 and 32768, table 2022, and identifiable redirect tables. Missing, pending, damaged or mismatched network ownership records do not block this mode. Unrelated route tables, main/local routes and other nftables tables remain in place. Repairs continue through independent cleanup steps and report command errors; incomplete repairs retain recovery state for retry. Services stay stopped after repair and can be started again from LuCI.

The adjacent **Force Reset** button runs `/etc/init.d/ackwrap network_repair --force-reset`.
It performs the same forced repair and additionally disables the saved device leak
protection setting, removes its persistent policy (even if damaged), and releases
Ackwrap-owned device protection and DNS redirect tables. Subscriptions, nodes,
device bindings and other settings are retained. Services stay stopped. If the
protection setting cannot be saved, the guard is retained and failure is reported;
retry after fixing the database or storage error. A successful reset remains off
when the daemon starts again, until the user explicitly enables protection.

The standalone equivalents are `ackwrap network-repair --force` and `ackwrap network-repair --force-reset` on Linux. Stop the Ackwrap service first. Even forced repair refuses to touch the network while the embedded instance owns the lock. In offline forced repair, the legacy recovery step terminates any remaining `sing-box` processes before cleanup. Normal startup and non-force repair retain their ownership checks.

LuCI **Save & Apply** commits the settings and explicitly runs `apply_settings`, even when the enabled checkbox has not changed. This starts an enabled service or stops a disabled service and reports the observed process state. **Save** only stages settings. Repair and service-status checks identify `/usr/bin/ackwrap` by its executable path so BusyBox does not mistake the identically named init script for the daemon or kill the repair caller before it returns its result.
