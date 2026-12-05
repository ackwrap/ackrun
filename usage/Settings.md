<p align="center">
  <strong>English</strong> &middot; <a href="./Settings.zh-CN.md">简体中文</a>
</p>

# 7. Settings (All 6 Tabs Explained)

---

## 1. General (`#general`)

![Ackwrap general settings view](../image/web-settings.png)

> Light theme preview: [Light theme screenshot](../image/web-settings-light.png)

| Section | Defaults | Purpose & Recommendation |
| --- | --- | --- |
| **Language** | `Simplified Chinese` / `English` | Saved on backend (WebUI) or locally + tray labels (Desktop) |
| **Connectivity Test** | `http://www.gstatic.com/generate_204`, `300s` (`60`–`3600`s) | Shared by Node Groups, Strategy URLTest, and background checks; add or toggle custom HTTPS URLs |
| **GeoIP Providers** | 6 built-in (`ipapi.is`, `IP.SB`, `IPInfo`, etc.) | Used by Node **Exit IP** and **Traceroute**; custom HTTPS endpoints are queried directly by backend |
| **NTP Time Sync** | Enabled: `time.apple.com:123`, `30m`, `direct` | Keep enabled so TLS and VLESS REALITY handshakes do not fail due to clock drift |
| **Core & Geo Settings** | Auto-start Core on; Geo source `SagerNet` | Auto-launch on boot; select `SagerNet` or `Loyalsoldier` (auto-falls back for missing categories) |

---

## 2. Network & Firewall (`#network`, OpenWrt Transparent Proxy)

![Ackwrap OpenWrt network and firewall settings view](../image/web-settings-network.png)

Designed for **OpenWrt / Linux routers** (read-only status reference on Windows and macOS):
- **TUN & dnsmasq Local Verification**: Live verification for `tun0` and `dnsmasq` DNS hijacking.
- **Take over dnsmasq** (enabled by default in TUN / TUN+Mixed; stop core to toggle): Routes LAN client and Docker container DNS queries through `sing-box`; restores `dnsmasq` automatically on stop.
- **Real IP Ping Direct** (off by default; stop core to toggle): Allows real IPv4/IPv6 ICMP ping to bypass TUN (device rules take precedence; FakeIP excluded).
- **Persistent Device Anti-Leak (`fw4`)**: Writes persistent firewall rules (`/etc/ackwrap-protection/guard.nft`) blocking WAN leaks from protected devices even when the core or service stops. Required for MAC device rules; requires Rule mode, TUN/TUN+Mixed, and disabling software/hardware flow offloading. Includes **Re-apply Protection** and **Clear Residual Protection**.

---

## 3. Traffic Exclusions (`#bypass`)

![Ackwrap traffic exclusions settings view](../image/web-settings-bypass.png)

Bypass transparent proxy across **5 types**: `process_name`, `interface`, `ip_cidr`, `source_ip_cidr`, and `domain_suffix`.
- **Built-in Anti-Loop Protection**: Automatically excludes `ackwrap` itself, enabled node server IPs/domains, and `AckTier` mesh interfaces.
- **Default Pre-populated Rules**: `easytier-core`, `easytier-tun`, and private CIDRs `10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`.
- *Note: Stop the core before editing `interface` exclusions; MAC device rules cannot coexist with interface or source IP exclusions.*

---

## 4. Experimental (`#experimental`)

![Ackwrap experimental settings view](../image/web-settings-experimental.png)

- **Clash API**: Strictly bound to **`127.0.0.1`** (default port `9090`, optional 32-char secret; do not use reserved port `9097`).
- **Cache File (`cache_file`)**: Persist FakeIP mappings (`store_fakeip`) and full DNS cache (`store_dns`) to `cache.db` across restarts (both enabled by default).

---

## 5. Check for Updates (`#update`)

Checks GitHub releases and performs in-place OpenWrt IPK upgrades (updating WebUI, Go backend, and embedded `sing-box` together). Select direct downloads or acceleration mirrors (`gh-proxy.com`, `ghproxy.vip`, `ghfast.top`, or a custom mirror URL).

---

## 6. MCP (`#mcp` — Application MCP)

![Ackwrap Application MCP settings view](../image/web-settings-mcp.png)

Disabled by default; generates a one-time Bearer token for direct local/LAN AI clients at `/mcp` (Streamable HTTP). Strictly rejects reverse-proxy headers, non-LAN peers, management tokens, and browser cookies. See [Application MCP](Mcp.md).

---

<p align="center">
  <a href="./ConfigurationAndMonitoring.md">&larr; Prev: 6. Configuration &amp; Logs</a> &middot;
  <a href="./UsageGuide.md">Index</a> &middot;
  <a href="./AdvancedTools.md">Next: 8. Advanced Tools &amp; Platform Differences &rarr;</a>
</p>
