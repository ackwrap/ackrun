# Ackwrap Desktop · Windows 预览

Flutter 独立窗口和 Win32 托盘，不使用 WebView、Electron 或浏览器。窄标题栏右侧
依 Windows 顺序排列：最小化、最大化／还原、关闭；可拖动空白处或双击最大化。桌面端只连接
已经运行的本机 Ackwrap 后端；Go 服务继续持有配置、数据库和内嵌 sing-box。
默认连接 `http://127.0.0.1:18080`。如需修改本机地址或管理 API Token，
进入「设置 → 连接设置」；连接失败时也会显示该入口。
Token 不写入磁盘。有托盘时，关闭窗口会收至托盘，再次打开应用会显示原窗口。
退出桌面端不会停止后端或核心。

桌面端支持：

- **控制面板**：展示核心状态、订阅用量、模式、统计、连接和策略组。启停、重启、重载、检查更新和 Mixed 认证优先直接显示，空间不足时收进「更多核心操作」；定时重启单独显示。不提供外部节点面板。Mixed 认证显式保存并读回，密码默认隐藏；复制代理地址须手动触发。无配置时可确认生成默认配置，不会启动核心。停核后可修改模式，只能切换 Selector 成员。
- **IP 地址与访问检查**：控制面板可见时自动从桌面客户端发起 HTTP 请求，每轮完成后等待一分钟；也可手动刷新。离开页面或隐藏窗口时暂停定时刷新。不携带管理凭据，不自动查询归属地。IP 地址可手动复制；访问检查显示 HTTP 能否响应和耗时，不代表站点业务正常。
- **订阅管理**：添加、编辑、同步和删除订阅；设置定时同步、User-Agent 和超时。「本地订阅导入」支持 URI List、Clash YAML 和 sing-box JSON；粘贴后自动解析，默认隐藏输入原文，预览只显示脱敏名称和协议。点击「导入节点」后读回「本地节点源」及节点数；点节点数可进入该来源的节点列表。该来源不可编辑或同步，清空需确认并保留来源行。
- **节点管理**：可筛选节点、查看脱敏详情、批量改名、启停、设为首选或确认删除。单条和批量分享由用户主动复制，链接不在界面展示、不写盘。路由追踪和出口 IP 由本机后端执行，需主动开始；Geo 查询默认不执行。
- **节点分组**：同页切换，支持详情、创建、编辑、按启用节点手动选取、智能快速配置和确认删除；内置「全球直连」只读。宽窗为十列表格，窄窗显示字段卡片。分组设置与当前运行中的 Selector 切换是不同操作。
- **规则管理**：宽窗为横滚表格、窄窗为卡片；可展开筛选、查看详情，增删改常用直连/阻断规则。清除筛选后，可拖动排序手柄或按方向键调整顺序；广告拦截和最终策略位置固定，排序只保存草稿。规则订阅可新增、编辑、启停、删除、同步单条或全部、预览 source／Clash JSON，并生成引用规则；订阅地址默认隐藏。
- **规则分享／导入**：「分享」将规则分享码直接复制到剪贴板，不在界面展示。「导入」可粘贴分享码并显式提交：按名称合并，更新同名规则和最终策略，保留其他规则；读回列表后显示新增和更新数量。不导入节点、策略组或规则订阅，不重载配置。
- **GEO 规则**：「规则管理 → GEO 规则」可搜索 GeoSite 分类或 GeoIP 区域，点选候选，也可手动输入、按 Enter 添加。匹配值和 `rule_set` 预览即时更新。新建代理规则时，规则与策略一次保存并读回；已有代理规则可以修改匹配条件和规则状态，保留名称、出站和策略绑定。保存只更新草稿。
- **混合规则**：「规则管理 → 自定义规则 → 混合规则」可添加和删除条件，组合域名、CIDR、进程名称、GeoIP、GeoSite 和规则集。预览按类型展开，保存后读回草稿；修改已有代理规则的条件不改变策略绑定。
- **代理策略**：非系统代理规则可点「编辑策略」，改用手动切换或自动选择、引用节点组或手选节点，也可为尚未绑定的规则配置策略。设备规则只允许固定一个启用的代理节点。保存后读回策略与绑定，不改规则条件或启停状态，不重载配置。
- **Geo 数据库**：在规则管理中展开，更新单个或全部数据库、设置下载代理及自动更新周期，并查询 GeoIP 和分页反查 GeoSite。更新和域名解析由本机后端执行；打开页面或展开卡片不会触发下载或查询。
- **DNS 管理**：按 WebUI 同页显示全局设置、DNS 模式、服务器、Hosts 和规则；三张表支持横滚，窄窗改为卡片。服务器可编辑地址解析器、两类解析策略、出站和 Client Subnet；已有地址留空时保留，其他底层选项不随表单清除。DNS 规则支持 WebUI 的十种匹配条件，也可保留和编辑由这些条件组成的组合规则。自定义逻辑、设备来源条件及旧版 FakeIP 规则不开放编辑。服务器支持拖动或键盘排序，规则使用上移／下移；全局设置和 DNS 模式分别保存，真实 IP 例外可查看并跳到规则表编辑。
- **配置生成**：按 WebUI 排列生成参数、模块卡片和保存弹窗。完整配置生成页的 Mixed 监听地址固定为环回；点击生成后可展开、查看和复制脱敏摘要，不显示带凭据的完整配置。保存时可省略 `.json`，同名文件需显式确认。「配置文件与模式」可选用文件、备份和查看备份。确认后只能恢复服务端最新备份，恢复并选用备份对应的原文件，不启动或重载核心。保存不会重载，停核时重载不会启动核心。
- **日志**：按 WebUI 排列核心／应用标签、级别和时间／级别／正文三列；宽窗并排、窄窗换行。新日志出现在底部，向上滚动或选中文字会暂停跟随，实时连接断开时用轮询回退。搜索可按内容或来源标签过滤；清空前需确认，只影响当前来源。
- **设置**：常规分类包括连通性测速、GeoIP Provider、NTP 和核心设置。NTP 显式保存；桌面不发探测，保存测速设置前会提示后端自动应用。网络与防火墙展示配置和本机后端的核验结果；在后端允许且核心不运行时可调整接管选项，设备防泄漏需单独确认并读回核验。流量排除支持五种匹配类型，添加和删除只改草稿，保存后读回；变更接口排除须先停核。实验性功能可管理 Clash API 端口、密钥与运行缓存；密钥默认隐藏，改动只在显式保存时提交，保留外部控制面板设置并读回核验。检查更新由用户手动触发本机后端查询版本；桌面显示已有安装状态和脱敏日志，支持复制官方发布说明链接及显式保存下载代理设置，不下载或安装更新包。桌面不执行网络修复，不管理系统防火墙区域或端口。本机连接设置保留为独立对话框。
- **Geo 数据来源**：在「常规设置 → 核心与 Geo 设置」选择 SagerNet 或 Loyalsoldier，选中不同来源即提交。本机后端负责下载与校验，桌面显示处理状态并读回确认；失败时显示读回的来源。桌面不直接下载 Geo 数据，不自动生成、保存或重载配置。
- **Ackrun MCP 设置**：启用或关闭服务、生成与确认更换 Token。已有 Token 不会读回，新签发的 Token 默认隐藏，只在当前页面内保留；客户端预览始终只含占位符。地址编辑仅影响主动复制的配置，不改变管理连接，不调用 MCP 工具，也不接入 SSH MCP。

本版本不安装 Windows 系统服务，不自动设置系统代理或提权；TUN 依赖
后端自身的配置和权限。设备规则的新增、MAC／IP／网段及直连域名白名单编辑不纳入
[桌面迁移范围](../AGENTS.md#data-and-runtime-boundaries)，请使用 WebUI。SSH 等仍使用 WebUI。
系统防火墙区域、端口与网络修复仍由 LuCI 管理。

桌面导航、页面布局和操作流程以本项目的 [WebUI](../frontend/) 为参照，
使用原生 Flutter 组件和 Ackwrap 现有接口，不嵌入网页。当前页名称仅在导航显示，
内容区保留必要的操作和区块标题。
按钮、输入框、选择器、导航项、筛选标签、模式分段、表格、弹窗和 Toast 来自 [`ackwrap_ui`](../packages/ackwrap_ui/)，
桌面端使用其 WebUI 紧凑主题；将来的移动客户端可直接使用同一套控件的触控主题。
短时操作反馈从顶部浮出并自动关闭，不遮挡点击；连接故障和表单错误仍留在对应位置。
订阅表单保留周期、时间、每周／每月字段的禁用状态，宽窗并排、窄窗纵排；
订阅列表在桌面宽度使用可横向滚动的九列表格，窄窗改为卡片。节点数可打开按订阅筛选的节点列表；
同页可管理节点过滤规则。现有订阅链接和过滤表达式都不展示，编辑时留空可保留原值。
Windows 原生字体、系统交互与未迁移的页面不属于像素级一致的范围。
窄窗口中控制面板会改为单列，订阅表单随窗口宽度调整。
Windows 标题栏仅用 Win32 处理窗口移动和缩放，按钮与应用界面由 Flutter 绘制。
Windows 启动时默认最大化，保留任务栏和窗口按钮；绿色按钮可还原为普通窗口，托盘唤回不会重新最大化。
`assets/ackwrap.png` 与 WebUI 的 `frontend/public/favicon.png` 使用同一项目图标。

## 开发运行

开发环境：Flutter 3.44.8 / Dart 3.12.2、Visual Studio 的
[Desktop development with C++ 工作负载](https://docs.flutter.dev/platform-integration/windows/setup)。
这些是构建机的依赖，不是用户运行桌面端需要单独安装的应用。

如果还没有本机后端，在仓库 `backend/` 下启动一个；如果已有后端，跳过这一步。
使用现有配置前先确认该数据目录没有被别的 Ackwrap 进程使用。

```powershell
$env:ACKWRAP_LISTEN_ADDR = '127.0.0.1:18080'
$env:ACKWRAP_API_TOKEN = [Convert]::ToHexString([Security.Cryptography.RandomNumberGenerator]::GetBytes(32))
python scripts/embedded-core.py run ./cmd/server
```

从另一个终端切到 `desktop/`：

```powershell
flutter pub get --enforce-lockfile
flutter run -d windows
```

在桌面端的「设置 → 连接设置」填写后端使用的管理令牌。启动桌面进程时也可通过
`ACKWRAP_DESKTOP_URL` 和 `ACKWRAP_API_TOKEN` 提供初始连接信息；
不要把令牌加到 URL、命令行参数或配置文件。

## 验证和打包

接口层由 `lib/management_routes.dart` 统一定义 Go 的 `/api/v1` 方法与路径，
通过 `AckwrapApi.callManagement` 调用 JSON／204 接口，WebSocket、规则集内容和
SFTP 文件流使用专用方法。不把已封装等同于界面已接通；MCP 设置在管理范围内，
独立 `/mcp`、`/mcp/ssh` 工具协议和临时文件传输不属于桌面 WebUI 管理接口。
`test/management_routes_test.dart` 会核对 Go 注册并逐条发送环回合成请求，
不会操作真实主机或真实数据。
`test/geo_sort_loopback_test.dart` 用 1440／420 像素宽的原生控件验证 Geo 查询、分页、
自动更新读回、WebSocket 进度及轮询回退，并核对排序请求体和失败后的实际顺序。
`test/route_rule_form_workflow_test.dart` 覆盖 GEO 规则分类搜索，以及混合条件增删、分组预览、保存和读回。
将 `ACKWRAP_GEO_RULE_EVIDENCE` 指向一个已创建的目录，可输出 Flutter 请求回执。
从 `desktop/` 用 Node.js 22+ 运行
`node test/support/geo_rule_chrome.cjs <Chrome 路径> <Dart 可执行文件> <离线 WebUI 静态目录> <回执目录>`，
可在 Chrome 中使用同一个环回夹具复核宽窄窗交互；不访问部署 API。
Chrome 命令加 `--mixed` 验证混合规则；将 `ACKWRAP_MIXED_RULE_EVIDENCE` 指向已创建的目录可导出对应 Flutter 回执。
`test/rule_sharing_workflow_test.dart` 验证分享复制、取消不写入、导入错误与成功后读回。
Chrome 命令加 `--sharing` 验证同一流程；将 `ACKWRAP_RULE_SHARE_EVIDENCE` 指向回执目录可导出 Flutter 回执。
两边测试均拦截剪贴板调用，不改系统剪贴板；回执不记录分享码原文。
`test/rule_strategy_workflow_test.dart` 核对已有策略的编辑、设备单节点选择、首次绑定、拒绝后重试和策略读回。
Chrome 命令加 `--strategy` 验证对应流程；将 `ACKWRAP_RULE_STRATEGY_EVIDENCE` 指向已创建的目录可导出 Flutter 回执。

在 `desktop/` 下执行：

```powershell
flutter analyze --no-pub
flutter test --no-pub
flutter build windows --release
```

Windows x64 产物位于 `build/windows/x64/runner/Release/`。便携分发时应保留同目录的
`ackwrap_desktop.exe`、`flutter_windows.dll`、打包带上的 DLL 和完整 `data/` 目录，
不要单独复制 EXE。程序使用随包的 Flutter 引擎，不依赖 WebView2。

可选真后端测试：先在 `backend/` 用 `python scripts/embedded-core.py build -o <测试目录>\ackwrap-backend.exe ./cmd/server`
构建临时测试程序，再从 `desktop/` 执行：

```powershell
$env:ACKWRAP_DESKTOP_TEST_BACKEND = 'C:\path\to\ackwrap-backend.exe'
flutter test --no-pub test/live_backend_test.dart
```

该测试只启动自建临时数据目录和合成 Mixed 配置，不读取现有配置、不改系统代理、不使用 TUN。
它验证本机管理鉴权、实时流量、启停重载、配置生成与保存、恢复后的选用和原文件内容，以及合成订阅、节点、路由、DNS 和设置读回。默认配置只生成，不启动；实际用于启动核心的合成配置仅监听环回。
`test/dashboard_workflow_test.dart` 通过环回夹具核对控制面板的请求和读回，包括 IP、访问检查和更新检查；不访问真实站点、不下载更新。
内嵌核心固定的 Runtime API 端口 `9097` 必须空闲；不要停止现有服务来腾出该端口。
