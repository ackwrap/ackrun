<p align="center">
  <strong>English</strong> &middot; <a href="./ConfigurationAndMonitoring.zh-CN.md">简体中文</a>
</p>

# 6. Configuration Generation & Logs

Rule, strategy, DNS and node changes are validated and applied automatically. Changes to fixed device exits, direct allowlists or protection scope require confirmation. A stopped core stays stopped and uses the approved configuration on its next start. Use **Config generation** for manual previews and file management.

---

## Configuration Generation (`Config generation`)

![Ackwrap config generation view](../image/web-config.png)

> Light theme preview: [Light theme screenshot](../image/web-config-light.png)

### Generation Parameters Table

| Parameter | Default | Purpose & Recommendation |
| --- | --- | --- |
| **Default Outbound** | `direct` / `proxy` | Matches your fallback routing policy |
| **Log Level** | `info` | Keep `info` for normal operation; switch to `debug` or `trace` temporarily when troubleshooting |
| **Mixed Listening Address** | `0.0.0.0` | Allows LAN devices to reach the Mixed port. Change to `127.0.0.1` or enable Mixed Authentication if the host is exposed to untrusted networks. |
| **Mixed Listening Port** | `7890` | Local HTTP/SOCKS5 port; change if occupied by another service |
| **TUN IPv4 / IPv6 Address** | `172.31.255.1/30`, `fdfe:dcba:9875::1/126` | Virtual interface CIDRs (avoid conflicts with existing LAN, Docker, or VPN subnets) |

### Validation, Module Previews & Activation Loop

1. Opening this page writes a candidate to `config.tmp.json` and validates it directly with the embedded `sing-box` core.
2. Saving is enabled only when **Validation passed** turns green; if **Validation failed** appears, the exact error is displayed **without altering your active configuration**.
3. Expand any of the **9 module cards** (`Logs`, `Inbound`, `Outbounds / Proxy Groups`, `Endpoints`, `Routes`, `Rule Sets`, `DNS`, `NTP`, `Experimental Functions`) or click **Preview Final Profile** to inspect or copy full JSON.
4. Click **Save the current generation** (e.g., `config.json`). Ackwrap saves a daily backup under `config/backup/`. In the **[Control Panel](ControlPanel.md)**, start the stopped core to use the saved configuration or reload a running core. Generating a preview alone leaves startup unchanged.
5. If device exits, direct allowlists or protection scope changed, review and confirm the change first. A stopped core stays stopped until you start it.

If the system disables IPv6, Ackwrap keeps both addresses in the saved file and starts the TUN with IPv4. On Linux it blocks direct IPv6 egress for local and forwarded traffic. Startup fails if this protection cannot be enabled. System IPv6 settings stay unchanged.

> **Desktop Extras**: The Desktop Configuration page also provides a **Config File Switcher** and **Backup / Restore** dialog directly on the page.

---

## Logs (`Logs`)

![Ackwrap logs view](../image/web-logs.png)

> Light theme preview: [Light theme screenshot](../image/web-logs-light.png)

| Tab | Contents | Typical Use Case |
| --- | --- | --- |
| **Core Logs (`#core`)** | Live `sing-box` inbound, outbound, routing, and DNS logs (`All / trace / debug / info / warn / error / fatal / panic`) | Diagnosing unreachable targets, TLS/REALITY errors, or unexpected rule matches |
| **App Logs (`#tool`)** | Ackwrap backend subscription syncs, scheduled tasks, validation runs, and core lifecycle (`All / info / error`) | Checking sync failures, validation errors, or background reconciles |

- Streams via WebSocket (buffers up to **1,000 lines** per tab); **Following** auto-scrolls and pauses automatically when scrolling up or selecting text.
- **Common error indicators**: `invalid public_key` indicates malformed node parameters; `address already in use` indicates a port conflict (`7890` or `9090`); TLS timeouts often point to system clock drift under [Settings → General](Settings.md#1-general-general).

---

<p align="center">
  <a href="./RulesAndDns.md">&larr; Prev: 5. Routing Rules &amp; DNS</a> &middot;
  <a href="./UsageGuide.md">Index</a> &middot;
  <a href="./Settings.md">Next: 7. Settings &rarr;</a>
</p>
