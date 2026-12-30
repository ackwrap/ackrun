<p align="center">
  <a href="./README.md">English</a> &middot; <strong>简体中文</strong>
</p>

<h1 align="center">Ackwrap</h1>

<p align="center">
  <strong>面向 sing-box 的本地优先控制台。</strong><br>
  在 OpenWrt、Windows、Linux、macOS 上统一管理订阅、节点、策略、DNS、路由与运行中的核心。
</p>

<p align="center">
  <a href="https://github.com/ackwrap/ackrun/releases/latest"><img alt="Latest release" src="https://img.shields.io/github/v/release/ackwrap/ackrun?display_name=tag&style=flat-square&label=Release&color=2563eb"></a>
  <a href="./LICENSE"><img alt="MIT License" src="https://img.shields.io/github/license/ackwrap/ackrun?style=flat-square&color=0f766e"></a>
  <img alt="Stars" src="https://img.shields.io/github/stars/ackwrap/ackrun?style=flat-square&color=f59e0b">
  <img alt="Downloads" src="https://img.shields.io/github/downloads/ackwrap/ackrun/total?style=flat-square&color=10b981">
  <img alt="Go and Vue" src="https://img.shields.io/badge/Go%20%2B%20Vue-Local--first-334155?style=flat-square">
</p>

<p align="center">
  <img alt="OpenWrt" src="https://img.shields.io/badge/OpenWrt-00B5E2?style=flat-square&logo=openwrt&logoColor=white">
  <img alt="Windows" src="https://img.shields.io/badge/Windows-0078D4?style=flat-square">
  <img alt="Linux" src="https://img.shields.io/badge/Linux-FCC624?style=flat-square&logo=linux&logoColor=black">
  <img alt="macOS" src="https://img.shields.io/badge/macOS-000000?style=flat-square&logo=apple&logoColor=white">
</p>

<p align="center">
  <a href="#实时预览">实时预览</a> &middot;
  <a href="#安装">安装</a> &middot;
  <a href="#功能">功能</a> &middot;
  <a href="#桌面版-ai-工作台">AI 工作台</a> &middot;
  <a href="#工作原理">工作原理</a> &middot;
  <a href="./usage/UsageGuide.zh-CN.md">使用说明</a> &middot;
  <a href="#文档">文档</a> &middot;
  <a href="#开发">开发</a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="./image/desktop.zh-CN.png">
    <source media="(prefers-color-scheme: light)" srcset="./image/desktop-light.zh-CN.png">
    <img src="./image/desktop.zh-CN.png" width="100%" alt="Ackwrap 桌面端">
  </picture>
</p>

Ackwrap 把远程订阅与本地导入转换成经过校验的 sing-box 运行时。Go 服务负责解析、过滤、持久化、配置生成、校验与核心控制；Vue 控制台保持轻量。桌面端在同一服务之上提供原生 Flutter 窗口与平台服务集成；OpenWrt 安装包将服务、LuCI 入口与 procd 集成打包进单个 IPK。

## 亮点

<table>
  <tr>
    <td width="33%" valign="top"><strong>🧩 统一节点流水线</strong><br><sub>解析远程订阅与本地导入，应用过滤，并保持节点身份稳定。</sub></td>
    <td width="33%" valign="top"><strong>🛡️ 变更先校验</strong><br><sub>生成候选配置，用内嵌核心校验后再重载运行时，失败时保留旧配置。</sub></td>
    <td width="33%" valign="top"><strong>📊 运行时可见</strong><br><sub>核心状态、日志、连接、流量、同步进度与失败原因集中展示。</sub></td>
  </tr>
  <tr>
    <td width="33%" valign="top"><strong>🌐 路由与 DNS</strong><br><sub>Geo 资源、规则订阅、策略组、FakeIP、TUN 与流量泄漏保护。</sub></td>
    <td width="33%" valign="top"><strong>🖥️ 四平台支持</strong><br><sub>OpenWrt、Windows、Linux、macOS 原生打包与服务集成。</sub></td>
    <td width="33%" valign="top"><strong>🧠 <a href="#协议扩展">内嵌核心</a></strong><br><sub>在 sing-box 基础上新增 Tsubasa 出站，恢复 ShadowsocksR（SSR）出站，并支持 VLESS 加密。</sub></td>
  </tr>
  <tr>
    <td colspan="3"><strong>🤖 <a href="#桌面版-ai-工作台">桌面版 AI 工作台</a> · Beta</strong><br><sub>按 Git 分支追踪每条会话的 Token 用量，及时发现上下文即将用满的任务。无需启动 AI 网关。</sub></td>
  </tr>
</table>

## 实时预览

<p align="center">
  <img src="./image/demo.zh-CN.gif" width="100%" alt="Ackwrap 桌面端实时预览">
</p>

<p align="center"><sub>真实桌面端与合成数据：连接竞速动画、实时流量与运行统计。<a href="./image/desktop.zh-CN.png">查看全尺寸截图</a></sub></p>

## 平台

| 平台 | 安装包 | 服务模式 | 指南 |
|---|---|---|---|
| **OpenWrt** | `ackwrap_<version>-1_<arch>.ipk` | procd + LuCI + UCI | [OpenWrt 安装](install/openwrt.md) |
| **Windows** | `ackwrap_<version>_windows_amd64.exe` | Windows 服务 + 托盘 | [Windows 安装](install/windows.md) |
| **Linux** | `ackwrap_<version>_linux_amd64.deb` / `.rpm` | systemd | [Linux 安装](install/linux.md) |
| **macOS** | `ackwrap_<version>_macos_<arch>.pkg` | launchd | [macOS 安装](install/macos.md) |

OpenWrt 安装包随 [GitHub Releases](https://github.com/ackwrap/ackrun/releases/latest) 发布。桌面安装包在目标系统上使用 [`build_desktop.py`](build_desktop.py) 构建；各安装指南包含完整命令与依赖说明。

## 截图

<table>
  <tr>
    <td width="50%" align="center">
      <a href="./image/web-subscriptions.zh-CN.png"><picture>
        <source media="(prefers-color-scheme: dark)" srcset="./image/web-subscriptions.zh-CN.png">
        <source media="(prefers-color-scheme: light)" srcset="./image/web-subscriptions-light.zh-CN.png">
        <img src="./image/web-subscriptions.zh-CN.png" width="100%" alt="Ackwrap Web 控制台订阅管理">
      </picture></a><br>
      <sub><strong>Web 控制台</strong> · 流量额度、到期时间、定时同步与本地导入</sub>
    </td>
    <td width="50%" align="center">
      <a href="./image/web-rules.zh-CN.png"><picture>
        <source media="(prefers-color-scheme: dark)" srcset="./image/web-rules.zh-CN.png">
        <source media="(prefers-color-scheme: light)" srcset="./image/web-rules-light.zh-CN.png">
        <img src="./image/web-rules.zh-CN.png" width="100%" alt="Ackwrap Web 控制台规则管理">
      </picture></a><br>
      <sub><strong>Web 控制台</strong> · 路由规则、Geo 数据库与规则订阅</sub>
    </td>
  </tr>
</table>

<p align="center"><sub>桌面端：Windows、Linux、macOS；Web 控制台：OpenWrt 及任意浏览器。亮色/暗色截图跟随系统主题自动切换。截图使用合成数据，不包含真实节点、订阅或地址。</sub></p>

## 功能

| 模块 | 能力 |
|---|---|
| **订阅** | 远程订阅、本地/手动导入、定时同步、自定义 User-Agent 与同步失败报告。 |
| **节点** | 支持 16 种节点协议，可导入 Clash YAML、sing-box JSON、Base64 编码或纯文本的 URI 列表。提供过滤器、稳定 UID、国旗、延迟测试、批量改名与启用/优选控制。 |
| **分组与策略** | 按订阅/协议动态分组、手动成员、selector、URLTest、fallback 与策略健康检查。 |
| **路由** | 手动规则、规则订阅、GeoIP/GeoSite 资源、Clash rule-provider 转换、优先级排序与生成预览。 |
| **DNS 与 TUN** | DNS 服务器、真实 IP 规则、FakeIP、泄漏保护、入站模式与流量绕过规则。 |
| **配置** | 模块化预览、完整 JSON 预览、校验、备份、恢复、应用、重载与进程/直连环路保护。 |
| **运维** | 核心生命周期控制、WebSocket 事件、日志、连接、流量、诊断与更新检查。 |
| **远程访问** | 内置应用 MCP 与 SSH MCP 端点，使用独立 Token，默认关闭。 |
| **组网** | 可选 AckTier 节点、入网申请、ACL 策略审阅与签名发布。 |
| **[AI 工作台](#桌面版-ai-工作台)** | 桌面端专属。分析本机 Agent 用量、监控与压缩上下文、整理会话，也可管理客户端、模型和本机 AI 网关。 |
| **内嵌运行时** | [固定版本的 sing-box 与 Ackwrap 补丁](core/README.md)，无需单独安装 sing-box。 |

### 协议扩展

与项目锁定的上游 sing-box 版本相比，Ackwrap 的内嵌核心提供以下出站扩展。

| 协议 | 分享链接前缀 | Ackwrap 的扩展 |
|---|---|---|
| **Tsubasa** | `tsubasa://` | 新增出站，通过 UDP 承载 TCP 和 UDP 流量，支持多路径传输、备用服务器和前向纠错（FEC）。 |
| **ShadowsocksR（SSR）** | `ssr://` | 恢复出站，支持 TCP 和原生 SSR UDP 转发，UDP 目标可使用域名。 |
| **VLESS** | `vless://` | 扩展已有出站，支持通过 `encryption` 参数配置 VLESS 协议层加密。 |

## 桌面版 AI 工作台

在 Windows、Linux 或 macOS 桌面端，打开 **AI 工作台 → 总览 → 扫描本机 Agents**。首次扫描即可查看当前用户的会话和用量，无需配置供应商、填写 API 密钥或启动 AI 网关。

支持读取 **Codex、Claude Code、OpenCode、Cursor、Antigravity CLI、Gemini CLI 和 Grok Build** 的本机记录。可用的用量和上下文数据取决于各客户端记录的内容。

| 想了解什么 | 在哪里查看 |
|---|---|
| 哪个项目最耗 Token？ | 在 **用量统计** 选择时间范围，按 Agent、项目、Git 分支、模型或日期查看，再点进具体会话。费用仅按已知价格估算。 |
| 哪些会话快用满上下文了？ | 在 **会话监控** 查看上下文占比、剩余容量和每轮增长。可开启记录变化提醒，自定义阈值。 |
| 哪些记录值得整理？ | 在 **整理建议** 查看大输入、重复工具调用、长期闲置和大文件的判断依据。可暂缓或归档，原会话和历史用量保留。 |
| 如何找回之前的任务？ | 在 **会话** 按标题、项目、分支或模型搜索，预览对话并定位原始记录。 |

**原生上下文压缩** 由原客户端执行。工作台会自动查找 Codex 和 OpenCode 的本机服务。对支持的会话，可手动压缩，也可开启自动压缩，在上下文占比达到设定阈值且会话空闲时执行。Claude Code 和 Antigravity CLI 支持手动压缩。压缩可能消耗模型额度，并用摘要替换部分上下文。

**客户端与模型管理** 支持查看已安装客户端的当前模型、从项目目录启动终端、按项目分配 MCP 服务和技能。还可导入支持的本机账号，拉取供应商模型、同步参考价格，或发现本机 Ollama 和 LM Studio 的模型。需要统一转发请求时，可启用本机 AI 网关，配置模型路由、故障回退和预算提醒。

> 本机扫描只读原始记录，不上传对话。安装版在本机缓存标题、路径、模型和用量，再次打开时直接显示。标题可能取自首条提问。选择 **关闭索引** 可清除缓存，原始记录不受影响。

## 安装

### OpenWrt

下载对应架构的 IPK，复制到路由器并安装：

```sh
scp ackwrap_<version>-1_x86_64.ipk root@192.168.1.1:/tmp/ackwrap.ipk
ssh root@192.168.1.1 'opkg install /tmp/ackwrap.ipk'
```

然后打开 **LuCI > 服务 > Ackwrap**，用启动按钮建立已认证会话。amd64 路由器使用 `x86_64`，arm64 路由器使用 `aarch64_generic`。依赖、TUN、升级与恢复见 [OpenWrt 安装](install/openwrt.md)。

### Windows、Linux 与 macOS

在目标系统上构建安装包：

```sh
python build_desktop.py --target windows --arch amd64 --version 1.5.0
python build_desktop.py --target linux   --arch amd64 --version 1.5.0
python build_desktop.py --target macos   --arch arm64 --version 1.5.0
```

命令会依次构建前端、Go 服务与 Flutter 桌面端，并打包为对应平台的服务安装包。首次访问、Token 获取与卸载步骤见：

- [Windows](install/windows.md) — 安装器、服务、托盘、Wintun
- [Linux](install/linux.md) — deb/rpm、systemd、GTK 面板
- [macOS](install/macos.md) — pkg、launchd、Gatekeeper 说明

## 工作原理

```mermaid
flowchart LR
    A[远程订阅<br/>本地导入] --> B[解析与过滤]
    B --> C[(SQLite 节点池)]
    C --> D[节点分组]
    D --> E[策略组]
    E --> F[路由、DNS 与 TUN]
    F --> G[配置生成器]
    G --> H{内嵌核心校验}
    H -->|通过| I[生效配置]
    H -->|失败| J[保留旧配置]
    I --> K[定制 sing-box 运行时]
```

解析、过滤、同步、持久化、配置生成、校验与运行时控制都在 Go 服务内完成。REST 触发操作，WebSocket 上报进度与最终状态。修改规则、策略、DNS 或节点后，服务自动生成、校验并应用配置。专用设备的固定出口、直连白名单或保护范围有变化时，需先确认。已停止的核心会在下次启动时使用通过校验并获准应用的配置。

### 技术栈

| 层次 | 技术 |
|---|---|
| 控制台 | Vue 3、TypeScript、Vite、Tailwind CSS 4、DaisyUI |
| 桌面端 | Flutter 与 Dart，原生 Windows、Linux、macOS runner |
| 服务 | Go、Gin、modernc SQLite、Gorilla WebSocket、robfig/cron |
| 运行时 | sing-box，叠加 Ackwrap 有序补丁与内嵌库 |
| 存储 | 本地 SQLite 与文件系统缓存 |
| OpenWrt | procd、UCI、LuCI 与 iStoreOS 元数据 |

## 文档

### 安装

- [OpenWrt](install/openwrt.md) · [Windows](install/windows.md) · [Linux](install/linux.md) · [macOS](install/macos.md)
- [平台总览](install/README.md) — 安装包、端口、数据目录与依赖

### 使用指南

从 [Ackwrap 使用指南总目录](usage/UsageGuide.zh-CN.md) 开始，按模块分篇阅读（含配套截图）：

- [1. 安装、首次访问与快速配置](usage/GettingStarted.zh-CN.md) — 四平台端口与数据目录、`service-token` 获取、7 步初始配置流程
- [2. 控制面板详解](usage/ControlPanel.zh-CN.md) — 核心控制、定时重启、Mixed 认证、代理/入站模式与内置策略组工作台
- [3. 订阅管理与节点列表](usage/SubscriptionsAndNodes.zh-CN.md) — 远程订阅、本地导入、协议支持、节点过滤、测速与路由追踪/出口 IP
- [4. 节点分组与代理策略](usage/StrategyGroups.zh-CN.md) — 全球直连、智能快速配置、手动/自动测速策略
- [5. 规则管理与 DNS 管理](usage/RulesAndDns.zh-CN.md) — 分流规则、WebUI 专属设备规则、Geo 查询、FakeIP 与真实 IP
- [6. 配置生成与日志监控](usage/ConfigurationAndMonitoring.zh-CN.md) — 生成参数、9 大模块预校验、保存与重载闭环、核心/应用日志
- [7. 设置中心](usage/Settings.zh-CN.md) — 测速、NTP、OpenWrt 防火墙防泄漏、流量排除、实验性功能、更新镜像与 MCP
- [8. 高级功能与平台差异](usage/AdvancedTools.zh-CN.md) — 节点入口、AckTier 组网、SSH 工作台与 sing-box 服务端部署、WebUI 与桌面端对比
- [9. 常见问题与故障恢复](usage/TroubleshootingAndMaintenance.zh-CN.md) — 常见故障排查、`network-repair` 网络修复与完整备份迁移

### 集成

- [应用 MCP](usage/Mcp.md) — 从 MCP 客户端控制 Ackwrap
- [SSH MCP](usage/SshMcp.md) — 远程 Shell 与文件传输工具
- [AckTier 组网](usage/AckTier.md) — 入网、策略与签名发布

### 构建与内部实现

- [开发](DEVELOPMENT.md) — 依赖、本地运行、打包与发布
- [内嵌核心](backend/EMBEDDED-CORE.md) — 补丁栈、校验与分发说明
- [核心补丁](core/README.md) — 针对上游 sing-box 的有序补丁

> 使用指南全部 10 篇文档均已同步提供简体中文与英文双语版本；分平台详细安装说明及 MCP / AckTier 底层专题文档目前以英文维护。

## 开发

```sh
git submodule update --init -- sing-box acktier

cd backend
python scripts/embedded-core.py build ./...
python scripts/embedded-core.py test ./...
python scripts/embedded-core.py vet ./...

npm --prefix ../frontend ci
npm --prefix ../frontend run build
```

分别启动后端与前端：

```sh
# backend/
ACKWRAP_LISTEN_ADDR=127.0.0.1:8080 python scripts/embedded-core.py run ./cmd/server

# frontend/
npm run dev
```

前端开发服务器监听 `http://127.0.0.1:5173`，并将 API 请求代理到 `8080`。桌面端开发与打包命令见 [DEVELOPMENT.md](DEVELOPMENT.md)。

## 安全

Ackwrap 的数据库与缓存保存在本机。桌面服务只监听回环地址：Windows 由系统分配端口，面板自动读取；Linux 和 macOS 使用 `127.0.0.1:18080`。OpenWrt 包监听配置端口（默认 `8080`），应保持在路由器防火墙之后。管理 API 与两个 MCP 端点属于不同信任边界：MCP 默认关闭，需要独立 Bearer Token，并且只接受本地或局域网直连。HTTP 不提供传输加密，请使用可信局域网、VPN 或 SSH 隧道。对外暴露前请阅读 [应用 MCP](usage/Mcp.md) 与 [SSH MCP](usage/SshMcp.md)。

## 许可证

Ackwrap 自有代码采用 [MIT License](./LICENSE)。第三方代码与素材保留各自许可证。链接 sing-box 的构建产物需遵守其 GPLv3 分发要求；分发前请阅读[内嵌核心说明](backend/EMBEDDED-CORE.md)。
