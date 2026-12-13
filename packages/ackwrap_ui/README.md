# Ackwrap Flutter Controls

This Flutter-only package implements the [Ackwrap WebUI](../../frontend/) controls. Clients supply API calls, storage, input protection, navigation, and platform integration.

Add a local `path` dependency in `pubspec.yaml` and import `package:ackwrap_ui/ackwrap_ui.dart`.

```dart
final desktopLight = ackwrapTheme(Brightness.light);
final mobileLight = ackwrapTheme(Brightness.light, density: AckwrapDensity.touch);
```

- Pass `glass: true` to `ackwrapTheme` for the adaptive glass palette. Use `AckwrapGlass` around navigation controls and `AckwrapTide` behind the workspace. `AckwrapThemes.resolve` caches the light and dark variants for each host.
- Use `AckwrapCard` for translucent content panels and `AckwrapTabStrip` for groups of choices with a shared selection indicator. Both retain their standard appearance outside the glass theme.
- `compact` follows the WebUI sizing. `touch` retains the colors and states, provides at least 48 logical pixels for interactive controls, and uses the platform font, including Segoe UI on Windows.
- Forms, tables, and dialogs reflow for the available width and system text scale.
- Wrap the navigator in `AckwrapToastHost(child: child!)` in `MaterialApp.builder`. Use `AckwrapToastHost.show(context, message, kind: ...)` for an overlay message.
- Run `flutter pub get` initially and `flutter test --no-pub` in this directory. Component tests run independently of the Windows application and backend.
