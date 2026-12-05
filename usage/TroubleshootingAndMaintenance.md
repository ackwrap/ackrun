<p align="center">
  <strong>English</strong> &middot; <a href="./TroubleshootingAndMaintenance.zh-CN.md">简体中文</a>
</p>

# 9. Troubleshooting & Recovery

---

## 12 Common Issues (Symptom → Cause → Fix)

| Symptom | Cause | Resolution |
| --- | --- | --- |
| **1. Rule or strategy edit did not change traffic** | Rule and strategy edits are saved as drafts | Open **[Config generation](ConfigurationAndMonitoring.md) → Save**, then **[Control Panel](ControlPanel.md) → Reload Configuration** |
| **2. Mode switches are locked (padlock icon)** | Core is currently running | Click `... → Stop Core`, change mode, then click **Start Core** |
| **3. Chrome fails to load sites in TUN mode** | Local Network Access check blocks TUN/FakeIP requests | Open `chrome://flags/#local-network-access-check`, set to **Disabled**, and restart Chrome ([FakeIP QA](qa/fakeip.md)) |
| **4. OpenWrt Docker containers cannot use proxy** | `dnsmasq` takeover disabled | Enable **Take over dnsmasq** in **[Settings → Network & Firewall](Settings.md#2-network--firewall-network-openwrt-transparent-proxy)** |
| **5. Closing Desktop window did not stop proxy** | Window hides to tray; background service keeps core running | Click **Stop Core** in Dashboard or the system tray menu |
| **6. Router admin page or NAS unreachable with FakeIP** | Missing Real IP Exceptions | Open **DNS → Real IP exception → Add Common Exception Preset** (14 LAN suffixes), save, and reload |
| **7. VLESS REALITY / TLS nodes time out** | System clock drift | Verify **NTP Time Sync** is enabled under **[Settings → General](Settings.md#1-general-general)** |
| **8. Port conflict (`address already in use`)** | Port `8080`/`18080`, `7890`, or `9090` occupied | Change the port in UCI, Config generation, or Experimental (**never use `9097`**) |
| **9. Subscription sync failed — are existing nodes lost?** | Provider URL unreachable or invalid | **No**; existing nodes remain intact while the error is reported |
| **10. Persistent Anti-Leak locked out a LAN device** | Core stopped, flow offloading enabled, or bound node down | Disable router Flow Offloading; use `network-repair --force-reset` below if emergency access is needed |
| **11. Desktop app cannot connect or requests a token** | Missing management token in Desktop settings | Run `ackwrap service-token` as Admin/root and paste into **Settings → Connection Settings** |
| **12. Config validation reports `invalid public_key` or unsupported protocol** | Malformed node parameters or excluded protocol (`mieru`, etc.) | Disable that node in **Nodes**, regenerate, and save |

---

## Emergency Network Repair (`network-repair`)

All repair commands **preserve your subscriptions, nodes, rules, and database**:

- **OpenWrt**:
  - Open **LuCI → Services → Ackwrap → Network Repair** (`Force Repair` clears residual sing-box nftables, fw4 includes, policy rules, and table 2022 while preserving persistent device anti-leak).
  - If Persistent Device Anti-Leak locked out a device, select **Force Reset** (`/etc/init.d/ackwrap network_repair --force-reset`), which also removes `/etc/ackwrap-protection/guard.nft`.
- **Linux**:
  ```sh
  sudo systemctl stop ackwrap
  sudo /usr/bin/ackwrap network-repair --force
  ```
- **macOS**:
  ```sh
  sudo launchctl bootout system/com.ackwrap.service
  sudo "/Library/Ackwrap/ackwrap" network-repair --force
  ```
  *(Replace `--force` with `--force-reset` to also clear saved device anti-leak rules.)*

---

## Backups & Cold Migration

### Daily Automatic Backups
Before applying or restoring configs, Ackwrap saves a deduplicated daily backup under `<dataDir>/config/backup/<name>.YYYYMMDD.bak.json` (`0600`). Desktop users can restore directly from the Configuration page's **Backup / Restore** dialog.

### Files to Back Up Before Migrating
Stop the service and core first, then copy from `<dataDir>` ([Chapter 1: Data Directories](GettingStarted.md#platform-ports-services--data-directories)):

| Path | Contents | Required |
| --- | --- | --- |
| **`ackwrap.db`** | Subscriptions, nodes, groups, rules, DNS, settings, SSH hosts | **Yes** |
| **`config/`** | Active configs, `.active-config` marker, and `config/backup/` | **Yes** |
| **`.applied-core-config`** | Active runtime snapshot and policy manifest | **Yes** |
| **`.ssh-secrets-key`** | **Master key decrypting saved SSH passwords and keys** | **Yes if using SSH** |
| `/etc/ackwrap-protection/guard.nft` | OpenWrt persistent anti-leak firewall guard | OpenWrt anti-leak only |

> `cache.db`, `rules/`, `geo/`, and `downloads/` are recreated automatically and do not require manual backup.

---

<p align="center">
  <a href="./AdvancedTools.md">&larr; Prev: 8. Advanced Tools</a> &middot;
  <a href="./UsageGuide.md">Index</a>
</p>
