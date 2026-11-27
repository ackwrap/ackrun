# sing-box 内嵌迁移与验收记录

## 迁移方向

`embedded` 分支的正式 Ackwrap Server 只运行进程内核心，不启动
`sing-box run`，不提供外置模式或静默回退。Mixed、TUN、TUN + Mixed 仍是
入站模式，不是三种核心运行方式。回滚使用迁移前的 Ackwrap 版本和数据备份。
IPK 发布目标为 OpenWrt `x86_64` / `aarch64_generic`。Windows 和 macOS
纳入后端本机代理及组网的兼容范围，网卡、路由和防火墙需要对应系统真机验收。

| 后端网络功能 | Windows | macOS | OpenWrt |
| --- | --- | --- | --- |
| 本机 TUN | Wintun，自动路由 | utun，自动路由 | Linux TUN，nftables 自动重定向 |
| 本机 TUN 严格路由 | Windows 10 及更新版本使用 sing-box 的 WFP 规则，阻断 TUN 外的普通 DNS。规则随核心实例关闭。 | 当前缺少等价的本机系统防泄漏。 | sing-box 严格路由 |
| 本机流量防泄露（默认关闭） | 独立的持久 WFP 规则 | 独立 PF 锚点；需固定 IP 的代理上游及可核验的系统规则入口 | 使用路由器的设备防护 |
| 接口排除、LAN 设备规则、设备 DNS 重定向、设备常驻防泄漏 | 软路由专用 | 软路由专用 | 按现有 nftables 和系统能力启用 |
| 系统 DNS | 配置并核对 Wintun 接口 DNS | 临时注册系统默认解析器，指向内嵌 TUN DNS | dnsmasq 接管和恢复 |

`GET /api/v1/runtime/network` 在 Windows 和 macOS 核对活动 TUN 接口和 IPv4/IPv6
地址。`system_dns` 在 Windows 核对 Wintun 的 DNS，在 macOS 核对系统默认解析器。
macOS 在自动路由模式下确认内嵌 TUN DNS 应答后注册临时解析器，停核或进程退出时由会话清除。
禁用 TUN DNS、显式设置 `dns_address` 或使用 `type: local` 上游时，macOS 保留系统解析器。
系统防火墙、路由以及实际流量走向需独立验收。TUN 字段见
[固定版本 sing-box 的配置文档](https://github.com/sagernet/sing-box/blob/v1.14.4/docs/configuration/inbound/tun.md)。
临时解析器的生命周期见 [Apple SystemConfiguration](https://developer.apple.com/documentation/systemconfiguration/scdynamicstoreaddtemporaryvalue(_:_:_:))。

桌面本机保护通过 `GET/PUT /api/v1/settings/local-traffic-protection` 核验和管理，
修改只接受本机环回请求。它在重载、服务重启和进程异常退出时保留系统阻断，直到
重新核验 TUN 或用户明确停核／关闭。内网例外涵盖私有、链路本地与常用本地发现地址，
排除 FakeIP；常见系统 DNS 端口不随内网例外放行。Windows 允许 Ackwrap 后端进程
建立上游连接；macOS 只放行配置中的代理上游，现有 PF 状态无法安全核验时拒绝启用。
后端无法启动时，可用同一数据目录执行已有的 `ackwrap network-repair --force-reset`
显式解除本机保护。macOS 的 PF 规则只保证在同一次系统开机内保留。

内嵌前的本机调用和各项迁移结果见[核心交互迁移清单](EMBEDDED-RUNTIME-MIGRATION.md)。

## 已迁移的边界

| 顺序 | 改动 | 验证边界 |
| --- | --- | --- |
| 1 | SSR 原型先验证注册和 UDP 域名；正式构建改为链接完整补丁栈，SSR 包适配接入正式核心。 | 原型 (`60829f6`) 仅作记录，正式构建不依赖 `experiments/`。 |
| 2 | [构建入口](scripts/embedded-core.py) 直接归档官方子模块固定的 `c005f353`（`v1.14.4`），在临时目录按 [`core/patches/series`](../core/patches/series) 应用补丁。Go workspace 继承补丁的 `sing-vmess` 替换，版本写入构建产物。 | 不依赖 wrapper 仓库、不修改官方源码、不提交临时源码；本地、CI 和 OpenWrt 走同一入口。 |
| 3 | [核心生命周期](internal/service/singbox.go) 使用 `Box.Start/Close`，保留已加载配置快照。预校验与启动使用同一份候选字节；启动失败且允许安全重试时，恢复旧实例，不覆盖磁盘上的活动文件。就绪仍依赖网络所有权、启用的 DNS 接管与节点暴露同步；不再单独轮询 `/health`。 | 进程内崩溃没有独立核心进程可强杀，现有连接不保证跨重载保留。 |
| 4 | REST 和 WebSocket 继续使用现有路径。`/runtime` 返回 `core_mode: embedded` 和实例运行时间，不用 Ackwrap PID 冒充核心 PID。流量采样直接读取实例计数；核心日志回调进入原日志缓存和实时通道。 | 兼容安装 GET 返回随应用固定的版本，POST 返回 HTTP 409。移除核心下载/解包/替换事务，不删除旧版本数据和二进制。 |
| 5 | 生成配置、活动配置与保护配置使用库校验；Geo SRS 的编译、验证与 `geoip-private` 反编译使用库，不再需要 CLI。 | 加载候选不启动监听或配置 TUN；SRS 缓存仍先校验再替换。 |
| 6 | 接入原 TUN 路由所有权、DNS 接管和防泄漏流程。Linux、Windows 和 macOS 对同一数据目录持有实例文件锁；`network-repair`（包括 `--force`）在实例存活且持锁时拒绝清理。 | TUN 启动失败时，上游可能已清理但不返回清理错误；此时拒绝重新启动或强制修复，退出 Ackwrap 后再检查网络。不得用另一个数据目录绕过锁。 |

控制面板只检查 Ackwrap 整包更新，不单独更新或重装内嵌 sing-box。
在线更新只接受官方 Release 中标记为 `ackwrap-embedded-v1` 的当前架构 IPK；
下载后另核验大小、SHA-256 和包内的版本、架构与 `X-Ackwrap-Runtime`。
旧外置版或未知包即使版本号更高也不会安装；人工回滚仍须同时恢复旧配置和数据库。
日志按 sing-box 核心与 Ackwrap 应用分别查看、清空；核心日志通过 `level`
提供真实级别，`source` 的 stdout/stderr 值仅为旧客户端兼容保留。

规则和代理策略先保存为数据库草稿。配置生成只校验，保存只选择候选文件；
点击「重载配置」才确认应用。普通启停、定时重启和故障恢复读取数据目录内的
已应用快照，自动协调用已应用的规则与策略加最新节点重新生成，不会覆盖候选。
「重载配置」发现待应用快照、已应用快照和运行实例一致，且无待恢复网络状态时，
不会重启核心；若只修改了外部引用而配置文件没变，可以用「重启核心」重新读取。
OpenWrt 上如果新旧配置都使用同一受管 DNS 监听，且现有 dnsmasq 转发可核验，
重载保留该转发设置，不改写 UCI 或重启 dnsmasq；新核心 DNS 应答后再清旧缓存。
这仍会替换核心实例，不能保证连接不中断。手动停核仍恢复 dnsmasq。
保护范围切换前先阻断新旧来源，确认实例、DNS 和网络所有权就绪后才收窄。
无设备规则的候选不能在防护开启时应用；关闭防护仍是独立的显式操作。
升级时保留原配置内容。如果开启了防护而旧文件无法与持久防护及受管策略核验，
保留阻断并要求重新生成、保存、重载；启动不会用编辑器草稿修补旧配置。
可核实的旧默认进程名单和等价受管规则集 URL 按原样运行；认领不重写规则，
自动协调也不再生这份旧配置，直到显式加载新生成的配置。

新生成的 TUN 防回环规则匹配 Ackwrap 及当前可执行文件名，不再默认排除
独立 `sing-box` 进程。设备与 DNS 规则仍优先，用户手工添加的进程排除保留。
沿用旧配置时，可生成、保存并显式重载来应用新默认值；不会全局改写已有
的进程匹配。`inet sing-box` 是上游 TUN 防火墙表名，不是进程名，保留不变。

## 崩溃与卡死恢复

- OpenWrt 由 procd 监督 `/usr/bin/ackwrap`。异常退出后隔 5 秒再次启动，
  不因短时间内连续退出而永久放弃；明确停止服务或执行 LuCI 强制修复则不会被拉起。
- 同一次开机内，Ackwrap 恢复最近确认的核心运行意图：已经运行的核心只用已应用快照
  恢复，手动停核保持停止。系统重启后使用「启动时运行内嵌核心」开关。
  已应用快照缺失、损坏或与持久防护不一致时，保留阻断并报错，不采用候选。
  在线整包升级也使用同一恢复意图；没有启动标识的旧版更新标记只清理，不用来启动核心。
- procd 通过本地 ubus 心跳识别整个 Ackwrap 进程无响应，也能处理内嵌核心启动或关闭
  调用卡住不返回。心跳每 10 秒发送；超过 120 秒没收到心跳时，procd 请求终止，
  再等 15 秒后强制退出。正常配置报错、上游不可达或节点测速失败不是心跳恢复条件；
  这不是硬件看门狗，也不会探测每条代理连接。
- 对已开启防泄漏的设备，恢复先核验常驻阻断，再处理旧 TUN/DNS 残留，核心就绪前不
  解除切换阻断。恢复不保证连接不断开。网络页的 `/api/v1/runtime/network` 仅核验本机
  TUN / dnsmasq 状态，不能代替从 LAN 客户端检查双栈转发与 DNS。
- 防护核验读取全局 flowtable 清单和自有 nftables 表，不转储无关规则。查询失败、
  重叠卸载或表内容异常依然会阻止启动或切换。dnsmasq 接管必须等到本地 DNS 给出有效
  应答；单次探针最多等 5 秒，启动总预算不变。

基础构建标签为 `with_acme`、`with_clash_api`、`with_dhcp`、`with_gvisor`、
`with_quic`、`with_utls`、`with_wireguard`。生成器的 TUN 仍使用 `stack: system`；
用户态 WireGuard 端点依赖 gVisor。

正式 OpenWrt 构建追加 `with_musl,with_naive_outbound,with_openconnect,with_openvpn,with_tailscale,netgo,osusergo`，
使用 Clang 20 / LLD 20 和与 Cronet 匹配的 OpenWrt 23.05.5 musl sysroot；
Go 依赖仍由 `go.mod` / `go.sum` 固定。两个架构都将 Cronet 静态链接进 Ackwrap，
不打包 `libcronet.so` 或外置 `sing-box`，构建失败不降级为缺少 NaiveProxy 的包。
旧版 LLD 18 会漏处理 Cronet 的部分 ELF 重定位，文件虽能链接，运行时仍会失败；
不能用静态 ELF 检查替代回环测试。普通开发构建不包含 Cronet。

[NaiveProxy 出站](https://github.com/SagerNet/sing-box/blob/v1.14.4/docs/configuration/outbound/naive.md)
遵循固定核心的 TLS 限制：不支持明文、跳过证书校验、自定义 ALPN 或 uTLS。
Cronet 不使用 sing-box 的证书固定校验；这类出站若配置证书或公钥 SHA-256 固定，
Ackwrap 在预校验阶段明确拒绝，不会忽略固定值后继续连接。
旧配置可继续使用 sing-box 原生的 OpenVPN 客户端和服务端、OpenConnect 客户端
及 Tailscale 端点；这不增加 Ackwrap 的节点导入格式，也不要求安装独立 VPN 程序。
进程内不支持 Tailscale 的 `ssh_server`、OpenConnect 的 `wrapper_path` 或端点的
`netns` / `protect_path`。`experimental.debug`、自定义网络命名空间、系统代理接管
和 NTP 写系统时钟仍会被拒绝。CCM、OCM、Cloudflared 和 USB/IP 不在本次 VPN
兼容范围内，未随 IPK 开启；使用旧版其他可选功能的自定义文件仍应在升级前校验。
对外分发前须审查 GPLv3 组合产物、对应源码和第三方告示（含 Cronet）。

## Windows 和 macOS 上的 AckTier 组网

Windows 以管理员权限运行 Ackwrap，并将匹配架构的 `wintun.dll` 放在可执行文件旁。
macOS 以 root 权限运行。通过 `POST /api/v1/acktier/start` 单独开启组网。
首次加入时提交控制服务地址和入网密钥。

```json
{
  "server_url": "https://control.example.com",
  "auth_key": "replace-with-your-join-key"
}
```

用 `GET /api/v1/acktier` 查看状态和网卡名称，用 `POST /api/v1/acktier/stop`
单独停掉组网。Ackwrap 在进程内保留组网启用状态，切换核心模式时沿用数据目录中
`.acktier-state.json` 的节点身份重新连接。重启 Ackwrap 后可再次调用启动接口。

- TUN 或 TUN + Mixed 模式复用 sing-box 的单个 `system` TUN 网卡，状态为
  `shared`。通过组网 IPv4 和 IPv6 地址访问对端。sing-box 继续管理代理路由
  和 DNS，共享接口上的组网子网路由和 MagicDNS 需要单独接入。
- Mixed-only 或核心停止时，AckTier SDK 自己创建网卡，状态为 `standalone`。
  Windows 网卡名为 `acktier`，macOS 网卡名由系统分配为 `utunN`。

需要指定节点名、UDP 地址和端口或所有者信任配置时，可在启动请求中填写
`hostname`、`udp_listen` 和 `owner_trust_file`。

## 本地复现

在仓库根目录用 Go 1.26.3+、Python 3.10+、Git、Node.js 22。
先初始化 `sing-box` 和 `acktier` 子模块，将前端构建产物嵌入；
不要使用现存的真实节点或数据目录。

```sh
git submodule update --init -- sing-box acktier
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

本地打包（不上传、不安装）：在 x86_64 Linux 构建机上按
[OpenWrt 构建说明](../openwrt/README.md#build-locally)准备工具链；先跑
amd64 的 OpenWrt 标签构建、测试和 vet，再打 arm64 包。

```sh
python build.py --arch amd64 --version 0.0.0-embedded-naive --output-dir ./dist/embedded-naive
python build.py --arch arm64 --version 0.0.0-embedded-naive --output-dir ./dist/embedded-naive --skip-checks
```

`TestEmbeddedNaiveOpenWrt` 只在实际的 OpenWrt musl/NaiveProxy 构建标签下运行。
它导入合成节点、生成并校验三种入站配置、只启动 Mixed，用本地 TLS/HTTP/2 对端
转发，之后通过重载测试错误认证未触达回环目标。不会创建 TUN 或使用真实节点。

### 迁移基线（2026-11-25，尚未链接 Cronet）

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

### NaiveProxy 本地验收（2026-11-25）

合成 TLS/HTTP/2 对端测试在 WSL 上执行 OpenWrt 静态测试二进制：
`x86_64` 原生执行，`aarch64_generic` 通过 QEMU 用户态模拟（Cortex-A53）。
用独立测试数据验证配置生成、Mixed 转发、重载后错误认证被拒绝且目标未收到直连。

| 入站模式 | 含 NaiveProxy 的配置校验 | 本地回环转发 | OpenWrt 真机 |
| --- | --- | --- | --- |
| Mixed | 两架构通过 | 两架构通过 IPv4，错误凭证不直连 | 待验收 |
| TUN | 两架构通过，未启动 TUN | 未测 | 待验收 |
| TUN + Mixed | 两架构通过，未启动 TUN | 未测 | 待验收 |

OpenWrt 标签下的后端 `build / test / vet`、前端构建、网络修复脚本 13 项测试、
发布工作流的静态检查均通过。本地生成两份 IPK，核对架构、版本、归档权限和静态 ELF；
解包后只在本地回环启动二进制，确认管理 API 报告内嵌 sing-box `1.14.4`、
Cronet `150.0.7871.63` 可正常启动和停止。未执行 IPK 安装脚本。
`x86_64` / `aarch64_generic` 样包分别约 27.8 / 25.5 MiB，
解包后二进制约 75.6 / 71.0 MiB。

这一步未实测 QUIC、ECH、UDP over TCP、WireGuard、FakeIP / Redir-Host 切换，
也未测出口 IP、测速、证书固定和 VLESS 加密。后续隔离 Docker 验收见下文。

### 内嵌 WebUI 本地验收（2026-11-25）

- 控制面板读取内嵌核心版本，保留三种入站及启停、重启、重载；无配置时先生成配置。
  本机更新只检查 Ackwrap IPK，不再请求独立核心安装接口。
- 「设置 → 网络与防火墙」分别显示已保存的入站、代理模式和接管选项，以及后端核验的
  常驻防泄漏状态。这一轮尚未增加本机 TUN 和 dnsmasq 核验，核心运行不代表接管成功。
  MAC/IP 设备绑定在规则页，透明代理例外在流量排除页，系统防火墙和离线恢复仍在 LuCI。
- `npm run build`（输出到临时目录）和已修改的 Vue 文件格式检查通过。
  Chromium 桌面深色与 390 px 移动浅色布局使用本地模拟 REST/WebSocket 验证：
  无配置、三种入站、切换被拒后保留原模式、启停重启和重载失败提示、整包更新检查和安装结果；
  防护确认与取消、常驻阻断、残留解除、断线恢复、写入失败和回读未知；
  流量排除读取失败时禁止覆盖、规则编辑和状态切换、自启和 Geo 设置、页面跳转及浏览器返回。
  该验证未安装 IPK、未操作本机或设备防火墙。前述 IPK 不含本轮 WebUI。

### 移除 wrapper 与第 3 步验收

- 从干净检出取官方 `c005f353`，重放五份 Ackwrap 补丁，无需 wrapper 或预配置
  `go.work`。补丁顺序和内容与已验证的 `956d2f87` 一致；核心 `go.mod` / `go.sum`
  不变，归档的补丁源码通过 `make build` 和 CLI `go build`。
- Windows 后端构建、vet 和内嵌核心相关 `-race -count=5` 通过。WSL 的
  OpenWrt `x86_64` 标签后端 `build / test / vet`、前端构建及发布工作流
  静态检查通过，未触发 GitHub 工作流。
- 本地 `0.0.0-in-tree-core` 的 `x86_64`、`aarch64_generic` IPK 分别约
  27.8、25.6 MiB；已核对架构、静态链接、权限和归档内容，仍只含 Ackwrap
  二进制，未打包独立 `sing-box` 或 `libcronet.so`。未安装、未启动真实 TUN，
  不代表设备验收通过。

### OpenWrt Docker：第 4 步及设备草稿

- 隔离的 OpenWrt 24.10.5 `x86_64` 网关通过签名源依赖安装和 `opkg` 升级。
  保留了旧配置、订阅和原有鉴权；实测 Mixed、TUN、TUN + Mixed、双栈转发、
  dnsmasq 接管与恢复、FakeIP 切换后的旧映射。关闭 Clash 监听时管理读取仍可用；
  显式重载断开旧 Clash WebSocket，不重启 Ackwrap。
- `0.0.0-stage5.rule-drafts-1` 实测：开启防泄漏、核心运行时可保存启用的设备
  规则及固定节点策略。普通重启仍用旧地址；显式重载按保存的候选切换，
  后续未生成的草稿不混入。新来源 IPv4、IPv6 和 DNS 走合成 SOCKS5，
  应用无设备规则的候选被拒绝，旧实例和保护继续工作。
- 停核与 SIGKILL 后 procd 拉起时，用不同的查询名验证 IPv4、IPv6 和 DNS 均未
  触达合成源站，Ackwrap 管理仍可访问；再次启动恢复已应用配置。LuCI 的强制修复
  命令保留常驻阻断，强制重置明确解除。已安装旧 `0.0.0-in-tree-core-1` IPK 并
  恢复升级前配置和数据库，鉴权、订阅、Mixed 转发恢复。实验容器均已停止，
  保留隔离网络和备份，未变更宿主配置或服务。
- 后端 Windows 与 WSL OpenWrt 标签 `build / test / vet`、前端构建、桌面和
  移动端草稿交互通过；两个架构的 IPK 已核对内容和静态 ELF。`aarch64_generic`
  此轮只验证了构建和归档，未安装。Docker 不代替真机的 offload、断电恢复
  或真实远端协议验收。

### OpenWrt Docker：VPN 兼容与协议验收

- 两种架构均实际安装 IPK 并由 procd 启动，无需独立 `sing-box` 或 `libcronet.so`。
  `x86_64` 运行在原生 OpenWrt 24.10.5 容器；`aarch64_generic` 在隔离 Docker
  内用 QEMU TCG 启动官方 OpenWrt 24.10.5 固件，来宾使用自己的 ARM64 内核。
  ARM64 从实验网内的缓存镜像验证 7 个官方源签名后正常安装依赖，无强制选项。
- 两架构的已安装包均转发到独立 OpenVPN 2.6 和 ocserv 1.3；使用独立
  Headscale 与 tailscaled 实测 Tailscale IPv4 / IPv6，以及独立 `wireguard-go`
  的双栈 WireGuard、NaiveProxy HTTP/3、Xray 的 VLESS 加密。显式重载保持
  Ackwrap PID。`x86_64` 另通过了内嵌 OpenVPN 服务端与官方客户端互通、
  Tailscale 从本地状态重启、OpenConnect 错误密码拒绝、NaiveProxy ECH 与
  UDP over TCP v2、证书及公钥 SHA-256 固定的成功和失败路径。
- 没有 Clash 监听时，Ackwrap 出口 IP 请求仍走指定出站；外部 Clash 的
  鉴权、IPv6 出口 IP 和延时接口也独立实测。固定探测地址在实验对端映射到
  内部 fixture，不访问公网，结果不代表公网出口 IP 验收。
- ARM64 慢速仿真中，TUN 启动后的完整 `nft list ruleset` 超时，核心未被标为就绪，
  临时防护保留。最终 `0.0.0-stage6.vpn.2-1` 在仅核对防护表归属时读取表清单，
  启用防护时仍检查规则和 offload。该包通过 ARM64 的 TUN 与 TUN + Mixed
  切换、双栈路由和 nftables 检查、运行时拒绝离线修复、停核清理和离线修复；
  `x86_64` 实测仍拒绝同名的非 Ackwrap 防护表，未删除该表。
- 测试使用临时密钥与模拟目标，不给容器宿主网络、全特权或宿主配置挂载，
  未注册宿主 binfmt。两架构 IPK 均通过静态 ELF 和归档核对，Windows 和
  OpenWrt 标签后端 `build / test / vet`、前端构建通过。实验容器均已停止；
  未合并、推送、发布或部署生产。不把模拟性能当作路由器性能。

### OpenWrt Docker：单进程防回环规则

`0.0.0-stage7.process-rules-1` 在 `x86_64` 实验网关从旧包正常升级。
新配置只默认排除 Ackwrap；显式添加的 `sing-box` 排除也仍会生成。
通过独立双栈 LAN 客户端验证 TUN + Mixed 下设备策略和 DNS 优先；
停核后 IPv4、IPv6、DNS 均未到达实验源站，管理与非 Ackwrap nftables 表
均保留。procd 重启未改写生成配置的规则顺序，再启核心恢复转发。
两架构 IPK 均完成打包和静态检查，本轮运行回归只在 `x86_64` 执行；
实验容器已停止。

### OpenWrt Docker：崩溃恢复和整包更新门槛

- `0.0.0-stage8.recovery.5-1` 的两个架构通过归档、静态 ELF 和升级标记核验；
  更高版本的未标记资产不会通过更新检查，误标的旧包也不会通过下载后的包内校验。
  校验通过前不会安装辅助依赖、切换防护或运行安装脚本。
- `x86_64` 安装后连续强杀 Ackwrap 7 次，procd 每次都恢复已应用配置，未选用
  未重载候选。SIGSTOP 注入进程卡死后，procd 更换了 PID 并恢复转发；
  测试缩短了看门狗超时，正式包仍用 120 秒。
- `x86_64` 独立 LAN 在故障窗口、手动停核及缺少快照时，IPv4、IPv6 和 DNS 均未触达
  合成上游。模拟启动标识变化时，旧更新标记不会覆盖已关闭的自启开关，也不会用草稿
  填补缺失的快照。恢复 stage7 IPK 及其配置和 SQLite 后，管理与受保护转发恢复。
- `aarch64_generic` 在隔离 Docker 内用三台 OpenWrt 24.10.5 QEMU 来宾分离网关、
  LAN 客户端与合成 WAN。确认无防护的对照请求可直连后，实测 TUN + Mixed 的设备
  双栈转发和 DNS 只走合成代理，同时验证 dnsmasq 接管、恢复和停核还原。SIGKILL
  窗口、手动停核和 `network_repair --force` 后，合成上游均未收到受保护设备的
  IPv4、IPv6 或 DNS 请求。恢复 stage6 IPK 和升级前配置与 SQLite 后，鉴权管理及
  双栈 Mixed 转发通过。
- OpenWrt 标签后端 `build / test / vet`、Linux 定向竞态测试、前端构建及桌面和
  移动端的更新与网络状态测试通过。发布脚本只做静态和模拟检查。实验容器均已停止，
  未触碰生产；仍未验收真机卸载、断电及真实对端。

## 待统一提供环境后的验收

提供环境时请确认目标系统、架构和内核版本、允许的测试范围（是否可启停服务、
改动隔离网络、模拟进程退出或断电），以及管理旁路和可恢复的备份。首轮用临时数据
和合成节点；升级与回滚用旧版数据的隔离副本，不用生产数据目录。

每个目标记录：Ackwrap 提交、`go version -m`、核心和 upstream pin、系统与内核版本、
架构、运行权限、日志及失败回滚结果。收集网络状态时只保留规则、接口、端口和脱敏标识，
不收集真实配置、节点地址、管理密钥或数据库内容。

| 环境 | 准备 | 用例与通过标准 |
| --- | --- | --- |
| OpenWrt Docker | 仅在授权测试机的独立容器；匹配目标 IPK 架构，支持 `/dev/net/tun`、nftables 的宿主内核；容器以 procd 启动，并有 `opkg`、fw4、dnsmasq。不给容器宿主网络或全特权，不挂载宿主配置。 | 验证 IPK 安装、启动、停止和升级路径；分别跑 Mixed、TUN、TUN + Mixed 和 NaiveProxy 合成对端。检查 auto_redirect、DNS 接管、节点暴露、鉴权和崩溃后恢复；运行中的 `network-repair --force` 应拒绝。容器缺少内核能力的用例标为未验证。 |
| OpenWrt 测试路由器 | 独立测试设备、串口或管理旁路、双栈 LAN、备份、上一版已验证 IPK 和核心。使用 x86_64 / aarch64_generic 对应包。 | 分别记录三种入站模式的实际 LAN 转发；检查 FakeIP / Redir-Host、DNS/dnsmasq、fw4、防泄漏、软件/硬件 offload、进程退出及断电恢复。合成流量须无直连泄漏，管理访问不中断。Docker 不能替代这一项。 |
| 补丁和性能 | 合成 SSR、VLESS 加密、证书固定、指定出站、测速与出口 IP 测试端；准备脱敏 Geo 样本与可回滚配置。 | 核对补丁栈的成功和拒绝路径；对比冷启动、重载中断、内存、CPU、包体积；重复启停监测端口、文件句柄和 goroutine 不持续增长。 |

异常恢复顺序：停止 procd/服务的自动拉起，确认 Ackwrap 进程和内嵌实例都退出，
从管理旁路检查所有权记录与系统状态；需要时使用离线 `network-repair`，
不在实例存活时删除锁文件，也不混用旧版网络修复工具。升级前先停止旧服务和旧
`sing-box` 进程，备份数据目录和 OpenWrt 的 UCI、常驻防泄漏策略，并保留可用的旧版包/核心。
回滚切换整个应用版本并恢复升级前快照，核对 DNS、LAN 代理及防泄漏状态后再撤销临时保护。
