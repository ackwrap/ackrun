<p align="center">
  <strong>English</strong> &middot; <a href="./UsageGuide.zh-CN.md">简体中文</a>
</p>

# Ackwrap User Guide (Index & Core Concepts)

> **Overview**  
> Authoring and maintaining multi-hundred-line `sing-box` JSON configurations by hand is prone to syntax mistakes and broken outbound references. **Ackwrap** provides a local-first visual control plane around `sing-box`: import subscription URLs or node URIs, configure speed tests, routing rules, and DNS settings in the console, and Ackwrap generates, pre-validates with the embedded core, and safely reloads your active configuration.  
> Supported on **OpenWrt, Windows, Linux, and macOS**.

---

## Modular Guide Directory (Recommended Order)

| Chapter | Summary | UI Modules |
| --- | --- | --- |
| **[1. Installation, First Access & Initial Setup](GettingStarted.md)** | Platform ports, data directories, `service-token` retrieval, LuCI Save vs. Save & Apply, and 7-step setup | Install & First Access |
| **[2. Control Panel (Dashboard)](ControlPanel.md)** | Core lifecycle, Rule/Global/Direct modes, scheduled restart, Mixed authentication, live connections, and built-in policy workbench | `Dashboard` |
| **[3. Subscriptions & Node List](SubscriptionsAndNodes.md)** | Remote sync, 4 local import formats, 15 supported protocols, Go regex filters, TCPing vs. core latency, traceroute, and exit IP diagnostics | `Subscriptions` + `Nodes` |
| **[4. Node Groups & Proxy Strategies](StrategyGroups.md)** | Built-in `DIRECT` group, Smart Quick Setup, manual vs. dynamic regex groups, `selector` vs. `urltest`, and rule-bound strategies | `Node Groups` + Strategies |
| **[5. Routing Rules & DNS](RulesAndDns.md)** | Geo lookups, rule precedence, 10 match types, WebUI-only Device Rules, rule subscriptions, FakeIP vs. Real IP, and 14-suffix presets | `Routing rules` + `DNS` |
| **[6. Configuration Generation & Logs](ConfigurationAndMonitoring.md)** | Generator parameters, 9 module cards, embedded validation and rollback, manual file selection and automatic application, Core & App logs | `Config generation` + `Logs` |
| **[7. Settings (All 6 Tabs)](Settings.md)** | Language, connectivity probes, GeoIP, NTP clock sync, OpenWrt `dnsmasq` takeover and anti-leak, exclusions, Clash API, updates, and MCP | `Settings` |
| **[8. Advanced Tools & Platform Differences](AdvancedTools.md)** | Dedicated Node Inbounds, AckTier mesh, SSH workbench, 3-step 7-protocol `sing-box` server deployment, and WebUI vs. Desktop matrix | `Advanced` + Comparison |
| **[9. Troubleshooting & Recovery](TroubleshootingAndMaintenance.md)** | 12 common issue resolutions, `network-repair` commands, daily automated backups, and migration checklist | FAQ & Maintenance |

### Reading Paths by Use Case
- **Initial setup and standard routing**: Read `Chapters 1 → 2 → 3`, and review `Chapter 6` for the configuration activation flow.
- **Granular traffic splitting**: Focus on `Chapters 4 & 5`.
- **OpenWrt transparent proxy and per-device anti-leak**: Focus on `Chapter 5 (Device Rules)`, `Chapter 7 (Network & Firewall)`, and `Chapter 9 (network-repair)`.
- **Deploying a proxy server on a blank Linux host**: See `Chapter 8 (SSH Hosts & sing-box Server Deployment)`.

---

## End-to-End Architecture

```mermaid
flowchart LR
    A["1. Subscriptions<br/>Remote URL / Local Import"] --> B["2. Nodes & Groups<br/>Regex Filters / Speed Tests / Regions"]
    B --> C["3. Rules & DNS<br/>Traffic Routing / FakeIP or Real IP"]
    C --> D["4. Config Generation<br/>Build Candidate JSON"]
    D --> E{"Embedded Core Validation"}
    E -- "Pass" --> F["5. Save Active Config<br/>(+ Daily Deduplicated Backup)"]
    E -- "Fail" --> G["Rejected with Exact Error<br/>Previous Config Stays Running"]
    F --> H["6. Dashboard → Reload Config<br/>New Config Goes Live"]
```

---

## Automatic application and review

Rule, strategy, DNS and node changes are validated and applied automatically. Changes to fixed device exits, direct allowlists or protection scope require confirmation. A stopped core stays stopped and uses the approved configuration on its next start.

The service batches edits for about 1.2 seconds. It can apply ordinary nodes, groups, routes, rule sets, DNS servers and Hosts together while the core runs. After the update, new connections and DNS queries use the new policy. Existing connections normally stay open.

- Approving a change to fixed exits, device allowlists or priority closes affected sessions. A MAC binding change may also disconnect other devices sharing the MAC listeners.
- Listener ports, TUN routes or exclusions, WireGuard endpoints, FakeIP pools and protection scope may require a restart. Review the changes and choose **Apply and restart core**. The previous configuration stays in use during review. A later edit invalidates the earlier approval.
- If preparation fails, the previous policy stays active. Check node bindings and DNS, then choose **Retry**. A dnsmasq cache warning means the new policy is already active. Retry to clear the cache.

Manual configuration previews and saved files remain available separately.

---

## Glossary

| Term | Definition | Operational Note |
| --- | --- | --- |
| **Subscription** | An `https://...` URL returning a batch of proxy servers. | Supports Clash YAML, sing-box JSON, Base64, and plain URI lists. |
| **Node** | A single proxy server endpoint (e.g., Tokyo 01). | 15 protocols supported (VLESS, Hysteria2, Trojan, Shadowsocks, TUIC, etc.). |
| **Node group** | A dynamic or fixed collection of nodes (e.g., "Japan Nodes"). | Use **Smart Quick Setup** to generate regional groups automatically. |
| **Strategy group** | Controls how a `proxy` rule selects an outbound node: **manual (`selector`)** or **automatic lowest latency (`urltest`)**. | Bound 1:1 to custom `proxy` routing rules. |
| **Proxy Mode: Rule / Global / Direct** | **Rule**: bypass LAN/CN, proxy target traffic; **Global**: proxy all non-exempt traffic; **Direct**: connect directly without proxy. | Use **Rule** for standard operation; switch to **Global** temporarily when verifying whether a rule was missed. |
| **Inbound Mode: TUN / Mixed / TUN+Mixed** | **Mixed**: HTTP+SOCKS5 port (`7890`); **TUN**: virtual NIC capturing system/LAN traffic; **TUN+Mixed**: enables both. | Default **TUN+Mixed** captures system traffic without per-application proxy settings. |
| **FakeIP vs. Real IP (redir-host)** | **Real IP (default)**: returns actual upstream IPs; **FakeIP**: returns reserved `198.18.x.x` placeholder IPs locally to lower DNS latency and prevent DNS leaks. | Keep **Real IP** for broad LAN/Docker compatibility; add the 14-suffix exception preset when enabling **FakeIP**. |

---

## Install & Integration References

- **Platform Install Guides**: [Platform Overview](../install/README.md) · [OpenWrt](../install/openwrt.md) · [Windows](../install/windows.md) · [Linux](../install/linux.md) · [macOS](../install/macos.md)
- **Integrations & QA**: [Application MCP](Mcp.md) · [SSH MCP](SshMcp.md) · [AckTier Mesh](AckTier.md) · [FakeIP QA](qa/fakeip.md)

---

<p align="center">
  <a href="./GettingStarted.md">Next: 1. Installation, First Access &amp; Initial Setup &rarr;</a>
</p>
