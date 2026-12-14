<p align="center">
  <strong>English</strong> &middot; <a href="./RulesAndDns.zh-CN.md">简体中文</a>
</p>

# 5. Routing Rules & DNS

This chapter covers **Routing rules** (controlling outbound selection per destination, application, or LAN device) and **DNS** (controlling domain name resolution and leak protection).

---

## Routing Rules (`Routing rules`)

![Ackwrap routing rules view](../image/web-rules.png)

> Light theme preview: [Light theme screenshot](../image/web-rules-light.png)

### Geo Database & Built-in Lookups

The collapsible top panel manages `geoip.db` and `geosite.db`:
- **Update All / Auto Update**: Configure scheduled updates and enable **Download via Proxy** when direct GitHub access is slow or restricted.
- **Built-in Lookup Tools**: Use **GeoIP Query** (check which `geoip` and `geosite` tags match any domain or IP via a selectable DoH resolver) and **GeoSite Query** (browse matching entries inside tags such as `openai` or `cn`).

### Priority Rules (Top-to-Bottom Evaluation)

> **Evaluation order**: `sing-box` evaluates routing rules **from top to bottom** and stops at the first matching rule. Place specific rules above broader fallback rules.

- Drag the left handle to reorder rules.
- Two system rules stay locked: **`Ad Blocking`** (`ad_block`) at `#1` (read-only) and **`Final Policy`** (`final`) last (editable between `direct` and `proxy`).

### Match Types (10) & Actions (4)

Click **`+ Custom rules`** (or **`+ GEO Rules`**) to open the editor with a live `sing-box` JSON preview on the right:

![Ackwrap add routing rule modal with live JSON preview](../image/web-rules-add.png)

| Match Type | Meaning | Example Value (one per line) |
| --- | --- | --- |
| `domain` | Exact full hostname match | `api.example.com` |
| `domain_suffix` | Domain and all subdomains (most common) | `google.com` |
| `domain_keyword` | Substring match anywhere in domain | `openai` |
| `ip_cidr` | Destination IP or CIDR | `192.0.2.0/24`, `10.0.0.0/8` |
| `geoip` | GeoIP country/organization tag (searchable chips) | `cn`, `private`, `telegram` |
| `geosite` | GeoSite category tag (searchable chips) | `youtube`, `openai`, `category-ads-all`, `cn` |
| `rule_set` | Tag of a Rule Subscription below | `ads`, `ai` |
| `process_name` | Originating local application (Desktop) | `git.exe`, `curl` |
| `mixed` | Multi-condition OR block combining types | `geosite:openai` + `domain_suffix:chatgpt.com` |
| `source_ip_cidr` | **Device Rules (WebUI-only)** by LAN MAC or IP/CIDR | See Device Rules example below |

- **Actions**: `direct`, `proxy` (opens **Edit Strategy**), `bypass` (OpenWrt TUN kernel bypass), and `block` (reject). Optional **Invert Match** matches everything *except* the listed values.

---

### Example: Per-Device Routing on OpenWrt (WebUI-Only)

> **Platform boundary**: Device rules are designed for WebUI and router administration and are intentionally excluded from the Desktop application.

**Goal**: Route all traffic from a specific LAN device (`192.168.1.50/32` or MAC `AA:BB:CC:DD:EE:FF`) through one fixed Singapore node while allowing domestic streaming domains to connect directly.

1. Prerequisites: **Linux/OpenWrt + TUN/TUN+Mixed + Rule mode + DNS management** (maximum 128 device addresses; MAC binding requires **Persistent Device Anti-Leak** under [Settings → Network & Firewall](Settings.md#2-network--firewall-network-openwrt-transparent-proxy)).
2. Click **`+ Device Rule`**, enter the MAC or IP/CIDR, optionally add up to 256 domains to the **Direct Domain Allowlist**, and bind **1 fixed manual proxy node** (device DNS automatically follows that node).
3. Save the rule. Choose **Review changes**, check the categories and counts, then confirm. The previous configuration stays in use until approval.

A device can match both a MAC and an IP rule. Reordering device rules, changing connection details behind a fixed node or editing direct allowlists requires confirmation. Review the latest summary if the configuration changes again. Approving a manual reload and approving a background update are separate actions.

Persistent protection blocks switching to Global or Direct mode. With protection off, switching modes still requires confirmation if it removes or restores fixed exits. A stopped core uses the approved configuration on its next start.

---

### Rule Subscriptions

Subscribe to `auto`, `binary` (`.srs`), `source` (JSON), or `clash` (YAML) rule lists with scheduled sync, **Download via Proxy**, 1-click **Generate Reference Rule** on creation, and converted JSON preview via **Manage**.

---

## DNS Management (`DNS`)

![Ackwrap DNS management view](../image/web-dns.png)

> Light theme preview: [Light theme screenshot](../image/web-dns-light.png)

### Global Settings Table

| Field | Default | Purpose & Recommendation |
| --- | --- | --- |
| **Enable DNS Management** | Enabled | Keep enabled so the core manages domain resolution |
| **Default Server (`final`)** | Auto / System | Fallback server for unmatched queries |
| **Proxy DNS Final (`proxy_final`)** | `https://1.1.1.1/dns-query` | Remote DoH used through proxy for unmatched non-direct queries (prevents ISP DNS leaks) |
| **IP Strategy** | `prefer_ipv4` | Keep `prefer_ipv4` unless native reliable IPv6 is available |
| **Cache Capacity** | `4096` | DNS entry cache capacity |
| `reverse_mapping` | Auto-on in `redir-host` | Maps IPs back to domains for accurate logs and domain rules |

---

### FakeIP vs. Real IP (redir-host)

| Comparison | **Real IP (`redir-host`, Default)** | **FakeIP** |
| --- | --- | --- |
| **How it works** | Queries upstream DNS and returns actual IPs. | Returns reserved `198.18.0.1/16` (IPv4) / `fc00::/18` (IPv6) placeholder IPs immediately and maps domains internally. |
| **Advantages** | Broadest compatibility with LAN devices, Docker, NAS, and Ping diagnostics. | Minimal DNS latency and strict anti-leak enforcement even if applications bypass system proxy settings. |
| **Considerations** | Applications may briefly retain local OS DNS cache entries. | Router and LAN suffixes must be added to **Real IP Exceptions** so local management pages remain accessible. |

### Example: Adding the 14-Suffix LAN Preset When Using FakeIP

![Ackwrap Real IP Exception modal](../image/web-dns-exceptions.png)

1. Ensure at least one non-FakeIP server (such as Ali DoH or `local`) is enabled under **DNS Servers**.
2. Click **Real IP exception** in the **DNS Mode** card.
3. Click **Add Common Exception Preset** to exclude 14 local suffixes (`localhost`, `lan`, `local`, `miwifi.com`, `tplogin.cn`, `router.asus.com`, etc.) in one step.

---

### DNS Servers, Static Hosts & DNS Rules

- **DNS Servers**: Drag-and-drop priority order, 14 **Built-in Presets** (Ali, Tencent DNSPod, Cloudflare, Google, Quad9, 114, etc.), supporting `udp`, `tcp`, `https`, `tls`, `quic`, `h3`, `local`, `hosts`, `dhcp`, and `rcode` with custom `Detour`.
- **Static Hosts**: Pin exact domains to up to 16 IPv4/IPv6 addresses (e.g., `router.example.net -> 192.0.2.1`); takes priority over DNS rules and FakeIP.
- **DNS Rules**: Top-to-bottom matching by `domain`, `domain_suffix`, `domain_keyword`, `domain_regex`, `geosite`, `query_type`, `network`, `protocol`, `clash_mode`, or `rule_set`, with optional `Rewrite TTL` and per-rule cache disable.

---

<p align="center">
  <a href="./StrategyGroups.md">&larr; Prev: 4. Node Groups &amp; Proxy Strategies</a> &middot;
  <a href="./UsageGuide.md">Index</a> &middot;
  <a href="./ConfigurationAndMonitoring.md">Next: 6. Configuration &amp; Logs &rarr;</a>
</p>
