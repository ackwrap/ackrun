<p align="center">
  <strong>English</strong> &middot; <a href="./UsageGuide.zh-CN.md">简体中文</a>
</p>

# Ackwrap Complete User Guide (Index & Core Concepts)

> **What is Ackwrap?**  
> Configuring raw `sing-box` JSON files by hand is error-prone—one missing comma or mismatched outbound breaks the runtime. **Ackwrap** turns `sing-box` into a local-first visual console: paste your subscription URLs or node URIs, configure speed tests, routing rules, and DNS in the UI, and Ackwrap generates, pre-validates with the embedded core, and safely reloads your configuration.  
> Supported on **OpenWrt, Windows, Linux, and macOS**.

---

## Modular Guide Directory (Recommended Order)

| Chapter | What You Will Learn | UI Sections |
| --- | --- | --- |
| **[1. Installation, First Access & 5-Minute Quick Start](GettingStarted.md)** | Platform URLs, data dirs, `service-token` retrieval, LuCI Save vs. Save & Apply, and 7-step setup | Install & First Access |
| **[2. Control Panel (Dashboard)](ControlPanel.md)** | Core lifecycle, Rule/Global/Direct modes, scheduled restart, Mixed auth, live connections & built-in policy workbench | `Dashboard` |
| **[3. Subscriptions & Node List](SubscriptionsAndNodes.md)** | Remote sync, 4 local import formats, 15 supported protocols, Go regex spam filters, TCPing vs. core latency, traceroute & exit IP | `Subscriptions` + `Nodes` |
| **[4. Node Groups & Proxy Strategies](StrategyGroups.md)** | Built-in `DIRECT`, 1-click Smart Quick Setup, manual vs. dynamic regex groups, `selector` vs. `urltest`, and rule-bound recipes | `Node Groups` + Strategies |
| **[5. Routing Rules & DNS](RulesAndDns.md)** | Geo lookups, drag priority, 10 match types, WebUI-only Device Rules, rule subscriptions, FakeIP vs. Real IP, 14-suffix presets | `Routing rules` + `DNS` |
| **[6. Configuration Generation & Logs](ConfigurationAndMonitoring.md)** | Generator parameters, 9 module cards, embedded validation & rollback, Draft → Save → Reload loop, Core & App logs | `Config generation` + `Logs` |
| **[7. Settings (All 6 Tabs)](Settings.md)** | Language, connectivity probes, GeoIP, NTP (why REALITY needs it), OpenWrt `dnsmasq`/anti-leak, bypasses, Clash API, updates & MCP | `Settings` |
| **[8. Advanced Tools & Platform Differences](AdvancedTools.md)** | Dedicated Node Inbounds, AckTier mesh, SSH workbench, **3-step 1-click 7-protocol sing-box server deploy**, WebUI vs. Desktop matrix | `Advanced` + Comparison |
| **[9. Troubleshooting & Recovery](TroubleshootingAndMaintenance.md)** | 12 symptom-cause-fix recipes, `network-repair` commands, daily backups & cold migration checklist (incl. `.ssh-secrets-key`) | FAQ & Maintenance |

### Reading Paths by Goal
- **Fastest first connection**: Read `Chapters 1 → 2 → 3` (and `Chapter 6` whenever rules don't apply yet).
- **Split-tunneling AI / Streaming to specific regions**: Focus on `Chapters 4 & 5`.
- **OpenWrt router transparent proxy & per-device anti-leak**: Focus on `Chapter 5 (Device Rules)`, `Chapter 7 (Network & Firewall)`, and `Chapter 9 (network-repair)`.
- **Self-hosting a node on a blank Linux VPS**: Jump to `Chapter 8 (1-Click sing-box Server Deploy)`.

---

## End-to-End Architecture

```mermaid
flowchart LR
    A["1. Subscriptions<br/>Remote URL / Local Import"] --> B["2. Nodes & Groups<br/>Regex Filters / Speed Tests / Regions"]
    B --> C["3. Rules & DNS<br/>Traffic Routing / FakeIP or Real IP"]
    C --> D["4. Config Generation<br/>Build Candidate JSON"]
    D --> E{"Embedded Core Validation"}
    E -- "Pass" --> F["5. Save Active Config<br/>(+ Daily Deduplicated Backup)"]
    E -- "Fail" --> G["Blocked with Exact Error<br/>Previous Config Stays Running"]
    F --> H["6. Dashboard → Reload Config<br/>New Config Goes Live"]
```

---

## Crucial Beginner Rule: Drafts vs. Auto-Reconcile

To keep half-finished edits from breaking your internet:

1. **Routing rules and proxy strategy edits are saved as drafts**: Adding, dragging, or editing rules under **Routing rules** does **not** alter the running core immediately. Open **[Config generation](ConfigurationAndMonitoring.md) → Save the current generation**, then click **[Control Panel](ControlPanel.md) → Reload Configuration** to activate them.
2. **Settings, node toggles, node groups, and DNS edits auto-reconcile (~1.2s debounce)**: Ackwrap automatically updates the applied runtime snapshot using your *last published routing policy*—so un-saved rule drafts are never pulled in by accident.
3. **Zero-brick safety guard**: Every candidate is pre-validated by the embedded `sing-box` core before replacing active files or restarting.

---

## Plain-English Glossary

| Term | Plain-English Meaning | Beginner Tip |
| --- | --- | --- |
| **Subscription** | An `https://...` URL returning a batch of proxy servers. | Supports Clash YAML, sing-box JSON, Base64, and plain URI lists. |
| **Node** | A single proxy server endpoint (e.g. Tokyo 01). | 15 protocols supported (VLESS, Hysteria2, Trojan, SS, TUIC, etc.). |
| **Node group** | A dynamic or fixed bucket of similar nodes (e.g. "Japan Nodes"). | Use **Smart Quick Setup** for 1-click regional groups. |
| **Strategy group** | Chooses how a `proxy` rule picks nodes: **manual (`selector`)** or **fastest auto (`urltest`)**. | Bound 1:1 to custom `proxy` routing rules. |
| **Proxy Mode: Rule / Global / Direct** | **Rule**: bypass CN/LAN, proxy targets; **Global**: proxy nearly all traffic; **Direct**: no proxy. | Keep **Rule** for daily use; switch to **Global** briefly to test if a rule missed a site. |
| **Inbound Mode: TUN / Mixed / TUN+Mixed** | **Mixed**: HTTP+SOCKS5 port (`7890`); **TUN**: virtual NIC capturing system/LAN traffic; **TUN+Mixed**: both. | Default **TUN+Mixed** works out of the box without per-app proxy setup. |
| **FakeIP vs. Real IP (redir-host)** | **Real IP (default)**: returns real IPs; **FakeIP**: returns instant `198.18.x.x` placeholder IPs to cut DNS latency and prevent leaks. | Keep **Real IP** for max LAN/Docker compatibility; add the 14-suffix exception preset if enabling **FakeIP**. |

---

## Install & Integration References

- **Platform Install Guides**: [Platform Overview](../install/README.md) · [OpenWrt](../install/openwrt.md) · [Windows](../install/windows.md) · [Linux](../install/linux.md) · [macOS](../install/macos.md)
- **Integrations & QA**: [Application MCP](Mcp.md) · [SSH MCP](SshMcp.md) · [AckTier Mesh](AckTier.md) · [FakeIP QA](qa/fakeip.md)

---

<p align="center">
  <a href="./GettingStarted.md">Next: 1. Installation, First Access &amp; 5-Minute Quick Start &rarr;</a>
</p>
