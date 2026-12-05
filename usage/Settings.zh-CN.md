<p align="center">
  <a href="./Settings.md">English</a> &middot; <strong>简体中文</strong>
</p>

# 7. 设置中心（6 大标签页全解）

设置中心管着软件的“全局底层习惯”：语言、测速标准、时间同步、路由器防火墙接管、绕过直连规则、实验缓存、在线更新与 AI 控制接口。

---

## 1. 常规设置（`#general`）

![Ackwrap 常规设置界面](../image/web-settings.zh-CN.png)

> 主题预览：[浅色奶油主题截图](../image/web-settings-light.zh-CN.png)

| 模块 | 参数与默认值 | 作用与新手建议 |
| --- | --- | --- |
| **显示语言** | `简体中文` / `English` | WebUI 保存在后端；桌面端保存在本地并同步切换托盘菜单语言 |
| **连通性测速** | 默认 `http://www.gstatic.com/generate_204`，间隔 `300` 秒（`60`–`3600` 秒） | 节点组、策略组自动 `urltest` 和控制台测速统一用这里。可按需切换为 Cloudflare/Apple 204 或添加自定义 HTTPS 测速 URL |
| **GeoIP Provider** | 内置 `ipapi.is`、`IP.SB`、`IPInfo` 等 6 个 | 给 **节点管理 → 出口 IP / 路由追踪** 查归属地用，可设为默认或添加自定义 HTTPS 接口 |
| **NTP 时间同步** | 默认启用：`time.apple.com:123`，每 `30m`，走 `direct` | **强烈建议保持开启**！VLESS REALITY 与 TLS 协议对设备系统时间高度敏感，时间不准会直接导致节点连不上 |
| **核心与 Geo 设置** | 启动时运行内嵌核心（默认开）；Geo 来源默认 `SagerNet` | 路由/电脑开机时是否自动拉起核心；Geo 来源可选 `SagerNet` 或 `Loyalsoldier`（缺分类时自动回退） |

---

## 2. 网络与防火墙（`#network`，OpenWrt 透明代理控制）

![Ackwrap OpenWrt 网络与防火墙设置界面](../image/web-settings-network.zh-CN.png)

这一页专为 **OpenWrt / Linux 路由器** 的透明代理与设备防泄漏设计（在 Windows/macOS 上仅做状态参考展示）：

- **TUN 与 dnsmasq 本机核验**：直观告诉你底层 `tun0` 网卡与路由器 `dnsmasq` 接管是否就绪。
- **接管 dnsmasq（默认开，停核心后可切换）**：  
  作用是让路由器接管下游局域网设备与 Docker 容器的 DNS 请求转发进 `sing-box` 分流。**OpenWrt TUN 模式建议保持开启**；核心停止时会自动还原 `dnsmasq`。
- **真实 IP Ping 直连（默认关，停核心后可切换）**：  
  在 TUN 模式下让真实的 IPv4/IPv6 Ping 绕过代理直连（设备规则优先级仍高于它，且不包含 FakeIP）。
- **设备常驻防泄漏（`fw4` 持久防护）**：  
  - **作用**：只要开启，即使你把 `sing-box` 核心甚至 Ackwrap 服务停了，路由器底层防火墙（`/etc/ackwrap-protection/guard.nft`）也会**死守门禁，阻止受保护设备向宽带 WAN 口偷偷发包泄漏真实流量**（同时正常放行局域网互访和接口绕过）。
  - **使用要求**：MAC 地址设备规则必须开启此项；需要规则模式 + TUN/TUN+Mixed，且**必须关闭路由器上的软件/硬件流量加速（Flow Offloading）**。若遇到升级或故障残留导致保护异常，页面提供一键 **重新应用防护** 与 **解除残留保护**。

---

## 3. 流量排除（`#bypass`）

![Ackwrap 流量排除设置界面](../image/web-settings-bypass.zh-CN.png)

当你希望某些本地软件、虚拟网卡或内网网段**彻底绕过透明代理**（不进入 `sing-box` 接管）时，来这里添加规则：

- **支持 5 种排除类型**：`进程名称（process_name）`、`网络接口（interface）`、`目标 IP/CIDR（ip_cidr）`、`来源 IP/CIDR（source_ip_cidr）`、`域名后缀（domain_suffix）`。
- **内置安全防环路**：系统永远会自动排除 `ackwrap` 自身进程、所有已启用节点的服务器真实 IP/域名以及 `AckTier` 异地组网接口（不用你手动加！）。
- **出厂预置排除项**：已经贴心地预填了 `easytier-core`、`easytier-tun` 以及三大内网网段 `10.0.0.0/8`、`172.16.0.0/12`、`192.168.0.0/16`，防止组网和访问路由器/NAS 变卡或死循环。
- *注意：修改 `网络接口` 排除项前需先停止核心；MAC 绑定设备规则不能与接口或来源 IP 排除同时开启。*

---

## 4. 实验性功能（`#experimental`）

![Ackwrap 实验性功能设置界面](../image/web-settings-experimental.zh-CN.png)

- **Clash API**：现已强制安全绑定到本机 **`127.0.0.1`**（默认端口 `9090`，可选随机生成 32 位密钥）。*切记：端口 `9097` 为 Ackwrap 内部运行时保留，切勿填成 `9097`！*
- **缓存文件（`cache_file`）**：默认启用并勾选 **缓存 FakeIP** 与 **持久化完整 DNS 缓存**（保存在数据目录的 `cache.db`），重启核心后直接复用缓存，秒开网页不卡顿。

---

## 5. 检查更新（`#update`）

- 面向 OpenWrt 平台提供一键检查 GitHub 最新版本并在线更新 IPK（**WebUI、Go 后端和内嵌 `sing-box` 核心三合一整体升级**，升级完自动刷新页面）。
- **下载加速**：如果路由器直连 GitHub 下载固件太慢，可在下方 **下载加速** 切换内置镜像（`gh-proxy.com`、`ghproxy.vip`、`ghfast.top`）或填自己的代理前缀保存。*(版本检查直连 GitHub API，安装包下载严格走你选定的加速通道。)*

---

## 6. MCP（`#mcp` — 应用控制 MCP）

![Ackwrap 应用 MCP 设置界面](../image/web-settings-mcp.zh-CN.png)

想让 AI 助手（支持 Streamable HTTP MCP 的客户端）帮你自动查节点、加规则、看配置或重生成？
1. 默认处于**关闭**状态，需要时勾选 **`启用 MCP`** 并点 **保存**；
2. 点击 **生成 Token**（明文只显示一次，务必立刻复制保存；更换 Token 后旧值立即作废）；
3. 展开底部的 **客户端配置** 或点 **复制配置模板** 贴入你的 AI 客户端即可。
4. **安全铁律**：MCP 端点（`/mcp`）**仅允许本机或同一局域网设备直连**，拒绝任何反向代理转发头，且绝对不接受登录 Cookie 或管理 API Token。详细参数与工具说明见 [应用 MCP 接入指南](Mcp.md)。

---

<p align="center">
  <a href="./ConfigurationAndMonitoring.zh-CN.md">&larr; 上一篇：6. 配置生成与日志监控</a> &middot;
  <a href="./UsageGuide.zh-CN.md">返回总目录</a> &middot;
  <a href="./AdvancedTools.zh-CN.md">下一篇：8. 高级功能与跨端差异 &rarr;</a>
</p>
