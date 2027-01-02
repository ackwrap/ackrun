# Embedded sing-box Migration and Verification

## Runtime and Platform Support

Ackwrap Server runs sing-box in process. Mixed, TUN, and TUN + Mixed describe inbounds. To roll back, restore the pre-migration application and data backup. OpenWrt IPKs target `x86_64` and `aarch64_generic`. Windows and macOS local proxying and mesh networking require platform-specific adapter, routing, and firewall verification.

| Feature | Windows | macOS | OpenWrt |
| --- | --- | --- | --- |
| Local TUN and automatic routes | Wintun | utun | Linux TUN and nftables auto-redirect |
| Strict routing | Windows 10 and later use per-instance WFP rules to block ordinary DNS outside TUN | No equivalent local system protection in this mode | sing-box strict routing |
| Optional persistent local traffic protection | WFP | PF anchor with fixed-IP proxy upstreams and a verifiable system entry | Router device protection |
| Interface exclusions, LAN device rules, device DNS redirection, and persistent device protection | Router-only | Router-only | Enabled according to nftables and system capabilities |
| System DNS | Configure and verify Wintun DNS | Temporarily register the embedded TUN DNS resolver | dnsmasq takeover and restoration |

`GET /api/v1/runtime/network` checks active TUN interfaces and IPv4/IPv6 addresses. Its `system_dns` field checks Wintun DNS on Windows and the default resolver on macOS. macOS registers a session-scoped resolver after confirming a TUN DNS response in automatic route mode. Stopping the core or exiting clears it. Disabling TUN DNS, setting `dns_address`, or using a `type: local` upstream preserves the system resolver. Test firewall behavior, routes, and traffic separately. See the [pinned TUN configuration](https://github.com/sagernet/sing-box/blob/v1.14.12/docs/configuration/inbound/tun.md) and [Apple SystemConfiguration](https://developer.apple.com/documentation/systemconfiguration/scdynamicstoreaddtemporaryvalue(_:_:_:)).

Manage local protection through `GET/PUT /api/v1/settings/local-traffic-protection`. Writes require a loopback request. Protection persists through reloads, restarts, and crashes until TUN is verified or the user explicitly stops the core or disables protection. LAN exceptions cover private, link-local, and discovery addresses, excluding FakeIP and ordinary DNS ports. Windows permits the backend's upstream connections. macOS permits only configured proxy upstreams and rejects enabling protection if PF cannot be verified. On macOS, persistence applies during the same system boot. If the backend cannot start, run `ackwrap network-repair --force-reset` with the same data directory to release protection.

## Migration Boundaries

1. The SSR prototype at `60829f6` verified protocol registration and UDP domain handling. Production links the full patch stack.
2. The [build script](scripts/embedded-core.py) archives upstream `68c269c` (`v1.14.12`) and applies [the patch series](../core/patches/series) in a temporary directory. The Go workspace inherits the `sing-vmess` replacement. The fork includes the pinned upstream VMess fixes and adds cancellable VLESS encryption handshakes. Local, CI, and OpenWrt builds use this entry point.
3. [Core lifecycle](internal/service/singbox.go) uses `Box.Start/Close`. Validation and startup use the same candidate bytes. Safe startup failures restore the old instance and preserve the active file. Readiness requires network ownership, enabled DNS takeover, and node exposure synchronization. Connections can be interrupted during reload.
4. REST and WebSocket paths remain compatible. Runtime reports `core_mode: embedded` and instance uptime. Traffic counters and logs come from the instance. The legacy installation GET returns the pinned version and POST returns HTTP 409. Old data and binaries are retained.
5. Library validation covers generated, active, and protected configurations. Geo SRS compilation, validation, and `geoip-private` decompilation run in process. Candidate validation opens no listeners or TUN interface. SRS replacement follows successful validation.
6. Linux, Windows, and macOS hold an instance lock per data directory for route ownership, DNS takeover, and protection. Offline repair, including `--force`, rejects a live owner. If failed TUN startup leaves cleanup unverified, exit Ackwrap and inspect the network before restarting or repairing it. Use the original data directory.

See the [runtime bridge migration](EMBEDDED-RUNTIME-MIGRATION.md) for the former loopback calls and verification results.

## Updates, Configuration, and Recovery

Only official IPKs for the running architecture marked `ackwrap-embedded-v1` are eligible for online updates. Ackwrap verifies size, SHA-256, version, architecture, and `X-Ackwrap-Runtime` before installation. Manual rollback restores the old configuration and database. Core and application logs have separate views and clear operations. Core `level` reflects actual severity. The `source` stdout and stderr values remain for compatibility.

Rule, strategy, DNS and node changes are validated and applied automatically. Changes to fixed device exits, device rule precedence, direct allowlists or protection scope require confirmation. A changed Geo source triggers revalidation. Managed rule subscriptions use a content digest so that a changed payload with the same subscription ID refreshes the core cache. A stopped core stays stopped and uses the approved configuration on its next start. The service batches edits for 1.2 seconds and validates a temporary file. With unchanged listeners, network ownership and protection, it stages new outbounds, groups, route rules, rule sets, DNS servers and Hosts in one policy. A failed preparation or snapshot write leaves the old policy serving traffic. New connections and DNS queries use the published revision. Old sessions retain their policy until they close, except for reviewed device changes. A MAC policy change retires all sessions on the shared MAC listeners. FakeIP mappings survive compatible updates.

A candidate may download rules for validation. It starts periodic refreshes and URL tests and writes the shared rule cache only after publication. Retirement cancels those jobs immediately and prevents late history or cache updates while existing connections drain. Interface changes notify and reset one pinned policy. Reference tracking includes permanent and per-policy HTTP clients. Changing a selector resets both connection pools.

Fixed-exit review covers the selected node and its transitive detours, including group members and defaults. A changed relay requires confirmation even if the tag is unchanged. Missing or cyclic dependencies block publication.

Session ownership includes tracked TUN forwarding and ICMP flows. A flow awaiting attachment must still match the active policy. Each generation owns its DNS cache namespace and rule-set HTTP clients. Permanent services resolve detours and DNS against the current generation. An obsolete probe cannot replace current health results. Publication resynchronizes exposed ports and removes bindings to absent or disabled nodes. A failed resync reports `exposure_sync`, or `post_sync` if the dnsmasq flush also failed. Retrying unchanged policy only repeats pending work and reports `hot` on success. Persistent dialers retain their policy until the connection closes. An interrupted health check cancels the rest of the batch and skips saving partial results.

A change to a listener, TUN routes or exclusions, endpoint, FakeIP pool (including an implicit tag) or protection scope can require a restart. When TUN holds address sets, replacing the policy requires a reviewed restart even if the set tags are unchanged. Adding a WiFi dependency without a running monitor also requires restart approval, including a dependency discovered while loading a rule set. Removing it can reuse the running monitor. The service includes `changes.restart` in a fresh review and binds restart permission to the exact revision. A failed live update never triggers a background restart. A successful running update reports `applied` as `hot`, `unchanged` or `restart`.

When the core is running and restart is the only pending change, **Restart core** (`POST /api/v1/core/restart`) revalidates and applies that exact revision in one restart. If the core has stopped, the request fails without consuming the review, rearming paused local protection or installing a transition guard. A changed revision requires a fresh review. Device policy, protection, recovery, replacement and proxy mode reviews still require explicit confirmation. Restarting with one of those reviews outstanding uses the applied snapshot and keeps the review pending. Scheduled restarts and crash recovery do not approve pending changes.

Saving a verified generation selects it for the next manual start. A preview alone leaves startup unchanged. The saved manifest identifies each save so that an unchanged selection preserves later automatic updates. If device policy changes, `POST /api/v1/core/start` returns `409 CONFIG_CONFIRMATION_REQUIRED` and leaves the core stopped. Confirm the selected revision, then start the core. A successful start rechecks outstanding configuration reviews against the applied revision. Scheduled restart and crash recovery continue to use the approved snapshot.

GET `/api/v1/config/reconcile` returns the latest status. POST an empty object to retry a failure or the reviewed `revision` to confirm. A changed revision requires a new review. Manual reloads and database changes have separate approvals. Check the returned status for a second review. A mode change that would remove or restore device rules requires approval before the mode is saved. Persistent protection continues to require Rule mode.

Dual-stack TUN startup checks local IPv6 socket support and the applicable new-interface policy. An IPv4-only uplink alone does not disable IPv6. Where IPv6 is disabled, only the runtime TUN address list changes. Windows uses strict routing. Linux installs and verifies `inet ackwrap_tun_ipv6` to block local and forwarded IPv6 egress while the managed TUN runs on IPv4. A conflicting table, potentially overlapping flow offload or unavailable protection blocks startup. Manual stop or a ready replacement releases the temporary guard. The saved file and recovery snapshot retain both families.

On OpenWrt, an in-place update keeps verified dnsmasq forwarding and clears its cache after publication. If the cache signal fails, `error: dns_flush` means the new policy is already active. Retry to clear the cache. An approved restart can also preserve forwarding when both configurations use the same managed DNS listener. In that case the replacement resolver must answer before the cache is cleared. Manual stop restores dnsmasq. During a protection transition, block both old and new sources until instance, DNS, and network readiness are verified. Applying a configuration without device rules requires explicitly disabling protection first.

Upgrade preserves the configuration. If an old file cannot be verified against persistent protection and managed policy, blocking stays active until the user generates, saves, and reloads a configuration. Verified legacy process defaults and equivalent managed rule URLs are accepted as written. For a verified legacy policy, automatic generation recovers the TUN addresses and Mixed listener from the applied file. A missing or corrupt recovery snapshot blocks automatic application. To recover, explicitly reload a verified selection and review the recovery warning. New TUN loop prevention matches Ackwrap and its executable name. User-added process exclusions and device/DNS precedence are preserved. The upstream nftables table is still named `inet sing-box`.

- procd supervises `/usr/bin/ackwrap` and retries after five seconds following an abnormal exit. Explicit service stop and forced LuCI repair prevent respawn.
- Within one boot, recovery uses the last confirmed run intent and the applied snapshot. After reboot, it follows the autostart setting. Missing, corrupt, or incompatible snapshots leave protected traffic blocked. Online updates use the same intent. Old update markers without a boot identifier are cleaned up.
- procd checks a local ubus heartbeat every 10 seconds. After 120 seconds without a heartbeat it requests termination, followed by forced exit after 15 more seconds. Configuration failures, unreachable upstreams, and failed latency probes are outside this watchdog.
- Recovery verifies persistent blocking before cleaning stale TUN or DNS state. Transition blocks stay in place until readiness. Verify actual IPv4, IPv6, and DNS forwarding from LAN clients in addition to local runtime status.
- Protection checks inspect the flowtable inventory and owned nftables tables. Query errors, overlapping offload, and abnormal table content block startup or transitions. dnsmasq takeover requires a valid local DNS reply. Individual probes wait up to five seconds within the existing startup budget.

## Build Tags and VPN Compatibility

Base tags are `with_acme`, `with_clash_api`, `with_dhcp`, `with_gvisor`, `with_quic`, `with_utls`, and `with_wireguard`. Generated TUN uses `stack: system`. Userspace WireGuard uses gVisor.

Desktop and mobile builds add `with_naive_outbound`. Windows and Linux desktop builds also use `with_purego` and bundle the pinned Cronet shared library. Keep the DLL or SO beside the executable for standalone builds. Android and macOS link Cronet during the Go build. On iOS, Xcode links `libcronet.a` alongside `libackwrap.a`. Use `--desktop` for local desktop development. The base development profile omits Cronet.

OpenWrt adds `with_musl,with_naive_outbound,with_openconnect,with_openvpn,with_tailscale,netgo,osusergo`. Use Clang 20, LLD 20, and the matching OpenWrt 23.05.5 musl sysroot. Cronet is statically linked on both architectures. LLD 18 can link a binary with broken Cronet relocations, so also run a loopback test.

[NaiveProxy](https://github.com/SagerNet/sing-box/blob/v1.14.12/docs/configuration/outbound/naive.md) requires normal TLS certificate verification and does not support plaintext, custom ALPN, uTLS, or certificate and public-key SHA-256 pinning through Cronet. Ackwrap rejects incompatible pinning during validation.

Existing configurations can use sing-box OpenVPN clients and servers, OpenConnect clients, and Tailscale endpoints. Import formats are unchanged. Tailscale `ssh_server`, OpenConnect `wrapper_path`, endpoint `netns` or `protect_path`, `experimental.debug`, custom namespaces, system proxy takeover, and NTP writes to the system clock are rejected. CCM, OCM, Cloudflared, and USB/IP are outside the packaged VPN feature set. Validate custom configurations before upgrading. Review GPLv3 combined distribution, corresponding source, and notices including Cronet before redistribution.

## AckTier on OpenWrt, Linux, Windows, and macOS

The OpenWrt package installs `kmod-tun` and `ip-full`. On other Linux installations, provide `/dev/net/tun`, nftables with FIB lookup support, and root or `CAP_NET_ADMIN` permissions. Run Ackwrap as administrator on Windows with the matching `wintun.dll` beside the executable, or as root on macOS. Call `POST /api/v1/acktier/start` with a controller address and enrollment key.

```json
{
  "server_url": "https://control.example.com",
  "auth_key": "replace-with-your-join-key"
}
```

Use `GET /api/v1/acktier` to view status and the adapter, and `POST /api/v1/acktier/stop` to stop mesh networking. Mode switches reconnect with the identity in `.acktier-state.json`. After a restart, Ackwrap restores a previously active center or P2P profile independently of sing-box. A missing proxy node, rejected configuration or slow core startup does not gate the mesh. Manual mesh stop clears the saved intent. Backend shutdown preserves it. Both services still require a running Ackwrap process. Optional start fields include `hostname`, `udp_listen`, and `owner_trust_file`.

- AckTier reports `standalone` and uses its own OS adapter in every proxy mode. Linux and Windows name it `acktier` and macOS assigns a separate `utunN`.
- Restarting, stopping, or switching modes in sing-box leaves the AckTier session and adapter running. Stop the mesh through the AckTier API. Shutting down Ackwrap closes both services.
- sing-box excludes the legacy AckTier overlay prefixes. On Linux, it also bypasses traffic arriving from `acktier` or routed through it, including custom member addresses. The Linux adapter installs assigned host addresses and routes to authorized member addresses; it rejects conflicts with existing routes. Host firewall policy still controls which local services accept peer connections. Advertised subnet routes and system MagicDNS are not installed.

## Local Verification

Use Go 1.27.4+, Python 3.10+, Git, and Node.js 22. Run from the repository root with temporary data and synthetic peers.

```sh
git submodule update --init -- sing-box acktier
npm --prefix frontend ci
npm --prefix frontend run build
python backend/scripts/embedded-core.py build ./...
python backend/scripts/embedded-core.py test ./...
python backend/scripts/embedded-core.py vet ./...
python backend/scripts/embedded-core.py test ./internal/application ./internal/service -run '^TestEmbedded' -race -count=10
```

The tests use loopback and require TCP `9097` to be free. Run port-sharing cases serially. Omit `-race` if its toolchain is unavailable. `TestEmbeddedApplicationLifecycle` exercises API and WebSocket forwarding, readiness, logs, node exposure, rollback, and shutdown. `TestEmbeddedGeneratedInboundModes` validates all inbound modes. `TestEmbeddedLibraryConstructsTUNWithoutStartingIt` constructs and closes options without opening TUN. Fault injection covers TUN startup, failed close, and active-file changes during reload. `TestEmbeddedLibrarySSRDomainUDP` covers SSR UDP domains and `udp_connect`. `TestEmbeddedGeoRuleSetRoundTrip` uses local fixtures. `ACKWRAP_SINGBOX_114_BIN` is only for optional legacy comparison.

Build local packages on x86_64 Linux with the [OpenWrt toolchain](../openwrt/README.md#build-locally). Run the amd64 checks before building ARM64.

### Local backend artifacts

`python build.py --target windows|linux|macos --arch amd64|arm64 --version <version>` builds a standalone backend with the embedded WebUI and the same pinned core as the repository's native build profile. Before starting it for a local desktop client, set `ACKWRAP_LISTEN_ADDR=127.0.0.1:18080`, `ACKWRAP_API_TOKEN` and `ACKWRAP_DATA_DIR`. Windows TUN requires the matching Wintun DLL and administrator rights; Linux TUN requires `/dev/net/tun` and network administration privileges; macOS TUN requires privileges to configure `utun` and routes. This build does not install a system service or modify system proxy settings.

`python build.py --target android --arch arm64` uses `ANDROID_NDK_HOME` and targets API 24 or later. `python build.py --target ios --arch arm64` uses Xcode and the iPhoneOS SDK. Both output a library and its C header. `AckwrapStartVPNBackend` accepts the private data directory and native VPN callbacks and returns the loopback endpoint, session token and version or an error. The native host authorizes the VPN before calling `AckwrapConnectVPN`. `AckwrapDisconnectVPN` stops the core; `AckwrapStop` also shuts down the management server and store. Release each returned string with `AckwrapFreeString`. The `AckwrapStart` compatibility entry point hosts Mixed without a system VPN. See [mobile builds](../mobile/README.md) for the installable native hosts.

```sh
python build.py --arch amd64 --version 0.0.0-embedded-naive --output-dir ./dist/embedded-naive --checks
python build.py --arch arm64 --version 0.0.0-embedded-naive --output-dir ./dist/embedded-naive
```

`TestEmbeddedNaiveProxy` runs with `with_naive_outbound`. It validates all inbound modes, runs Mixed against a local TLS/HTTP/2 peer, and checks that rejected credentials cannot reach the fixture after reload. From `backend/`, run `python scripts/embedded-core.py --desktop test -run '^TestEmbeddedNaiveProxy$' ./internal/application` to exercise the desktop build.

## Recorded Results

- **November 25, 2026 baseline before Cronet.** Windows amd64 with Go 1.26.5 passed backend build, test, vet, and ten race runs. Ubuntu 24.04 WSL with `CGO_ENABLED=0` passed embedded and startup guard tests. Frontend build and 13 network repair checks passed. Both IPKs passed archive, static ELF, architecture, version, permissions, and embedded module checks. Packages measured about 22.9 and 20.9 MiB, with unpacked binaries of 65.2 and 60.9 MiB. This stage did not install IPKs or run a release workflow.
- **NaiveProxy.** Native x86_64 and Cortex-A53 QEMU userspace ARM64 passed synthetic TLS/HTTP/2 Mixed forwarding and credential rejection. TUN modes passed configuration validation. OpenWrt backend checks, frontend build, repair tests, and static workflow checks passed. Locally unpacked binaries reported sing-box 1.14.4 and Cronet 150.0.7871.63. Packages measured 27.8 and 25.5 MiB, with binaries of 75.6 and 71.0 MiB. Later tests covered protocols omitted from this stage.
- **WebUI.** Chromium desktop dark and 390 px mobile light mock-backed tests covered configuration state, inbound modes, lifecycle failures, package updates, protection confirmations and failures, exclusions, draft edits, autostart, Geo settings, and navigation. Build and formatting checks passed. Earlier IPKs did not include these WebUI changes.
- **Wrapper removal.** Five patches replayed against official `c005f353` with the same order and contents as wrapper `956d2f87`. Core dependency files stayed unchanged. Windows and WSL checks passed. The two `0.0.0-in-tree-core` IPKs measured 27.8 and 25.6 MiB and passed static inspection.
- **OpenWrt Docker, step 4.** An isolated OpenWrt 24.10.5 x86_64 gateway retained configuration, subscriptions, and authentication on upgrade. Tests covered Mixed, TUN, TUN + Mixed, dual-stack forwarding, dnsmasq takeover and restoration, cached FakeIP mappings, management with the Clash listener disabled, and device drafts. Stop and SIGKILL recovery preserved blocking, and forced reset released it. Restoring the old package, configuration, and database recovered management and Mixed forwarding. ARM64 passed build and archive inspection for this stage.
- **VPN and protocols.** Both architectures installed and ran under procd in isolated OpenWrt 24.10.5 environments. ARM64 used QEMU TCG with the official guest kernel and seven signature-verified feeds. Tests covered OpenVPN 2.6, ocserv 1.3, dual-stack Headscale/Tailscale and WireGuard, NaiveProxy HTTP/3, Xray VLESS encryption, exit IP without Clash listening, and separate authenticated Clash probes. x86_64 additionally covered the embedded OpenVPN server, Tailscale restart, incorrect OpenConnect credentials, ECH, UDP over TCP v2, and pinning acceptance and rejection. Probe destinations were fixture-local. After a slow full nftables inspection blocked ARM64 readiness, `0.0.0-stage6.vpn.2-1` passed TUN mode transitions and repair checks while retaining full protection checks when enabled. x86_64 preserved an unrelated same-named protection table.
- **Single-process loop prevention.** `0.0.0-stage7.process-rules-1` upgraded on x86_64. Ackwrap became the only default process exclusion, while explicit sing-box exclusions still worked. Dual-stack device policy and DNS took precedence. Stop, restart, and preserved rules were verified. Both architectures passed static checks.
- **Recovery and update checks.** `0.0.0-stage8.recovery.5-1` passed archive, ELF, and update marker checks on both architectures. x86_64 recovered the applied snapshot after seven SIGKILLs and a SIGSTOP watchdog test. The package watchdog remains at 120 seconds. Protected IPv4, IPv6, and DNS stayed blocked during failures, manual stop, or missing snapshots. Simulated reboot respected autostart. ARM64 used three isolated QEMU guests for gateway, LAN, and synthetic WAN. TUN + Mixed, dnsmasq, SIGKILL, manual stop, and forced repair preserved protection. Restoring the previous packages and SQLite snapshots recovered authenticated management and forwarding.

These stages used isolated fixtures and temporary keys. Final OpenWrt backend checks, targeted race tests, frontend builds, and desktop/mobile status tests passed. Physical offload, power loss, and real-peer acceptance remain open.

## Environment Acceptance

Record target architecture and kernel, permitted network and failure tests, an independent management path, and recoverable backups. Use synthetic nodes and a separate copy of old data for upgrades and rollback. Record the Ackwrap commit, `go version -m`, upstream pin, privileges, redacted network state, logs, and rollback results.

| Environment | Preparation and acceptance |
| --- | --- |
| OpenWrt Docker | Use an authorized isolated container with matching architecture, TUN, nftables, procd, opkg, fw4, and dnsmasq. Avoid host networking, privileged mode, and host configuration mounts. Check IPK installation, lifecycle, upgrades, all inbound modes, NaiveProxy, auto-redirect, DNS, exposure, authentication, recovery, and repair rejection while live. |
| OpenWrt router | Use a separate device, serial or alternate management, dual-stack LAN, backups, and matching current and previous packages. Check forwarding, FakeIP and redir-host, dnsmasq, fw4, offload, process failure, power loss, leak prevention, and management availability. |
| Patches and performance | Use synthetic SSR, VLESS encryption, pinning, outbound, latency, and exit-IP peers plus redacted Geo fixtures. Measure cold startup, interruption, memory, CPU, package size, ports, handles, and goroutines across repeated lifecycle changes. |

For offline recovery, stop supervision, verify that Ackwrap and the embedded instance have exited, and inspect ownership via the alternate management path. Use the matching `network-repair` tool and preserve live lock files. Before upgrading, stop old services, back up configuration, database, UCI, and persistent policy, and keep the old package available. Roll back the whole application and snapshot. Verify DNS, LAN proxying, and protection before removing temporary blocks.
