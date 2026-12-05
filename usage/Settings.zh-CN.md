<p align="center">
  <a href="./Settings.md">English</a> &middot; <strong>简体中文</strong>
</p>

# 7. 设置中心（6 大分类）

设置中心按顶部的 **6 个功能标签页** 管理全局基础参数、OpenWrt 网络接管、流量排除规则、实验性功能、版本更新与 MCP 远程控制接口。

---

## 1. 常规设置（`#general`）

![Ackwrap 常规设置界面](../image/web-settings.zh-CN.png)

> 主题预览：[浅色奶油主题截图](../image/web-settings-light.zh-CN.png)

| 设置区块 | 默认值 | 功能说明与配置建议 |
| --- | --- | --- |
| **显示语言** | `简体中文` / `English` | WebUI 保存至后端；桌面端保存为本地偏好并同步更新系统托盘菜单文字 |
| **连通性测速** | 地址 `http://www.gstatic.com/generate_204`，间隔 `300` 秒（`60`–`3600` 秒） | 节点组、策略组 `urltest` 与后台健康检查统一使用此配置；支持启用内置目标或添加自定义 HTTPS 测试 URL |
| **GeoIP Provider** | 内置 `ipapi.is`、`IP.SB`、`IPInfo` 等 6 项 | 为 **节点管理 → 出口 IP / 路由追踪** 提供归属地查询；支持切换默认源或添加自定义 HTTPS API（由后端直连请求） |
| **NTP 时间同步** | 默认启用：`time.apple.com:123`，间隔 `30m`，出站 `direct` | **建议保持开启**。VLESS REALITY 与 TLS 协议依赖精确的系统时间，时钟偏差过大会导致连接握手失败 |
| **核心与 Geo 设置** | 启动时运行内嵌核心（默认开启）；Geo 来源默认 `SagerNet` | 控制冷启动时是否自动拉起核心；Geo 来源支持 `SagerNet` 与 `Loyalsoldier`（缺失分类时自动回退 `SagerNet`） |

---

## 2. 网络与防火墙（`#network`，OpenWrt 透明代理）

![Ackwrap OpenWrt 网络与防火墙设置界面](../image/web-settings-network.zh-CN.png)

此标签页用于管理 **OpenWrt / Linux 路由器** 的透明代理与设备防泄漏机制（在 Windows 与 macOS 上仅用于查看基础状态）：

- **TUN 与 dnsmasq 本机核验**：实时显示底层 `tun0` 接口与路由器 `dnsmasq` 接管的本机检查结果。
- **接管 dnsmasq（默认开启，停止核心后可修改）**：  
  在 TUN 或 TUN+Mixed 模式下接管局域网设备与 Docker 容器的 DNS 请求转发至 `sing-box`；核心停止时自动还原系统原配置。
- **真实 IP Ping 直连（默认关闭，停止核心后可修改）**：  
  在 TUN 模式下允许真实 IPv4/IPv6 ICMP Ping 绕过代理直连（设备规则仍优先，且不包含 FakeIP）。
- **设备常驻防泄漏（`fw4` 持久防护）**：  
  - **作用**：开启后会在系统防火墙写入持久规则（`/etc/ackwrap-protection/guard.nft`），即使 `sing-box` 核心或 Ackwrap 服务停止，仍会阻止受保护设备向 WAN 口直连发出外网流量，同时保持局域网与接口绕过规则不受阻断。
  - **前提条件**：使用 MAC 地址绑定设备规则时必须开启此项；需处于规则模式 + TUN/TUN+Mixed，且需关闭路由器上的软件与硬件流量加速（Flow Offloading）。若出现状态异常，可通过页面上的 **重新应用防护** 或 **解除残留保护** 进行恢复。

---

## 3. 流量排除（`#bypass`）

![Ackwrap 流量排除设置界面](../image/web-settings-bypass.zh-CN.png)

用于配置绕过透明代理、直接放行的流量条件，支持 **5 种类型**：`进程名称（process_name）`、`网络接口（interface）`、`目标 IP/CIDR（ip_cidr）`、`来源 IP/CIDR（source_ip_cidr）`、`域名后缀（domain_suffix）`。

- **内置防环路保护**：系统会自动绕过 `ackwrap` 自身进程、所有已启用节点服务器的解析 IP/域名，以及 `AckTier` 异地组网接口，无需手动添加。
- **默认预置规则**：包含 `process_name: easytier-core`、`interface: easytier-tun` 以及内网网段 `10.0.0.0/8`、`172.16.0.0/12`、`192.168.0.0/16`。
- *注意事项*：调整 `网络接口` 排除项前须先停止核心；MAC 地址设备规则无法与接口排除或来源 IP 排除规则同时启用。

---

## 4. 实验性功能（`#experimental`）

![Ackwrap 实验性功能设置界面](../image/web-settings-experimental.zh-CN.png)

- **Clash API**：当前版本强制绑定至本机回环地址 **`127.0.0.1`**（默认端口 `9090`，支持配置或随机生成 32 位可选密钥）。端口 **`9097`** 为 Ackwrap 内嵌运行时接口保留，不可占用。
- **缓存文件（`cache_file`）**：默认启用并持久化 **缓存 FakeIP** 与 **持久化完整 DNS 缓存**（写入数据目录下的 `cache.db`），用于重启后保留映射状态。

---

## 5. 检查更新（`#update`）

提供 OpenWrt 平台的 GitHub 版本检查与一键原地升级（将 WebUI、Go 后端与内嵌 `sing-box` 核心打包为单个 IPK 协同更新）。
- **下载加速**：支持切换内置 GitHub 下载镜像（`gh-proxy.com`、`ghproxy.vip`、`ghfast.top`）或自定义镜像前缀。版本信息查询直连 GitHub API，安装包下载严格通过所选镜像发起且不回退直连。

---

## 6. MCP（`#mcp` — 应用控制 MCP）

![Ackwrap 应用 MCP 设置界面](../image/web-settings-mcp.zh-CN.png)

用于在受信任环境下开放 Streamable HTTP MCP 接口（`/mcp`），供兼容 MCP 协议的 AI 客户端管理订阅、节点、分组、规则、DNS、配置与核心启停：
1. 默认处于**关闭**状态；勾选 **`启用 MCP`** 并点击 **保存**。
2. 点击 **生成 Token** 获取专属 Bearer Token（明文仅展示一次，更换后旧 Token 立即失效）。
3. 复制界面提供的地址或客户端配置模板即可接入。
4. **安全边界**：该端点仅接受本机回环或局域网私网直连访问，拒绝反向代理转发头（如 `X-Forwarded-For`），且不接受管理 API Token 或浏览器 Cookie。详见 [应用 MCP 接入指南](Mcp.md)。

---

<p align="center">
  <a href="./ConfigurationAndMonitoring.zh-CN.md">&larr; 上一篇：6. 配置生成与日志监控</a> &middot;
  <a href="./UsageGuide.zh-CN.md">返回总目录</a> &middot;
  <a href="./AdvancedTools.zh-CN.md">下一篇：8. 高级功能与平台差异 &rarr;</a>
</p>
