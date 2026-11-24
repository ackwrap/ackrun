# sing-box 内嵌迁移与验收记录

## 迁移方向

`embedded` 分支的正式 Ackwrap Server 只运行进程内核心，不启动
`sing-box run`，不提供外置模式或静默回退。Mixed、TUN、TUN + Mixed 仍是
入站模式，不是三种核心运行方式。回滚使用迁移前的 Ackwrap 版本和数据备份。
本分支尚未部署，本文不把编译、配置校验或 Docker 验收当作真机通过。

## 已迁移的边界

| 顺序 | 改动 | 验证边界 |
| --- | --- | --- |
| 1 | SSR 原型先验证注册和 UDP 域名；正式构建改为链接完整补丁栈，SSR 包适配接入正式核心。 | 原型 (`60829f6`) 仅作记录，正式构建不依赖 `experiments/`。 |
| 2 | [构建入口](scripts/embedded-core.py) 从父仓库的 Git 指针读取 wrapper `e678aac7` 及 upstream `c005f353`（`v1.14.4`），在临时目录按 `patches/series` 应用补丁。Go workspace 继承补丁的 `sing-vmess` 替换，版本写入构建产物。 | 不改 `sing-box-wrap`、官方子模块以及两级 gitlink；不提交临时源码。 |
| 3 | [核心生命周期](internal/service/singbox.go) 使用 `Box.Start/Close`，保留已加载配置快照。预校验与启动使用同一份候选字节；启动失败且允许安全重试时，恢复旧实例，不覆盖磁盘上的活动文件。就绪继续依赖补丁版 `/health`、网络所有权和节点暴露同步。 | 进程内崩溃没有独立核心进程可强杀，现有连接不保证跨重载保留。 |
| 4 | REST 和 WebSocket 继续使用现有路径。`/runtime` 返回 `core_mode: embedded` 和实例运行时间，不用 Ackwrap PID 冒充核心 PID。流量采样按实例区分；核心日志回调进入原日志缓存和实时通道。 | 兼容安装 GET 返回随应用固定的版本，POST 返回 HTTP 409。移除核心下载/解包/替换事务，不删除旧版本数据和二进制。 |
| 5 | 生成配置、活动配置与保护配置使用库校验；Geo SRS 的编译、验证与 `geoip-private` 反编译使用库，不再需要 CLI。 | 加载候选不启动监听或配置 TUN；SRS 缓存仍先校验再替换。 |
| 6 | 接入原 TUN 路由所有权、DNS 接管和防泄漏流程。Linux / Windows 对同一数据目录持有实例文件锁；`network-repair`（包括 `--force`）在实例存活且持锁时拒绝清理。 | TUN 启动失败时，上游可能已清理但不返回清理错误；此时拒绝重新启动或强制修复，退出 Ackwrap 后再检查网络。不得用另一个数据目录绕过锁。 |

构建启用 `with_acme`、`with_clash_api`、`with_dhcp`、`with_gvisor`、
`with_quic`、`with_utls`、`with_wireguard`。生成器的 TUN 仍使用 `stack: system`；
用户态 WireGuard 端点依赖 gVisor。五个 Ackwrap 补丁全部链接，不代表旧发行版所有
可选能力都已迁移。默认构建未包含 NaiveProxy 出站（[需要 Cronet](https://github.com/SagerNet/sing-box/blob/v1.14.4/docs/configuration/outbound/naive.md)）
和 Tailscale/OpenVPN/OpenConnect 等额外标签；依赖它们的旧配置须在升级前单独核对，
不能把配置导入或协议解析成功当成运行支持。`experimental.debug`、自定义网络命名空间、
系统代理接管和 NTP 写系统时钟等影响 Ackwrap 进程或主机的配置会被拒绝。
对外分发前必须完成 GPLv3 组合产物及对应源码、第三方告示审查。

## 本地复现

在仓库根目录用 Go 1.26.3+、Python 3.10+、Git、Node.js 22。
先初始化递归子模块，将前端构建产物嵌入；不要使用现存的真实节点或数据目录。

```sh
git submodule update --init --recursive
npm --prefix frontend ci
npm --prefix frontend run build
python backend/scripts/embedded-core.py build ./...
python backend/scripts/embedded-core.py test ./...
python backend/scripts/embedded-core.py vet ./...
python backend/scripts/embedded-core.py test ./internal/application ./internal/service -run '^TestEmbedded' -race -count=10
```

上述测试使用临时数据和合成回环流量；需空闲的本机 TCP `9097`
（Ackwrap 的固定核心管理端口），不启动真实 TUN；避免并行执行占用 `9097` 的测试。
没有竞态检测工具链时可去掉 `-race`。`TestEmbeddedApplicationLifecycle`
走正式 API 和 WebSocket，检查没有外置程序时的转发、就绪、日志、动态节点暴露、
重载回滚和退出。`TestEmbeddedGeneratedInboundModes` 校验三种入站模式的生成配置。
`TestEmbeddedLibraryConstructsTUNWithoutStartingIt` 仅构造/关闭 TUN 与双模式配置。
故障注入覆盖 TUN 启动失败、实例关闭失败时的锁护栏，以及重载期间活动文件又被修改的情形。
`TestEmbeddedLibrarySSRDomainUDP` 用合成对端验证 SSR UDP 域名及 `udp_connect`。
`TestEmbeddedGeoRuleSetRoundTrip` 不依赖已安装核心或联网规则库。
旧的 `ACKWRAP_SINGBOX_114_BIN` 仅用于选跑独立的旧版对照测试，不是服务启动依赖。

本地打包（不上传、不安装）：

```sh
python build.py --target openwrt --arch amd64 --version 0.0.0-embedded --output-dir ./dist/embedded
python build.py --target openwrt --arch arm64 --version 0.0.0-embedded --output-dir ./dist/embedded
```

### 本轮结果（2026-11-25）

- Windows amd64，Go 1.26.5：后端 `build / test / vet` 通过；内嵌相关测试以
  `-race -count=10` 连续通过。WireGuard 与 DNS 生成配置现在直接用内嵌核心校验。
- Linux amd64（本地 Ubuntu 24.04 / WSL，`CGO_ENABLED=0`）：实际执行内嵌
  `TestEmbedded*` 和启动保护相关用例，Mixed 回环、SSR UDP、Geo SRS、TUN 配置
  和故障护栏通过。没有创建 TUN 网卡。
- 前端 `npm run build` 和 OpenWrt 网络修复脚本 13 项本地测试通过。OpenWrt
  `x86_64` / `aarch64_generic` 两个 IPK 核对了归档成员、静态 ELF、架构、版本、
  可执行权限及无独立 `sing-box`；`go version -m` 确认了 sing-box `v1.14.4`
  及 Ackwrap 的 `sing-vmess` 替换。样包约 22.9 / 20.9 MiB，解包后二进制约
  65.2 / 60.9 MiB，测试容器和设备还需为回滚预留空间。
- 未安装或运行 IPK，未启动 OpenWrt Docker，未触发 GitHub 发布工作流。

## 待统一提供环境后的验收

提供环境时请确认目标系统、架构和内核版本、允许的测试范围（是否可启停服务、
改动隔离网络、模拟进程退出或断电），以及管理旁路和可恢复的备份。首轮用临时数据
和合成节点；升级与回滚用旧版数据的隔离副本，不用生产数据目录。

每个目标记录：Ackwrap 提交、`go version -m`、核心和 upstream pin、系统与内核版本、
架构、运行权限、日志及失败回滚结果。收集网络状态时只保留规则、接口、端口和脱敏标识，
不收集真实配置、节点地址、管理密钥或数据库内容。

| 环境 | 准备 | 用例与通过标准 |
| --- | --- | --- |
| Windows amd64 / arm64 | 管理员权限、可用且架构匹配的 Wintun、临时数据目录、合成回环代理目标。 | Mixed、TUN、TUN + Mixed 逐个启动、转发、重载和停止；检查 TUN 适配器、系统路由与 WFP 过滤器无残留。错误权限/驱动的启动能明确报错，不假报就绪。 |
| Linux amd64 / arm64 | 隔离网络命名空间、`/dev/net/tun`、`ip`、`nft`、命名空间内的 `CAP_NET_ADMIN`；准备 IPv4/IPv6 合成客户端及 DNS。 | 双栈路由与 DNS 实际转发；接管前后比较规则和路由；强杀 Ackwrap 后重新启动或离线修复只恢复自有状态。活动实例期间 `network-repair --force` 必须拒绝，不改任何规则。 |
| OpenWrt Docker | 仅在授权测试机的独立容器；匹配目标 IPK 架构，支持 `/dev/net/tun`、nftables 的宿主内核；容器以 procd 启动，并有 `opkg`、fw4、dnsmasq。不给容器宿主网络或全特权，不挂载宿主配置。 | 验证 IPK 安装、启动、停止和升级路径；容器内 TUN / auto_redirect / DNS 接管、节点暴露、管理端口鉴权、崩溃后恢复。主机网络保持不变。容器缺少内核能力的用例记未验证。 |
| OpenWrt 测试路由器 | 独立测试设备、串口或管理旁路、双栈 LAN、备份、上一版已验证 IPK 和核心。使用 x86_64 / aarch64_generic 对应包。 | 在 LAN 客户端验证设备防泄漏、FakeIP、DNS/dnsmasq、fw4、软件/硬件 offload、进程退出及断电恢复。用真实数据路径的合成流量验证无直连泄漏、管理访问未中断。Docker 不能替代这一项。 |
| 补丁和性能 | 合成 SSR、VLESS 加密、证书固定、指定出站、测速与出口 IP 测试端；准备脱敏 Geo 样本与可回滚配置。 | 核对五个补丁的成功和拒绝路径；对比冷启动、重载中断、内存、CPU、包体积；重复启停监测端口、文件句柄和 goroutine 不持续增长。 |

异常恢复顺序：停止 procd/服务的自动拉起，确认 Ackwrap 进程和内嵌实例都退出，
从管理旁路检查所有权记录与系统状态；需要时使用离线 `network-repair`，
不在实例存活时删除锁文件，也不混用旧版网络修复工具。升级前先停止旧服务和旧
`sing-box` 进程，备份数据目录和 OpenWrt 的 UCI、常驻防泄漏策略，并保留可用的旧版包/核心。
回滚切换整个应用版本并恢复升级前快照，核对 DNS、LAN 代理及防泄漏状态后再撤销临时保护。
