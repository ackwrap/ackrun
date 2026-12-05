<p align="center">
  <strong>English</strong> &middot; <a href="./SubscriptionsAndNodes.zh-CN.md">简体中文</a>
</p>

# 3. Subscriptions & Node List

This chapter covers adding remote subscriptions, importing local URIs or configuration snippets, reviewing supported protocols, filtering invalid entries with regex, testing latency, and diagnosing node exit IPs.

---

## Subscriptions (`Subscriptions`)

![Ackwrap subscriptions view](../image/web-subscriptions.png)

> Light theme preview: [Light theme screenshot](../image/web-subscriptions-light.png)

### Adding & Syncing Remote Subscriptions

Click **`+`** and configure:

| Field | Purpose | Recommendation |
| --- | --- | --- |
| **Name** | Display label for the subscription source | e.g. `Aurora Relay` |
| **URL** | Remote `https://...` subscription URL | Ensure no leading or trailing whitespace |
| **User-Agent** | Sent when fetching the subscription | Keep `clash-meta/2.4.0` unless your provider requires another preset or custom UA |
| **Sync Schedule** | `Off`, `Daily`, `Weekly`, or `Monthly` + time | Select `Daily` during off-peak hours |
| **Timeout (sec)** | HTTP fetch timeout (`5`–`300`s) | Default `60`s (increase to `120`s for large node lists) |

- Click any row's **Node Count** badge to filter the Node List to that subscription.
- **Failure preservation**: If a fetch fails or yields zero valid nodes, Ackwrap reports the error and **preserves your existing nodes**.

---

### Local / Manual Import

When importing individual share URIs or configuration snippets, click **Import Local Subscription**:

![Ackwrap local import modal with live preview](../image/web-subscriptions-import.png)

1. Paste content into the left editor. Ackwrap auto-detects **4 formats**: **sing-box JSON** (`outbounds`/`endpoints` incl. `detour`), **Clash YAML** (`proxies`/`proxy-groups` incl. `dialer-proxy`), **Base64 URI lists**, and **Plain text URI lists** (one URI per line, `#` comments ignored).
2. The right panel previews up to 50 parsed nodes with inferred country flags; click any item's eye icon to inspect **JSON / YAML**.
3. Click **Import**. Manual nodes are stored under **`Local Node Source`** (`manual://local`) and updated by stable UID on re-import.

---

### Supported Protocols (15) & Unsupported Types

| Protocol | URI Scheme | Notes |
| --- | --- | --- |
| `vless` | `vless://` | `none` / `tls` / `reality`, `flow`, and Ackwrap VLESS `encryption` |
| `vmess` | `vmess://` | TCP/WS/gRPC transports and TLS |
| `trojan` | `trojan://` | TLS and supported transports |
| `shadowsocks` | `ss://` | `udp_over_tcp` and SIP003 plugins |
| `hysteria` / `hysteria2` | `hysteria://`, `hy2://`, `hysteria2://` | Supports port hopping (`server_ports`) |
| `tuic` | `tuic://` | TUIC v5 and congestion control |
| `anytls` | `anytls://` | Multiplexed TLS proxy |
| `naive` | `naive://`, `naive+https://`, `naive+http://` | Cronet statically linked on OpenWrt |
| `snell` | `snell://` | Standard Snell support |
| `ssr` | `ssr://` | Embedded core supports UDP domain |
| `wireguard` | `wireguard://`, `wg://` | Also supports sing-box JSON `endpoints` |
| `ssh` | `ssh://` | Defaults port to `22` when omitted |
| `socks` | `socks://`, `socks5://`, `socks4://`, `socks4a://` | Standard SOCKS |
| `http` | `http://`, `https://` | HTTP proxy |

> **Unsupported as remote subscription nodes**: `mieru` (not bundled), `shadowtls` (transport tunnel), `tor`, `openconnect`, `openvpn`, `tailscale`, and internal outbounds (`direct`, `block`, `selector`, etc.).

---

### Example: Filtering Informational Rows with Node Filters

In the bottom **Node Filter Rules** section on **Subscriptions**, click **`+ Add Rule`** using Go regex:
- **Target field**: `name` (or `all`, `type`, `server`, `raw`, `raw_json`).
- **Example regex**: `Traffic|Expire|Website|Remaining|Notice|Portal`.
- Enable the rule and run a sync; matching informational rows are excluded automatically on subsequent syncs and imports.

---

## Node List (`Nodes #nodes`)

![Ackwrap node list view](../image/web-nodes.png)

> Light theme preview: [Light theme screenshot](../image/web-nodes-light.png)

- **Facet Chips & Filters**: Click protocol or subscription chips (totals come from the full pool via `/api/v1/nodes/facets`, independent of pagination) or filter by keyword, availability status, enabled state, and preferred star.
- **TCPing vs. Core Latency**: **Test Nodes** runs fast **TCPing** handshakes to identify unreachable hosts; use [Control Panel → Policy Groups Workbench](ControlPanel.md#connections-table--built-in-policy-groups-workbench) for end-to-end HTTP proxy latency.
- **Enabled & Preferred**: Custom node names, `Enabled` status, and `Preferred` flags persist across subscription resyncs via stable UIDs.
- **Batch Actions**: **Batch Share** (batches of 5 with credential warning), **Add Emoji**, **Batch Rename** (prefix, suffix, find & replace, or line-by-line), **Manage Preferred**, **Enable/Disable**, and **Delete**.
- **Per-Node Diagnostics**:
  - **Exit IP**: Embedded core dials Cloudflare Trace through that single node (without affecting active groups) and compares **Entry IP vs. Actual Exit IP** (`Consistent` / `Different`) to identify relay chains, with stage diagnostics and optional GeoIP details.
  - **Traceroute**: Live WebSocket ICMP traceroute (3 probes/hop; Geo API defaults to **Off** for privacy; Windows requires Administrator privileges for raw ICMP).
  - **Details**: Inspect formatted `raw_json` and copy the single-node share URI.

---

<p align="center">
  <a href="./ControlPanel.md">&larr; Prev: 2. Control Panel</a> &middot;
  <a href="./UsageGuide.md">Index</a> &middot;
  <a href="./StrategyGroups.md">Next: 4. Node Groups &amp; Proxy Strategies &rarr;</a>
</p>
