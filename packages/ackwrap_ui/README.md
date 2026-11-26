# Ackwrap Flutter 控件

这一包是 [Ackwrap WebUI](../../frontend/) 控件的 Flutter 实现。仅依赖 Flutter；
不读取 API、数据库或系统代理，也不包含 Win32、托盘、路由或平台插件。

客户端通过 `pubspec.yaml` 中的本地 `path` 依赖使用 `package:ackwrap_ui/ackwrap_ui.dart`。

```dart
final desktopLight = ackwrapTheme(Brightness.light);
final mobileLight = ackwrapTheme(Brightness.light, density: AckwrapDensity.touch);
```

- `compact` 对照 WebUI 的控件尺寸。`touch` 保留同一配色和状态，交互控件按至少
  48 逻辑像素留出空间，并使用目标平台的默认字体（Windows 使用 Segoe UI）。
- 表单、表格和弹窗按可用宽度与系统字号重排。业务调用、输入保护和导航由客户端负责。
- 在 `MaterialApp.builder` 中用 `AckwrapToastHost(child: child!)` 包住导航器，
  页面即可用 `AckwrapToastHost.show(context, message, kind: ...)` 显示不占位的顶部提示。
- 在本目录执行 `flutter test --no-pub`（首次先运行 `flutter pub get`）验证控件，
  移动端无需启动 Windows 项目或本机服务即可运行这套测试。
