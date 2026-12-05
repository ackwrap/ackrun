<p align="center">
  <a href="./RulesAndDns.md">English</a> &middot; <strong>简体中文</strong>
</p>

# 5. 规则管理与 DNS 管理

这一篇解决两个最核心的灵魂问题：**“什么网址/什么设备走哪条路（规则管理）”** 和 **“怎么解析域名不卡顿不泄漏（DNS 管理）”**。

---

## 一、规则管理（Routing rules）

![Ackwrap 规则管理界面](../image/web-rules.zh-CN.png)

> 主题预览：[浅色奶油主题截图](../image/web-rules-light.zh-CN.png)

### 1. Geo 数据库与内置查询小工具

页面最上方折叠栏管理着 `geoip.db`（IP 归属数据库）和 `geosite.db`（常见域名分类库）：
- **更新全部 / 自动更新**：点击 **自动更新** 可设置定期更新并勾选 **`下载走代理`**（推荐，避免直连 GitHub 超时）。
- **不知道某个网站用什么标签？用内置查询！**：
  - 点 `geoip` 卡片里的 **GeoIP 查询**：输入任意域名或 IP（可选指定 Cloudflare/Aliyun 等 DoH 解析），直接告诉你解析出的 IP 以及它命中了哪些 `geoip` / `geosite` 标签；
  - 点 `geosite` 卡片里的 **GeoSite 查询**：输入比如 `openai` 或 `cn`，可以翻页查看库里包含的所有具体域名！

### 2. 代理路由规则的「顺序法则」

> **⚠️ 新手必记铁律：规则从上往下匹配，命中第一条立刻停止！**  
> 例如：你把“国内直连”放在上面，“全局代理”放在下面，国内就会走直连；如果顺序反过来把大范围规则拖到最上面，下面的精细规则就永远没机会生效！

- **拖拽排序**：用每行左侧的把手上下拖动即可调整顺序；
- **两条系统锁定规则**：
  - `#1` 永远是 **`广告拦截（ad_block）`**（只读，不可删改位置）；
  - 最后一条永远是 **`最终策略（final）`**，专门兜底所有前面都没命中的流量（你只能修改它的命中动作是 `直连 direct` 还是 `策略 proxy`）。

### 3. 添加规则时，10 种匹配类型 & 4 种动作怎么填？

点击右上角 **`+ 自定义规则`**（或 **`+ GEO 规则`**）打开弹窗，右边会实时预览生成的真实 `sing-box` JSON：

![Ackwrap 添加路由规则与实时 JSON 预览](../image/web-rules-add.zh-CN.png)

| 匹配类型 | 作用大白话 | 填写示例（每行一个） |
| --- | --- | --- |
| **完整域名（`domain`）** | 必须一字不差完全相等才命中 | `api.example.com` |
| **域名后缀（`domain_suffix`）** | 命中该域名及其所有子域名（**最常用**） | `google.com`（会同时匹配 `mail.google.com`、`www.google.com`） |
| **域名关键词（`domain_keyword`）** | 网址里只要包含这几个字母就命中 | `openai` |
| **IP CIDR（`ip_cidr`）** | 目标服务器 IP 或网段 | `192.0.2.0/24`、`10.0.0.0/8` |
| **GeoIP（`geoip`）** | 按 GeoIP 国家/机构标签匹配（弹窗支持点击搜索添加） | `cn`、`private`、`telegram` |
| **GeoSite（`geosite`）** | 按 GeoSite 域名分类标签匹配（弹窗支持点击搜索添加） | `youtube`、`openai`、`category-ads-all`、`cn` |
| **规则集（`rule_set`）** | 引用你在页面下方订阅的远程规则集 Tag | `ads`、`ai` |
| **进程名称（`process_name`）** | 本机哪个软件发出的连接（桌面端实用） | `git.exe`、`curl` |
| **混合规则（`mixed`）** | 把好几种不同条件塞进同一条规则里（满足任一即命中） | 例如同时包含 `geosite:openai` + `domain_suffix:chatgpt.com` |
| **设备 MAC / IP（`source_ip_cidr`）** | **设备规则（仅 WebUI 支持）**，按家庭局域网设备分流 | 见下方第 4 节实战 |

**命中后动作（4 选 1）**：
- **`直连（direct）`**：不走代理，直接走宽带；
- **`策略（proxy）`**：走代理（保存后会自动弹出 **编辑策略** 让你选哪个节点组/节点）；
- **`内核绕过（bypass）`**：OpenWrt TUN 场景直接在路由器内核层放行，减少核心转发开销；
- **`阻断（block）`**：直接屏蔽拒绝连接（用于屏蔽广告或遥测）。

*(小技巧：勾选 **反向匹配** 表示“除了填的这些之外全部命中”，例如反向匹配 `cn` 就是所有非中国 IP。)*

---

### 4. 实战：在 WebUI 给客厅 Apple TV / 游戏机配「设备规则」

> **平台边界**：设备规则专为路由器与 WebUI 设计，原生桌面端不含该入口。

**场景**：家里其他人正常使用规则分流，但你想让客厅的 Apple TV（或特定手机/NAS）**无视所有常规规则，全部流量强制固定走“新加坡节点 01”，唯独访问 B 站和爱奇艺时走直连**。

**前提条件**：运行在 **Linux / OpenWrt + TUN 或 TUN+Mixed + 规则模式 + 开启 DNS 管理** 下。如果要按 **MAC 地址** 绑定，还需先去 [设置 → 网络与防火墙](Settings.zh-CN.md#2-网络与防火墙networkopenwrt-透明代理控制) 开启 **设备常驻防泄漏**。

**操作步骤**：
1. 在 **规则管理** 点击工具栏 **`+ 设备规则`**；
2. 规则名称填 `客厅 Apple TV`；
3. 在设备标识栏填该设备的 **MAC 地址**（如 `AA:BB:CC:DD:EE:FF`）或 **局域网静态 IP/网段**（如 `192.168.1.50/32`）；
4. **直连域名白名单（可选）**：填入不需要走代理的域名（最多 256 个），如 `bilibili.com`、`iqiyi.com`（命中白名单时流量与 DNS 均走直连）；
5. 保存后系统会要求为这台设备绑定 **1 个固定的单节点**（设备规则必须绑定单节点且不会退回直连，DNS 解析也会自动跟随该节点防止地区错乱）；
6. 最后去 **[配置生成](ConfigurationAndMonitoring.zh-CN.md)** 保存配置并在控制面板 **重载配置** 即可生效！

---

### 5. 规则订阅（订阅现成的分流列表）

懒得自己一条条搜集域名？在页面下半部分的 **规则订阅** 点 **+ 新增订阅**，把社区维护的列表 URL 贴进来即可：
- **格式**：支持 `auto`（自动判断）、`binary`（sing-box `.srs` 二进制规则集）、`source`（sing-box JSON）和 `clash`（Clash Rule Provider YAML）；
- **下载走代理**：如果规则文件托管在 GitHub 且直连下载慢，务必勾选 **`下载走代理`**；
- **一步到位**：新建时勾选 **`同时生成引用规则`** 并选好动作，拉取完规则集会自动帮你把规则也插进上面的路由表里！

---

## 二、DNS 管理（DNS）

很多“代理看起来连上了但网页一直转圈、或者国内网站变慢”的问题，90% 都是 DNS 没配对。Ackwrap 默认已经预配好一套能用的参数，下面告诉你每一项的作用和何时调整。

![Ackwrap DNS 管理界面](../image/web-dns.zh-CN.png)

> 主题预览：[浅色奶油主题截图](../image/web-dns-light.zh-CN.png)

### 1. 全局设置参数表

| 参数 | 默认值 | 含义与新手建议 |
| --- | --- | --- |
| **启用 DNS 管理** | 开启 | 强烈保持开启 |
| **默认 Server（`final`）** | 自动/系统 | 找不到更精准 DNS 规则时的兜底 DNS |
| **代理 DNS Final（`proxy_final`）** | `https://1.1.1.1/dns-query` | 规则/全局模式下，海外未知域名**强制通过代理去这里查真实 IP**，彻底防止本地运营商 DNS 污染 |
| **IP 返回策略** | `prefer_ipv4` | 宽带没有原生稳定 IPv6 时保持 `prefer_ipv4`（优先返回 IPv4，减少卡顿） |
| **缓存容量** | `4096` | DNS 结果缓存条数，保持默认即可 |
| **reverse_mapping** | 真实 IP 模式下自动锁定开启 | 用于在真实 IP 模式下反查记录域名，让日志和基于域名的规则更准确 |

---

### 2. 核心抉择：FakeIP vs 真实 IP（redir-host）

> **注意**：DNS 模式和入站模式（TUN/Mixed）完全独立，可以随便混搭！

| 对比项 | **真实 IP（`redir-host`，Ackwrap 默认）** | **FakeIP** |
| --- | --- | --- |
| **工作原理** | 真实向 DNS 服务器查询，返回真实公网 IP。 | 瞬间返回保留假 IP（IPv4 `198.18.0.1/16`、IPv6 `fc00::/18`），软件马上建连，核心在底层按原域名匹配路由和向远端发起连接。 |
| **优点** | 兼容性极好，NAS、Docker、内网设备、Ping 测试全无障碍。 | 几乎零 DNS 等待时间；哪怕某软件不听话强行用假 IP 也能被核心接管，彻底防 DNS 泄漏。 |
| **缺点/注意事项** | 极少数客户端可能会把系统 DNS 缓存久留或自行发起额外 DNS 探测。 | 路由器后台域名、内网域名必须加到 **真实 IP 例外**，否则会拿到假 IP 导致进不去内网后台！ |
| **新手建议** | **默认用它，稳定省心** | 追求极致首包响应或重度防泄漏玩家可选 |

### 3. 实战：开启 FakeIP 时，一键排除 14 类局域网后台域名

如果你把右上角 **返回模式** 切换成了 **`FakeIP`**，强烈建议多做这一步：

![Ackwrap 真实 IP 例外管理弹窗](../image/web-dns-exceptions.zh-CN.png)

1. 先确保下方的 **DNS 服务器** 列表里已经启用了至少 1 个非 FakeIP 服务器（比如点 **加入内置 Server** 加一个 `阿里 DoH` 或 `local`）；
2. 点击 **DNS 模式** 卡片左下角的 **`真实 IP 例外`** 按钮；
3. 点击右上角 **`加入常见例外预设`**，系统会一键把 `localhost`、`lan`、`local`、`miwifi.com`、`tplogin.cn`、`router.asus.com` 等 14 个内网与路由器常见域名加到真实 IP 例外里，再也不怕开了 FakeIP 连不上路由器后台！

---

### 4. DNS 服务器、Hosts 静态映射与 DNS 规则

- **DNS 服务器**：可通过下拉框 **`加入内置 Server`** 一键添加阿里、腾讯 DNSPod、Cloudflare、Google、Quad9、114 等 14 个常用 DoH/UDP 服务器；支持 `udp`、`tcp`、`https`、`tls`、`quic`、`h3`、`local`、`hosts`、`dhcp`、`rcode` 等类型及单独指定 `Detour`（走直连还是走代理）。
- **Hosts 静态映射**：相当于可视化 `/etc/hosts`，把精确域名写死到指定 IPv4/IPv6（最多 16 个，例如图中的 `router.example.net -> 192.0.2.1`），优先级高于所有 DNS 规则与 FakeIP，零网络请求瞬间返回。
- **DNS 规则**：从上到下匹配，可按 `domain`、`domain_suffix`、`geosite`、`rule_set`、`query_type` 等分流解析（例如国内域名交给阿里 DoH 直连解析、海外交给 Cloudflare DoH 代理防污染），支持自定义 `Rewrite TTL` 与单独禁用某条规则的缓存。

---

<p align="center">
  <a href="./StrategyGroups.zh-CN.md">&larr; 上一篇：4. 节点分组与代理策略</a> &middot;
  <a href="./UsageGuide.zh-CN.md">返回总目录</a> &middot;
  <a href="./ConfigurationAndMonitoring.zh-CN.md">下一篇：6. 配置生成与日志监控 &rarr;</a>
</p>
