# Ackwrap Desktop · Windows 预览

Flutter 独立窗口和 Win32 托盘，不使用 WebView、Electron 或浏览器。桌面端只连接
已经运行的本机 Ackwrap 后端；Go 服务继续持有配置、数据库和内嵌 sing-box。
默认连接 `http://127.0.0.1:18080`，也可在界面里修改本机地址并输入管理 API Token。
Token 不写入磁盘。有托盘时，关闭窗口会收至托盘，再次打开应用会显示原窗口。
退出桌面端不会停止后端或核心。

首版提供核心状态、启动、停止、显式重载、策略组成员切换和实时日志。
需要使用后端已有的活动 sing-box 配置；本版本不安装 Windows 系统服务，
不自动改系统代理、TUN 或防火墙，也不替代 OpenWrt 的 Vue 管理页面。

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

在桌面端的「连接设置」填写后端使用的管理令牌。启动桌面进程时也可通过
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
内嵌核心固定的 Runtime API 端口 `9097` 必须空闲；不要停止现有服务来腾出该端口。
