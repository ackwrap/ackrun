# Ackwrap Desktop · Windows 预览

Flutter 独立窗口和 Win32 托盘，不使用 WebView、Electron 或浏览器。窄标题栏左侧
为关闭、最小化和最大化/还原，可拖动空白处或双击最大化。桌面端只连接
已经运行的本机 Ackwrap 后端；Go 服务继续持有配置、数据库和内嵌 sing-box。
默认连接 `http://127.0.0.1:18080`。如需修改本机地址或管理 API Token，
进入「配置 → 连接设置」；连接失败时也会显示该入口。
Token 不写入磁盘。有托盘时，关闭窗口会收至托盘，再次打开应用会显示原窗口。
退出桌面端不会停止后端或核心。

桌面端支持：

- 控制面板：核心启停、重启、显式重载；查看订阅用量、运行统计、实时连接和最近观测记录。停核后可修改模式。
- 策略组：在控制面板或策略组页查看、搜索，并切换 Selector 成员。
- 订阅与节点：添加、编辑、同步或删除订阅；搜索、启用或置顶节点，
  探测 TCP 端口可达性并预览导入。
- 配置：查看、选择、生成与保存、备份；停核后可改受管的代理和入站模式。保存
  是选择候选配置，与显式重载分开；停核时重载不会启动核心。
- 日志：查阅核心和应用日志，按内容和级别过滤。

本版本不安装 Windows 系统服务，不自动设置系统代理或提权；TUN 依赖
后端自身的配置和权限。OpenWrt 继续使用原有 Vue 管理页面。

桌面配色、控制面板和策略组以本项目的 [WebUI](../frontend/) 为参照，
使用原生 Flutter 组件和 Ackwrap 现有接口，不嵌入网页。
Windows 标题栏仅用 Win32 处理窗口移动和缩放，按钮与应用界面由 Flutter 绘制。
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

在桌面端的「配置 → 连接设置」填写后端使用的管理令牌。启动桌面进程时也可通过
`ACKWRAP_DESKTOP_URL` 和 `ACKWRAP_API_TOKEN` 提供初始连接信息；
不要把令牌加到 URL、命令行参数或配置文件。

## 验证和打包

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
它验证本机管理鉴权、实时流量、启停重载、配置生成与保存、环回订阅同步和合成节点导入。
内嵌核心固定的 Runtime API 端口 `9097` 必须空闲；不要停止现有服务来腾出该端口。
