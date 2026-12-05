<p align="center">
  <strong>English</strong> &middot; <a href="./ConfigurationAndMonitoring.zh-CN.md">简体中文</a>
</p>

# 6. Configuration Generation & Logs

Turn your subscriptions, rules, and DNS settings into a validated `sing-box` config here, and inspect live Core & App logs when troubleshooting.

---

## Configuration Generation (`Config generation`)

![Ackwrap config generation view](../image/web-config.png)

> Light theme preview: [Light theme screenshot](../image/web-config-light.png)

### Generation Parameters Table

| Parameter | Default | Purpose & Recommendation |
| --- | --- | --- |
| **Default Outbound** | `direct` / `proxy` | Matches your fallback routing policy |
| **Log Level** | `info` | Keep `info` daily; switch to `debug` or `trace` briefly while debugging |
| **Mixed Listening Address** | `0.0.0.0` | Allows LAN devices to use your Mixed port. *Security tip: change to `127.0.0.1` or enable Mixed Auth on untrusted networks!* |
| **Mixed Listening Port** | `7890` | Local HTTP/SOCKS5 port; change if occupied |
| **TUN IPv4 / IPv6 Address** | `172.31.255.1/30`, `fdfe:dcba:9875::1/126` | Virtual interface CIDRs (avoid LAN/Docker/VPN conflicts) |

### Validation, Module Previews & Activation Loop

1. Opening this page writes a candidate to `config.tmp.json` and validates it directly with the embedded `sing-box` core.
2. Saving unlocks only when **Validation passed** turns green; if **Validation failed** appears, the exact error is shown **without touching your running configuration**.
3. Expand any of the **9 module cards** (`Logs`, `Inbound`, `Outbounds / Proxy Groups`, `Endpoints`, `Routes`, `Rule Sets`, `DNS`, `NTP`, `Experimental Functions`) or click **Preview Final Profile** to inspect/copy full JSON.
4. Click **Save the current generation** (e.g. `config.json`) — Ackwrap automatically keeps a daily backup under `config/backup/` — then go to **[Control Panel](ControlPanel.md) → Reload Configuration** to activate.

> **Desktop Extras**: Desktop's Configuration page also embeds a **Config File Switcher** and **Backup / Restore** dialog directly on the page.

---

## Logs (`Logs`)

![Ackwrap logs view](../image/web-logs.png)

> Light theme preview: [Light theme screenshot](../image/web-logs-light.png)

| Tab | What It Shows | When to Check |
| --- | --- | --- |
| **Core Logs (`#core`)** | Live `sing-box` connections, rule hits, DNS lookups, and TLS/handshake errors (`All / trace / debug / info / warn / error / fatal / panic`) | A site won't load, a node fails TLS/REALITY, or a rule didn't match |
| **App Logs (`#tool`)** | Ackwrap backend subscription syncs, scheduled jobs, validation runs, and core lifecycle (`All / info / error`) | Sync errors, config validation failures, or background reconciles |

- Streams via WebSocket (retains **1,000 lines** per tab); **Following** auto-scrolls and pauses automatically when you scroll up or select text.
- **Quick error clues**: `invalid public_key` → disable/fix that node; `address already in use` → port conflict (`7890` / `9090`); TLS timeout → check NTP clock sync in [Settings → General](Settings.md#1-general-general).

---

<p align="center">
  <a href="./RulesAndDns.md">&larr; Prev: 5. Routing Rules &amp; DNS</a> &middot;
  <a href="./UsageGuide.md">Index</a> &middot;
  <a href="./Settings.md">Next: 7. Settings &rarr;</a>
</p>
