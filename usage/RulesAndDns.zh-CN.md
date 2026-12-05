<p align="center">
  <a href="./RulesAndDns.md">English</a> &middot; <strong>简体中文</strong>
</p>

# 5. 规则管理与 DNS 管理

本篇介绍流量路由编排（**规则管理**）与域名解析配置（**DNS 管理**）的各项参数与常见用法。

---

## 一、规则管理（Routing rules）

![Ackwrap 规则管理界面](../image/web-rules.zh-CN.png)

> 主题预览：[浅色奶油主题截图](../image/web-rules-light.zh-CN.png)

### 1. Geo 数据库与内置查询工具

页面顶部折叠栏用于管理 `geoip.db`（IP 归属库）与 `geosite.db`（域名分类库）：
- **更新全部 / 自动更新**：点击 **自动更新** 可设置更新周期，并勾选 **`下载走代理`**（适用于直连 GitHub 较慢的网络环境）。
- **内置查询工具**：
  - `geoip` 卡片中的 **GeoIP 查询**：输入任意域名或 IP（可指定 Cloudflare、Aliyun 等 DoH 解析器），返回解析后的 IP 地址及命中的 `geoip` / `geosite` 标签。
  - `geosite` 卡片中的 **GeoSite 查询**：输入标签名称（如 `openai`、`cn`），可分页检索库内包含的全部域名条目。

### 2. 路由规则匹配优先级

> **匹配顺序说明**：核心严格按照规则列表**从上到下**依次匹配，命中第一条匹配规则后即停止继续评估。因此，精细规则（如特定域名或设备规则）应放在宽泛规则之前。

- **拖拽排序**：通过每行左侧的把手可上下拖动调整优先级。
- **系统锁定规则**：
  - 第一条固定为 **`广告拦截（ad_block）`**（位置锁定，只读）。
  - 最后一条固定为 **`最终策略（final）`**，用于处理前面均未命中的流量（仅支持修改其动作：`直连 direct` 或 `策略 proxy`）。

### 3. 10 种匹配类型与 4 种命中动作

点击 **`+ 自定义规则`**（或 **`+ GEO 规则`**）打开规则编辑弹窗，右侧面板会实时渲染对应的 `sing-box` JSON 结构：

![Ackwrap 添加路由规则与实时 JSON 预览](../image/web-rules-add.zh-CN.png)

| 匹配类型 | 匹配范围说明 | 填写示例（每行一项） |
| --- | --- | --- |
| **完整域名（`domain`）** | 精确匹配完整主机名 | `api.example.com` |
| **域名后缀（`domain_suffix`）** | 匹配该域名及其全部子域名（最常用） | `google.com`（同时匹配 `mail.google.com` 等子域名） |
| **域名关键词（`domain_keyword`）** | 匹配域名中包含的任意子串 | `openai` |
| **IP CIDR（`ip_cidr`）** | 匹配目标 IP 或网段 | `192.0.2.0/24`、`10.0.0.0/8` |
| **GeoIP（`geoip`）** | 按 GeoIP 国家或机构标签匹配（弹窗支持标签搜索） | `cn`、`private`、`telegram` |
| **GeoSite（`geosite`）** | 按 GeoSite 域名分类标签匹配（弹窗支持标签搜索） | `youtube`、`openai`、`category-ads-all`、`cn` |
| **规则集（`rule_set`）** | 引用页面下方规则订阅配置的规则集 Tag | `ads`、`ai` |
| **进程名称（`process_name`）** | 匹配本机发起连接的应用程序进程名 | `git.exe`、`curl` |
| **混合规则（`mixed`）** | 在同一条规则内组合多种不同类型条件（满足任一即命中） | 同时配置 `geosite:openai` 与 `domain_suffix:chatgpt.com` |
| **设备 MAC / IP（`source_ip_cidr`）** | **设备规则（仅 WebUI 支持）**，按局域网设备标识分流 | 参见下文设备规则配置说明 |

**命中后动作说明**：
- **`直连（direct）`**：不经过代理，直接连接目标地址。
- **`策略（proxy）`**：通过绑定的代理策略出站（新建保存时会自动打开 **编辑策略** 窗口）。
- **`内核绕过（bypass）`**：在 OpenWrt TUN 场景下绕过核心接管并在内核层直通。
- **`阻断（block）`**：拒绝建立连接（常用于拦截广告与遥测）。

*(勾选 **反向匹配** 表示对未命中上述条件的流量执行该规则动作；例如对 `geoip:cn` 开启反向匹配可匹配所有非中国大陆 IP。)*

---

### 4. 设备规则配置示例（仅 WebUI 支持）

> **平台边界**：设备规则（`source_ip_cidr` / MAC）专用于路由器与 WebUI 管理场景，原生桌面客户端不包含此功能入口。

**应用场景**：将局域网内的指定设备（如媒体播放器、游戏主机或特定测试机）的全部流量固定路由至单个代理节点，同时允许特定国内站点直连。

**前置条件**：运行环境为 **Linux / OpenWrt + TUN 或 TUN+Mixed + 规则模式 + 开启 DNS 管理**（全量设备地址上限 128 个，不可与重叠网段混用）。若按 **MAC 地址** 绑定，还须在 [设置 → 网络与防火墙](Settings.zh-CN.md#2-网络与防火墙networkopenwrt-透明代理) 中启用 **设备常驻防泄漏**。

**配置步骤**：
1. 在 **规则管理** 点击工具栏 **`+ 设备规则`**。
2. 填写规则名称（如 `客厅流媒体设备`）。
3. 输入设备 **MAC 地址**（如 `AA:BB:CC:DD:EE:FF`）或 **局域网静态 IP/CIDR**（如 `192.168.1.50/32`）。
4. **直连域名白名单（可选）**：填写需要直连的域名（最多 256 个），例如 `bilibili.com`、`iqiyi.com`（命中白名单时流量与 DNS 均走直连）。
5. 保存后为该设备绑定 **1 个固定的单节点**（设备规则固定使用单节点且不回退直连，其 DNS 查询也会自动跟随该节点解析，且路由优先级高于常规域名规则与进程绕过）。
6. 前往 **[配置生成](ConfigurationAndMonitoring.zh-CN.md)** 保存配置文件，并在控制面板点击 **重载配置** 使规则生效。

---

### 5. 规则订阅（远程规则集）

页面下方的 **规则订阅** 支持直接拉取外部维护的分流规则集：
- **支持格式**：`auto`（自动识别）、`binary`（sing-box `.srs` 二进制格式）、`source`（sing-box JSON）与 `clash`（Clash Rule Provider YAML）。
- **下载走代理**：当规则源托管在境外托管平台且直连较慢时，可勾选 **`下载走代理`**。
- **自动生成引用规则**：创建订阅时勾选 **`同时生成引用规则`** 并指定动作，同步完成后系统会自动在上方路由表中生成对应的 `rule_set` 引用规则。

---

## 二、DNS 管理（DNS）

合理的 DNS 配置可确保国内外域名就近解析，并防止在规则或全局模式下发生 DNS 泄漏。常规场景下使用默认配置即可正常工作。

![Ackwrap DNS 管理界面](../image/web-dns.zh-CN.png)

> 主题预览：[浅色奶油主题截图](../image/web-dns-light.zh-CN.png)

### 1. 全局设置参数

| 参数 | 默认值 | 功能说明与配置建议 |
| --- | --- | --- |
| **启用 DNS 管理** | 开启 | 建议保持开启，由核心接管并分流域名解析 |
| **默认 Server（`final`）** | 自动 / 系统 | 未命中显式 DNS 规则时使用的默认 DNS 服务器 |
| **代理 DNS Final（`proxy_final`）** | `https://1.1.1.1/dns-query` | 规则或全局模式下，未命中直连规则的海外域名将通过代理向此服务器解析，防止本地运营商 DNS 污染 |
| **IP 返回策略** | `prefer_ipv4` | 无稳定原生 IPv6 环境下建议保持 `prefer_ipv4` |
| **缓存容量** | `4096` | DNS 解析结果内存缓存容量 |
| `reverse_mapping` | 真实 IP 模式下自动锁定开启 | 记录 IP 与域名的反向映射关系，用于提升日志可读性与域名规则命中率 |

---

### 2. DNS 模式：FakeIP 与 真实 IP（redir-host）

> DNS 模式与入站模式（TUN / Mixed）相互独立，可自由组合。

| 对比维度 | **真实 IP（`redir-host`，默认）** | **FakeIP** |
| --- | --- | --- |
| **工作原理** | 向上游 DNS 服务器发起真实查询并返回真实 IP。 | 本地立即返回保留地址段虚拟 IP（IPv4 `198.18.0.1/16`、IPv6 `fc00::/18`），核心在内部维护域名映射并按原域名路由。 |
| **优势** | 兼容性最佳，不影响局域网服务、Docker、NAS 及常规 Ping 测试。 | 降低首包 DNS 解析延迟，防止客户端绕过系统代理或发生本地 DNS 泄漏。 |
| **注意事项** | 部分客户端可能存在系统级 DNS 缓存延迟。 | 局域网管理域名需加入 **真实 IP 例外**，避免解析到虚拟 IP 导致无法访问内网后台。 |
| **适用建议** | 推荐作为绝大多数环境的默认选择 | 适用于追求低解析延迟或需要严格防泄漏的场景 |

### 3. FakeIP 环境下添加常见局域网例外预设

当 **返回模式** 切换为 **`FakeIP`** 时，建议同步配置真实 IP 例外：

![Ackwrap 真实 IP 例外管理弹窗](../image/web-dns-exceptions.zh-CN.png)

1. 确认下方的 **DNS 服务器** 列表中已启用至少 1 个非 FakeIP 服务器（例如通过 **加入内置 Server** 添加 `阿里 DoH` 或 `local`）。
2. 点击 **DNS 模式** 卡片左下角的 **`真实 IP 例外`** 按钮。
3. 点击右上角 **`加入常见例外预设`**，系统将一键添加 `localhost`、`lan`、`local`、`miwifi.com`、`tplogin.cn`、`router.asus.com` 等 14 项局域网与路由器后台常见域名后缀，确保内网设备管理页面正常解析真实 IP。

---

### 4. DNS 服务器、Hosts 静态映射与 DNS 规则

- **DNS 服务器**：可通过 **`加入内置 Server`** 一键添加阿里云、腾讯 DNSPod、Cloudflare、Google、Quad9、114 DNS 等 14 个常见服务器；支持 `udp`、`tcp`、`https`、`tls`、`quic`、`h3`、`local`、`hosts`、`dhcp` 与 `rcode` 类型，支持拖拽调整顺序并单独指定 `Detour`。
- **Hosts 静态映射**：为精确域名指定固定 IPv4/IPv6 地址（每条最多 16 个地址，例如 `router.example.net -> 192.0.2.1`），优先级高于普通 DNS 规则与 FakeIP。
- **DNS 规则**：按列表顺序从上到下匹配，支持按 `domain`、`domain_suffix`、`geosite`、`rule_set`、`query_type` 等条件分流解析，并支持设置 `Rewrite TTL` 与单条规则禁用缓存。

---

<p align="center">
  <a href="./StrategyGroups.zh-CN.md">&larr; 上一篇：4. 节点分组与代理策略</a> &middot;
  <a href="./UsageGuide.zh-CN.md">返回总目录</a> &middot;
  <a href="./ConfigurationAndMonitoring.zh-CN.md">下一篇：6. 配置生成与日志监控 &rarr;</a>
</p>
