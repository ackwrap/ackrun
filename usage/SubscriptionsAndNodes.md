<p align="center">
  <strong>English</strong> &middot; <a href="./SubscriptionsAndNodes.zh-CN.md">简体中文</a>
</p>

# 3. Subscriptions & Node List

Learn how to add remote subscriptions, paste local URIs/configs, check supported protocols, filter out spam notices with regex, test latency, and diagnose exit IPs.

---

## Subscriptions (`Subscriptions`)

![Ackwrap subscriptions view](../image/web-subscriptions.png)

> Light theme preview: [Light theme screenshot](../image/web-subscriptions-light.png)

### Adding & Syncing Remote Subscriptions

Click **`+`** and fill in:

| Field | Purpose | Recommendation |
| --- | --- | --- |
| **Name** | Display label for this source | e.g. `Aurora Relay` |
| **URL** | Remote subscription `https://...` link | Paste cleanly with no trailing spaces |
| **User-Agent** | Sent while fetching the subscription | Keep `clash-meta/2.4.0` unless your provider requires another preset or custom UA |
| **Sync Schedule** | `Off`, `Daily`, `Weekly`, or `Monthly` + time | Pick `Daily` at an off-peak hour |
| **Timeout (sec)** | Request timeout (`5`–`300`s) | Default `60`s (increase to `120`s for huge lists) |

- Click any row's **Node Count** badge to jump straight to that subscription's nodes.
- **Zero-loss error safety**: If a sync fails or returns zero nodes, Ackwrap shows the error message and **preserves your existing nodes**.

---

### Local / Manual Import

When you only have individual share URIs or config snippets, click **Import Local Subscription**:

![Ackwrap local import modal with live preview](../image/web-subscriptions-import.png)

1. Paste into the left box — Ackwrap auto-detects **4 formats**: **sing-box JSON** (`outbounds`/`endpoints` incl. `detour`), **Clash YAML** (`proxies`/`proxy-groups` incl. `dialer-proxy`), **Base64 URI lists**, and **Plain text URI lists** (one URI per line, `#` comments ignored).
2. The right panel parses up to 50 nodes live with inferred flags; click any item's eye icon to inspect **JSON / YAML**.
3. Click **Import** — manual nodes live under **`Local Node Source`** (`manual://local`) and update cleanly by stable UID on re-import.

---

### Supported Protocols (15) & Unsupported Types

| Protocol | URI Scheme | Notes |
| --- | --- | --- |
| `vless` | `vless://` | `none` / `tls` / `reality`, `flow`, and Ackwrap VLESS `encryption` |
| `vmess` | `vmess://` | TCP/WS/gRPC transports & TLS |
| `trojan` | `trojan://` | TLS & transports |
| `shadowsocks` | `ss://` | `udp_over_tcp` & SIP003 plugins |
| `hysteria` / `hysteria2` | `hysteria://`, `hy2://`, `hysteria2://` | Supports port hopping (`server_ports`) |
| `tuic` | `tuic://` | TUIC v5 & congestion control |
| `anytls` | `anytls://` | Modern multiplexed TLS proxy |
| `naive` | `naive://`, `naive+https://`, `naive+http://` | Cronet statically linked on OpenWrt |
| `snell` | `snell://` | Standard Snell support |
| `ssr` | `ssr://` | Embedded core supports UDP domain |
| `wireguard` | `wireguard://`, `wg://` | Also supports sing-box JSON `endpoints` |
| `ssh` | `ssh://` | Defaults port to `22` when omitted |
| `socks` | `socks://`, `socks5://`, `socks4://`, `socks4a://` | Standard SOCKS |
| `http` | `http://`, `https://` | HTTP proxy |

> **Unsupported as remote subscription nodes**: `mieru` (not bundled), `shadowtls` (transport tunnel), `tor`, `openconnect`, `openvpn`, `tailscale`, and internal outbounds (`direct`, `block`, `selector`, etc.).

---

### Recipe: Auto-Strip Info/Spam Rows with Node Filters

In the bottom **Node Filter Rules** section on **Subscriptions**, click **`+ Add Rule`** using Go regex:
- **Target field**: `name` (or `all`, `type`, `server`, `raw`, `raw_json`).
- **Example regex**: `Traffic|Expire|Website|Remaining|Notice|Portal`.
- Enable and sync once — matching notice rows are stripped automatically on every future sync and import.

---

## Node List (`Nodes #nodes`)

![Ackwrap node list view](../image/web-nodes.png)

> Light theme preview: [Light theme screenshot](../image/web-nodes-light.png)

- **Facet Chips & Filters**: Click protocol or subscription chips (totals come from the entire pool, independent of pagination) or filter by keyword, status, enabled, and preferred.
- **TCPing vs. Core Latency**: **Test Nodes** runs fast **TCPing** handshakes to catch unreachable hosts; use [Control Panel → Policy Groups Workbench](ControlPanel.md#connections-table--built-in-policy-groups-workbench) for true HTTP proxy latency.
- **Enabled & Preferred**: Custom node names, `Enabled`, and `Preferred` stars persist across subscription resyncs.
- **Batch Actions**: **Batch Share** (batches of 5 with secret warning), **Add Emoji**, **Batch Rename** (prefix, suffix, find & replace, or line-by-line), **Manage Preferred**, **Enable/Disable**, and **Delete**.
- **Per-Node Diagnostics**:
  - **Exit IP**: Embedded core dials Cloudflare Trace through that single node (without touching active groups) and compares **Entry IP vs. Actual Exit IP** (`Consistent` / `Different`) to spot relay/transit nodes, with stage diagnostics & optional GeoIP details.
  - **Traceroute**: Live WebSocket ICMP traceroute (3 probes/hop; Geo API defaults to **Off** for privacy; Windows requires Admin privileges for raw ICMP).
  - **Details**: Inspect formatted `raw_json` and copy the single-node share URI.

---

<p align="center">
  <a href="./ControlPanel.md">&larr; Prev: 2. Control Panel</a> &middot;
  <a href="./UsageGuide.md">Index</a> &middot;
  <a href="./StrategyGroups.md">Next: 4. Node Groups &amp; Proxy Strategies &rarr;</a>
</p>
