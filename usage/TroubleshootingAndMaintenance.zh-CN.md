<p align="center">
  <a href="./TroubleshootingAndMaintenance.md">English</a> &middot; <strong>简体中文</strong>
</p>

# 9. 常见问题与故障恢复

本篇汇总了常见运行异常的排查方法、异常断网时的修复命令，以及重装或跨设备迁移时的完整备份指南。

---

## 一、常见问题排查（现象 → 原因 → 解决方法）

| 现象 | 原因 | 解决方法 |
| --- | --- | --- |
| **1. 修改分流规则或代理策略后，流量路由未发生变化** | 规则与策略变更默认以草稿形式保存在数据库中 | 前往 **[配置生成](ConfigurationAndMonitoring.zh-CN.md) → 保存当前生成结果**，然后回到 **[控制面板](ControlPanel.zh-CN.md) → 重载配置** |
| **2. 代理模式或入站模式按钮不可点击，右侧显示锁定图标** | 核心运行期间禁止直接更改入站或代理模式 | 先点击控制面板 `...` 菜单中的 **停止核心**，修改模式后再点击 **启动核心** |
| **3. 开启 TUN 模式后，Windows / macOS 上的 Chrome 无法加载网页** | Chrome 的本地网络访问检查拦截了 TUN/FakeIP 请求 | 访问 `chrome://flags/#local-network-access-check`，设为 **Disabled** 并重启 Chrome（参见 [FakeIP 常见问答](qa/fakeip.md)） |
| **4. OpenWrt 启用 TUN 后，路由器上的 Docker 容器无法通过代理** | 未启用 `dnsmasq` DNS 接管 | 前往 **[设置 → 网络与防火墙](Settings.zh-CN.md#2-网络与防火墙networkopenwrt-透明代理)**，确保已开启 **接管 dnsmasq** |
| **5. 关闭桌面端窗口后，代理网络依然处于生效状态** | 关闭窗口仅最小化至系统托盘或保持后台服务运行，不会停止核心 | 请在 **控制面板** 或系统托盘菜单中执行 **停止核心** |
| **6. 启用 FakeIP 后无法访问路由器管理后台或内网 NAS** | 内网或路由器域名未加入真实 IP 例外，返回了虚拟地址 | 在 **DNS 管理 → 真实 IP 例外** 点击 **加入常见例外预设**（添加 14 项局域网后缀），保存后重新生成并重载配置 |
| **7. VLESS REALITY 或 TLS 节点全部连接超时** | 设备系统时钟与服务端时间偏差过大 | 检查 **[设置 → 常规设置](Settings.zh-CN.md#1-常规设置general)** 中的 **NTP 时间同步** 是否已启用，并校准系统时间 |
| **8. 启动时提示端口冲突（`address already in use`）** | `8080`/`18080`（管理端）、`7890`（Mixed）或 `9090`（Clash API）端口已被占用 | 在 UCI、配置生成或实验性功能中修改冲突端口（Clash API 不可使用内部保留端口 `9097`） |
| **9. 远程订阅同步超时或返回错误，原有节点是否会被清空** | 订阅链接不可达或返回格式异常 | **不会**。同步失败时会显示具体错误信息并保留原有的有效节点列表 |
| **10. OpenWrt 启用「设备常驻防泄漏」后，受保护设备无法访问外网** | 核心未启动、路由器开启了流加速（Flow Offloading）或绑定节点异常 | 确认关闭软件/硬件流量加速；若需在核心停止状态下临时恢复直连，运行下文 `network-repair --force-reset` |
| **11. 桌面客户端首次启动提示连接失败或需要输入 Token** | 后台系统服务生成的随机管理 Token 尚未填入客户端 | 以管理员或 `root` 权限运行 `ackwrap service-token` 获取 64 位密钥，填入桌面端 **设置 → 连接设置** |
| **12. 配置预校验提示 `invalid public_key` 或协议不支持** | 导入节点参数残缺，或包含 `mieru` 等非订阅支持协议 | 根据报错中的 `outbound` 索引在节点列表禁用对应节点，重新生成并保存 |

---

## 二、网络与防火墙异常恢复（`network-repair`）

当设备异常断电或核心非正常退出，导致防火墙规则或策略路由残留并阻断正常网络连接时，可执行对应平台的恢复命令（**所有修复操作均会保留订阅、节点、规则与数据库数据**）：

### OpenWrt 路由器
1. 登录路由器后台，进入 **LuCI → 服务 → Ackwrap → 网络修复**：
   - 在核心停止状态下可执行常规修复；若进程异常卡死，点击 **强制修复**（清理残留 `sing-box` nftables、fw4 include、策略路由与表 `2022`，同时保留常驻设备防泄漏规则）。
   - 若因开启 **设备常驻防泄漏** 导致特定设备无法直连外网，执行 **强制重置**（命令行等同 `/etc/init.d/ackwrap network_repair --force-reset`），将一并移除 `/etc/ackwrap-protection/guard.nft`。

### Linux 桌面 / 服务端
```sh
sudo systemctl stop ackwrap
sudo /usr/bin/ackwrap network-repair --force
```

### macOS 桌面端
```sh
sudo launchctl bootout system/com.ackwrap.service
sudo "/Library/Ackwrap/ackwrap" network-repair --force
```
> 若需同时清除持久化的设备防泄漏规则，请将上述命令中的 `--force` 替换为 `--force-reset`。

---

## 三、每日自动备份与跨设备迁移

### 1. 每日自动备份机制
每次执行配置保存应用或恢复操作前，系统均会在 `<数据目录>/config/backup/` 下自动生成当日去重备份（命名格式为 `<配置名>.YYYYMMDD.bak.json`，权限 `0600`）。桌面端用户可直接在“配置”页面的 **备份与恢复** 弹窗中一键恢复历史备份，恢复前系统会先调用内嵌核心执行校验。

### 2. 迁移或重装前需备份的核心文件

迁移前请**先停止 Ackwrap 服务与核心**，随后从对应平台的数据目录（参见 [第 1 篇：四平台默认端口与数据目录](GettingStarted.zh-CN.md#一四平台默认端口与数据目录)）备份以下文件：

| 文件 / 目录 | 用途说明 | 必要性 |
| --- | --- | --- |
| **`ackwrap.db`** | 存储全部订阅、节点、分组、规则、DNS、设置与 SSH 主机元数据 | **必需** |
| **`config/`** | 活动配置文件、`.active-config` 标记及 `config/backup/` 每日备份 | **必需** |
| **`.applied-core-config`** | 当前生效的运行时快照与已发布策略清单 | **必需** |
| **`.ssh-secrets-key`** | **用于解密已保存 SSH 密码和私钥的主密钥**（若缺失，已有 SSH 凭据将无法解密） | **使用 SSH 功能时必需** |
| `/etc/ackwrap-protection/guard.nft` | OpenWrt 持久化设备防泄漏防火墙守卫 | 仅 OpenWrt 防泄漏场景 |

> `cache.db`、`rules/`、`geo/` 与 `downloads/` 为运行时缓存目录，无需手工备份，服务启动后将自动重建。

---

<p align="center">
  <a href="./AdvancedTools.zh-CN.md">&larr; 上一篇：8. 高级功能与平台差异</a> &middot;
  <a href="./UsageGuide.zh-CN.md">返回总目录</a>
</p>
