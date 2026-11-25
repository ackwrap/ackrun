# 内嵌核心交互清单与迁移顺序

范围：OpenWrt 正式 `embedded` 版本。基线为 Ackwrap `76c0e6b`、wrapper
`e678aac7`、sing-box `c005f353` (`v1.14.4`)。本表记录**迁移前**的调用关系：
核心已在同一进程，表中的 HTTP 是原双进程架构留下的回环调用。对外入口不是待删除清单。

## Ackwrap → 核心

| 调用方 | 回环接口／用途 | 处理 |
| --- | --- | --- |
| [节点暴露及核心启动](internal/service/core_node_exposure.go) | 私有 `127.0.0.1:9097`：`GET /api/v1/health` 等启动；`GET /api/v1/node-exposures` 读实际监听，`PUT` / `DELETE /api/v1/node-exposures/{id}` 做同步和增删改。 | 第 2 步去掉重复健康轮询。第 3 步的联调实现直接操作 `0001` 的同一个运行时控制器；HTTP 入口保留原鉴权与路由。 |
| [运行时路由补丁](../core/patches/0001-runtime-routing.patch) | `9097` 还提供 `GET` / `PUT /api/v1/runtime-routing` 和 `GET /api/v1/access-events`。Ackwrap 规则和订阅流程没有调用这些入口。 | 保留既有接口；没有调用方可迁移，不自动接到设备路由、DNS 或防泄漏。 |
| [Clash 管理转发](internal/handler/clash_proxy.go) | WebUI 的 `PUT /api/v1/clash/proxies/*name` 转发到 Clash `PUT /proxies/{name}` 切换已有策略组成员。 | 首批改为调用当前核心的 `Selector.SelectOutbound`，保留原路径、管理端鉴权和响应。 |
| 同上 | `GET /api/v1/clash/proxies`、`GET /api/v1/clash/connections`、WebSocket `GET /api/v1/clash/traffic` 转发到 Clash 对应路径；外部面板也使用 Clash 自己的监听。 | 现有 Clash 序列化、事件流和 HTTP handler 未通过库导出。以后复用原 handler 时再去掉内部转发，不在 Ackwrap 仿制一套 Clash 接口。 |
| [流量采样](internal/service/traffic_usage.go) | 后台及核心停止前另行调用 Clash `GET /connections`，只取累计上下行计数。 | 首批直接读取该核心实例的流量管理器；计数与实例 ID 同时获取，避免跨重载串账。 |
| [节点测速](internal/service/node.go)／[策略组健康检查](internal/service/proxy_collection_health.go) | 用 Clash `GET /proxies/{name}/delay` 测已加载的出站；普通 TCP 探测另走节点地址，不经过核心 API。 | 首批直接调用同一 `URLTest`，保留超时、历史/组重选和链式出站；节点不在当前实例时不能降级成直连 TCP。 |
| [出口 IP](internal/service/core_exit_ip.go) | 先 `GET /proxies` 定位当前出站，再 `GET /proxies/{name}/exit-ip` 用 `0002` 的固定探测源，经指定出站请求。 | 第 3 步的联调实现从当前实例定位并探测出站；与原 Clash 入口共享探测和错误分类，不改变策略组。 |
| [网络诊断](internal/service/singbox.go) | `NetworkCheck` 用 Clash `GET /version` 验证实际端口、鉴权。当前未注册为 WebUI 路由。 | 保留真实端口诊断；不能用内存中的版本号冒充对外端口可访问。 |

Clash 本机转发端口来自实验设置（默认 `9090`）；它不是 `9097` 的固定 Runtime
API。`/api/v1/runtime`、`/api/v1/core/*`、`/api/v1/realtime/ws` 等 Ackwrap
入口直接调用管理服务，保持不变。独立核心安装接口已退为兼容响应，不再启动下载进程。

## 核心 → Ackwrap

| 调用方 | 回环接口／用途 | 处理 |
| --- | --- | --- |
| [生成的规则订阅](internal/service/config_generator.go) | 核心按远程规则集配置读取 Ackwrap `GET /api/v1/rules/subscriptions/{id}/content`；后端负责缓存、必要时获取上游及转换。 | 独立阶段再评估，通过本地读入替换时要保留缓存、鉴权边界、更新和失败回退，并验证启动和重载。首批不改规则下载方式。 |
| [生成的 Geo 分类](internal/service/route_rule_geo.go) | 仍走远程规则集的分类通过 `GET /api/v1/rules/geo/rule-sets/{tag}/content` 读取 SRS。已经物化为本地文件或内联的分类不走这条路径。 | 与规则订阅一起核验；先保留 24 小时更新、缓存及旧配置兼容，不把所有 Geo 分类误算成回环请求。 |

原 `sing-box check`、进程启停和日志管道已经使用库校验、`Box.Start/Close`
和进程内日志回调；不再启动新进程读取版本。配置文件仍承担启动、持久化和回滚，
不是内部 RPC。TUN/策略路由、dnsmasq、fw4、LuCI 离线修复、实际代理监听、
SSH 远程部署和访客/WebUI 鉴权不是两个程序之间可删除的通信。

## 迁移与验收顺序

1. **当前核心可直接操作的路径**：策略组切换、节点及策略组测速、流量采样。
   只接入已就绪的实例；停止、替换或目标不存在时明确失败，不向 Clash HTTP 回退。
   检查配置中的 Clash 地址与数据库设置不一致时这些功能仍针对当前实例，
   外部 Clash REST/WebSocket 与策略接口不变。
2. **收敛启动交接**：`Box.Start` 成功后不再单独轮询 `9097/health`，只执行实际
   节点暴露同步，并遵守启动取消和期限。TUN 所有权、DNS 真实探测、设备防护、
   同步失败后的回滚不变。`/health` 仍作为独立 HTTP 接口保留。
3. **复用补丁逻辑**：先迁移 `0001` 的节点暴露、再迁移 `0002` 的出口 IP；
   只导出窄的库方法，保持旧 HTTP 为同一实现上的适配层。补丁和接线在 Ackwrap
   一起受版本控制，不再需要更新 wrapper gitlink。
4. **剩余桥接**：分别评估 Clash 读接口/流式转发，以及核心读取规则集的回环请求。
   不能因去掉回环而减弱鉴权、改变请求代理方式或绕过配置验证。

本轮不实现普通节点与策略组成员增量热更，不更改整份配置的生成、保存及显式重载语义。
所有本地验证使用合成配置和对端；OpenWrt TUN、DNS 接管和设备防护仍按
[迁移验收清单](EMBEDDED-CORE.md#待统一提供环境后的验收)验证。

## 首批结果

第 1、2 步已在 `embedded` 完成；当时第 3、4 步、wrapper 及两级 gitlink 未改。

- [回环集成用例](internal/application/embedded_runtime_ops_test.go)不启动实际 Clash
  监听，把数据库中的 Clash 端口指向本地计数器。验证策略组切换影响真实 Mixed
  转发、节点测速走实际出站、流量按实例采样，同时该端口收到零个请求。
  未授权选择被拒；节点不存在或核心停止有明确失败，停止时取消在途测速。
- [既有生命周期用例](internal/application/embedded_integration_test.go)继续覆盖 Clash
  读取、Runtime `/health`、节点暴露、启停和重载回滚。启动同步用例覆盖单次请求失败、
  实例退出和期限，不依赖专用健康轮询。
- Windows 本地以固定补丁栈通过后端 `build`、`test`、`vet`；上述重点用例
  `-race -count=5` 通过。未构建新 IPK、未操作 OpenWrt 设备或创建真实 TUN。

## 第 3 步结果

将已验证的 wrapper `956d2f87` 的五份补丁迁到 [Ackwrap 仓库](../core/README.md)，
固定官方 `c005f353`，移除 wrapper 子模块。本地及 OpenWrt 的正常构建均使用
这套源和补丁，不需要本地 `go.work` 覆盖或另一种核心选项。

- **节点暴露**：[回环用例](internal/application/embedded_node_exposure_test.go)
  将 `9097` 配成仅 HTTPS，验证 Ackwrap 不依赖原明文 HTTP 客户端即可启动同步、
  增删改和转发。Runtime HTTP 验证使用原令牌，看到的是同一份监听状态。启动同步遇到
  已占用端口时不就绪，释放后可重试；运行中的端口冲突会恢复数据库和旧监听。
  配置快照锁先于核心生命周期锁，防止重载夹在变更与回滚之间。
- **出口 IP**：[回环用例](internal/application/embedded_exit_ip_test.go)
  关闭实际 Clash 监听并将配置端口指向计数器（零请求）。固定探测通过已载入的指定出站，
  验证合成的 IPv4/IPv6、HTTP 错误分类、不可信证书的 TLS 错误阶段及停止时关闭在途
  CONNECT。原 Clash 入口保留鉴权、回环限制、探测参数和系统证书信任策略。
  合成 CA 仅注入测试请求，不修改宿主信任库；未访问公网探测源。

验证记录见 [内嵌核心验收](EMBEDDED-CORE.md)。不改变配置生成、保存、显式重载以及真实网络防护。

## 第 4 步待评估

- Clash 只读接口和流仍由私有 HTTP handler 提供。应复用原序列化与流处理，只桥接
  已注册路径，不能用流量快照仿制 Clash 协议或替代实际端口诊断。
- `RemoteRuleSet` 的原路径处理校验、刷新和缓存。订阅更新会更换缓存路径并移除旧文件，
  不能将活动配置直接指向一次读取的缓存。进程内内容入口只应处理 Ackwrap 自己生成的
  规则集；第三方远程地址、定时更新、上游代理和对外内容下载仍保持原语义。
