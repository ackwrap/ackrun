<p align="center">
  <a href="./TroubleshootingAndMaintenance.md">English</a> &middot; <strong>简体中文</strong>
</p>

# 9. 常见问题与排错急救

这一篇帮你快速定位 99% 新手会遇到的坑，以及万一断网或换机器时怎么一键修复和完整备份。

---

## 一、12 个高频问题速查表（现象 → 原因 → 解决）

| 你遇到的现象 | 背后原因 | 一句话解决办法 |
| --- | --- | --- |
| **1. 改了规则或策略组，网站走法完全没变** | 规则与策略编辑只存为“草稿” | 去 **[配置生成](ConfigurationAndMonitoring.zh-CN.md) → 保存当前生成结果**，再回 **[控制面板](ControlPanel.zh-CN.md) → 重载配置** |
| **2. 代理模式 / 入站模式点不动，旁边有把锁** | 核心正在运行时禁止直接切模式 | 先点控制面板右上角 `...` → **停止核心**，切换好模式再点 **启动核心** |
| **3. 开启 TUN 后，Windows/macOS 上的 Chrome 打不开网页** | Chrome 的本地网络访问检查拦截了 TUN/FakeIP 请求 | 地址栏访问 `chrome://flags/#local-network-access-check`，改为 **Disabled** 并重启 Chrome（详见 [FakeIP QA](qa/fakeip.md)） |
| **4. OpenWrt 开 TUN 后，路由器上的 Docker 容器还是直连或断网** | Docker 没走核心 DNS 分流 | 进入 **[设置 → 网络与防火墙](Settings.zh-CN.md#2-网络与防火墙networkopenwrt-透明代理控制)**，确保开启 **接管 dnsmasq** |
| **5. 桌面端点了右上角 `×` 关窗口，结果网络还是走着代理** | 关窗口默认隐藏到系统托盘，后台服务与核心不会停止 | 在 **控制面板** 点停止核心（或在桌面系统托盘右键菜单选停止核心） |
| **6. 打开网页后提示「无法打开路由器管理页 / NAS 打不开」** | 开了 FakeIP 但没加内网域名例外 | 去 **DNS 管理 → 真实 IP 例外 → 加入常见例外预设**（一键加 14 类内网后缀），再保存并重载配置 |
| **7. VLESS REALITY 或 TLS 节点全部连不上，日志报握手超时** | 本地时间与服务器时间偏差过大 | 检查 **[设置 → 常规设置](Settings.zh-CN.md#1-常规设置general)** 的 **NTP 时间同步** 是否开启，或校准设备系统时钟 |
| **8. 提示「端口被占用 / address already in use」** | `8080`/`18080`（管理口）、`7890`（Mixed）、`9090`（Clash API）冲突 | 在对应位置改端口（注意 Clash API **严禁使用内部保留端口 `9097`**） |
| **9. 同步订阅报网络超时或拉不下来，旧节点会丢吗？** | 机场链接失效、墙外或格式错误 | **不会丢！** 同步失败会显示红色错因并保留原来的旧节点 |
| **10. OpenWrt 上开了「设备常驻防泄漏」，结果设备彻底没网了** | 核心未启动、开启了 Flow Offloading 或绑定节点挂了 | 确认关掉路由器软件/硬件流量加速；若核心未起需临时恢复上网，用下方 `network-repair --force-reset` |
| **11. 桌面端首次打开报错连接不上或需要 Token** | 后台服务生成的认证密钥尚未填入桌面端 | 用管理员/root 跑 `ackwrap service-token` 拿到 64 位密钥，填到桌面端 **设置 → 连接设置** |
| **12. 导出配置校验报错 `invalid public_key` 或协议不支持** | 导入的某个节点参数残缺（或含 `mieru` 等不支持协议） | 看报错中的 `outbound[N]` 或节点列表停用问题节点，重新生成并保存 |

---

## 二、断网或防火墙残留急救（`network-repair`）

如果遇到系统断电、核心异常崩溃导致防火墙或策略路由残留而彻底无法上网，按平台运行修复命令即可（**所有修复操作都会完整保留你的订阅、节点、规则与数据库**）：

### OpenWrt 路由器
1. 浏览器登录路由器后台，打开 **LuCI → 服务 → Ackwrap → 网络修复**：
   - 先试安全修复，若服务卡死则点 **强制修复**（清理残留 `sing-box` nftables、fw4 include、策略路由与表 2022，同时保留你的常驻设备防泄漏规则）。
   - 如果开启了 **设备常驻防泄漏** 把自己锁在外面，点击 **强制重置**（命令行等同 `/etc/init.d/ackwrap network_repair --force-reset`），会额外清除 `/etc/ackwrap-protection/guard.nft`。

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
> 如需连同持久化防泄漏规则一并重置，将上面命令中的 `--force` 改为 `--force-reset`。

---

## 三、每日自动备份与跨设备迁移恢复

### 1. 每日自动备份怎么用？
每次你在应用/保存配置或执行恢复前，Ackwrap 都会自动在 `<数据目录>/config/backup/` 下保存一份当天去重的备份（文件名为 `<配置名>.YYYYMMDD.bak.json`，权限 `0600`）。
- 桌面端可以直接在 **配置** 页面的 **备份与恢复** 弹窗里一键恢复最近一份合法备份，系统恢复前会先用内嵌核心再校验一次，确保不会恢复出坏配置。

### 2. 重装系统或换设备迁移时，必须拷走哪些文件？

操作前请**先停止 Ackwrap 服务与核心**，然后从对应平台的数据目录（见 [第 1 篇：四平台数据目录](GettingStarted.zh-CN.md#一四平台默认端口与文件位置速查)）备份以下内容：

| 文件 / 目录 | 里面存了什么 | 重要性 |
| --- | --- | --- |
| **`ackwrap.db`** | 所有订阅、节点、分组、规则、DNS、设置与 SSH 主机信息 | **必拷** |
| **`config/`** | 活动配置文件、`.active-config` 指针及每日自动备份 `config/backup/` | **必拷** |
| **`.applied-core-config`** | 当前生效的运行时快照与策略清单 | **必拷** |
| **`.ssh-secrets-key`** | **解密你保存的 SSH 密码和私钥的唯一主密钥**（丢了它，原有 SSH 凭据将无法解密！） | **用了 SSH 主机必拷** |
| `/etc/ackwrap-protection/guard.nft` | OpenWrt 持久化设备防泄漏防火墙守卫 | 仅 OpenWrt 防泄漏场景 |

> `cache.db`、`rules/`、`geo/`、`downloads/` 属于可自动重建的缓存目录，不需要手工备份，迁移后会自动重新下载或生成。

---

<p align="center">
  <a href="./AdvancedTools.zh-CN.md">&larr; 上一篇：8. 高级功能与跨端差异</a> &middot;
  <a href="./UsageGuide.zh-CN.md">返回总目录</a>
</p>
