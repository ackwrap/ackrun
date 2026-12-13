import 'dart:async';
import 'dart:io';

import 'package:ackwrap_desktop/dashboard_probe_api.dart';
import 'package:ackwrap_desktop/desktop_app.dart';
import 'package:ackwrap_desktop/desktop_preferences.dart';
import 'package:ackwrap_desktop/l10n/desktop_language.dart';
import 'package:ackwrap_desktop/l10n/desktop_ui_labels.dart';
import 'package:ackwrap_desktop/ui/desktop_motion.dart';
import 'package:ackwrap_desktop/ui/desktop_session.dart';
import 'package:ackwrap_desktop/ui/workspace_page_insets.dart';
import 'package:ackwrap_ui/ackwrap_ui.dart';
// Keep the same Material types as ackwrap_ui and its shared page widgets.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'vpn_controller.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
  initializeDesktopLanguage(WidgetsBinding.instance.platformDispatcher.locales);
  runApp(const AckwrapMobile());
}

String _text(String zh, String en) =>
    desktopLocale.languageCode == 'zh' ? zh : en;

class _MemoryLanguagePreference extends DesktopLanguagePreference {
  _MemoryLanguagePreference() : super(null);

  Locale? _preferred;
  bool userModified = false;

  @override
  Locale? get preferred => _preferred;

  @override
  Future<void> load() async {}

  @override
  Future<void> save(Locale? locale) async {
    _preferred = locale;
    userModified = true;
  }
}

class _MemoryMotionPreference extends DesktopMotionPreference {
  _MemoryMotionPreference() : super(null);

  bool _simplified = false;

  @override
  bool get simplified => _simplified;

  @override
  Future<void> load() async {}

  @override
  Future<void> save(bool value) async {
    _simplified = value;
  }
}

class AckwrapMobile extends StatefulWidget {
  const AckwrapMobile({
    super.key,
    this.apiFactory,
    this.probe,
    this.languagePreference,
    this.motionPreference,
  });

  final DesktopApiFactory? apiFactory;
  final DashboardProbe? probe;
  final DesktopLanguagePreference? languagePreference;
  final DesktopMotionPreference? motionPreference;

  @override
  State<AckwrapMobile> createState() => _AckwrapMobileState();
}

class _AckwrapMobileState extends State<AckwrapMobile>
    with WidgetsBindingObserver {
  final _toast = GlobalKey<AckwrapToastHostState>();
  late final _lightTheme = ackwrapTheme(
    Brightness.light,
    density: AckwrapDensity.mobile,
  );
  late final _darkTheme = ackwrapTheme(
    Brightness.dark,
    density: AckwrapDensity.mobile,
  );
  late final VpnController vpn;
  late DesktopLanguagePreference _languagePreference =
      widget.languagePreference ?? _MemoryLanguagePreference();
  late DesktopMotionPreference _motionPreference =
      widget.motionPreference ?? _MemoryMotionPreference();
  late bool _simplifiedMotion = _motionPreference.simplified;
  ThemeMode _mode = ThemeMode.dark;
  File? _themeFile;
  String? _loadedFilesDir;
  DesktopSession? _observedSession;
  Object? _toastOwner;
  bool _foreground = true;
  bool _savingMotion = false;
  bool _userChangedTheme = false;
  bool _userChangedMotion = false;

  @override
  void initState() {
    super.initState();
    _foreground = DesktopMotion.isForeground(
      WidgetsBinding.instance.lifecycleState,
    );
    WidgetsBinding.instance.addObserver(this);
    desktopLocaleChanges.addListener(_onLanguageChanged);
    vpn = VpnController(
      apiFactory: widget.apiFactory,
      onOperation: (result) => _toast.currentState?.show(
        result.message,
        kind: result.succeeded
            ? AckwrapToastKind.success
            : AckwrapToastKind.error,
      ),
    );
    vpn.addListener(_onVpnChanged);
    vpn.attach();
    _onVpnChanged();
  }

  @override
  void didUpdateWidget(AckwrapMobile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.languagePreference != oldWidget.languagePreference &&
        widget.languagePreference != null) {
      _languagePreference = widget.languagePreference!;
    }
    if (widget.motionPreference != oldWidget.motionPreference &&
        widget.motionPreference != null) {
      _motionPreference = widget.motionPreference!;
      _simplifiedMotion = _motionPreference.simplified;
    }
  }

  @override
  void didChangeLocales(List<Locale>? locales) {
    initializeDesktopLanguage(
      locales ?? const [],
      preferred: _languagePreference.preferred,
    );
  }

  void _onLanguageChanged() {
    _toast.currentState?.clear();
    setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final foreground = DesktopMotion.isForeground(state);
    if (_foreground != foreground) setState(() => _foreground = foreground);
    final visible = state == AppLifecycleState.resumed;
    vpn.setVisible(visible);
    if (!visible) {
      PaintingBinding.instance.imageCache.clear();
    }
  }

  void _onVpnChanged() {
    final session = vpn.session;
    if (!identical(session, _observedSession)) {
      _observedSession?.removeListener(_clearStaleToasts);
      _observedSession = session;
      session?.addListener(_clearStaleToasts);
      _clearStaleToasts();
    }
    final dir = vpn.filesDir;
    if (dir != null && dir != _loadedFilesDir) {
      _loadedFilesDir = dir;
      unawaited(_loadFilesPreferences(dir));
    }
  }

  void _clearStaleToasts() {
    final owner = _observedSession?.connectionIdentity;
    if (!identical(owner, _toastOwner)) {
      _toastOwner = owner;
      _toast.currentState?.clear();
    }
  }

  Future<void> _loadFilesPreferences(String dir) async {
    final separator = Platform.pathSeparator;
    final language =
        widget.languagePreference ??
        DesktopLanguagePreference(File('$dir${separator}language'));
    final motion =
        widget.motionPreference ??
        DesktopMotionPreference(File('$dir${separator}motion'));
    final themeFile = File('$dir${separator}theme');
    if (widget.languagePreference == null) {
      await language.load();
    }
    if (widget.motionPreference == null) {
      await motion.load();
    }
    ThemeMode? loadedTheme;
    try {
      loadedTheme = switch ((await themeFile.readAsString()).trim()) {
        'light' => ThemeMode.light,
        'dark' => ThemeMode.dark,
        _ => null,
      };
    } on FileSystemException {
      loadedTheme = null;
    }
    if (!mounted || _loadedFilesDir != dir) return;
    final currentLanguage = _languagePreference;
    final userChangedLanguage =
        widget.languagePreference == null &&
        currentLanguage is _MemoryLanguagePreference &&
        currentLanguage.userModified;
    final userLocale = currentLanguage.preferred;
    final userChangedMotion =
        widget.motionPreference == null && _userChangedMotion;
    final userMotion = _simplifiedMotion;
    final userChangedTheme = _userChangedTheme;
    final userTheme = _mode;

    if (widget.languagePreference == null) {
      if (userChangedLanguage) {
        initializeDesktopLanguage(
          WidgetsBinding.instance.platformDispatcher.locales,
          preferred: userLocale,
        );
      } else if (language.preferred != null) {
        initializeDesktopLanguage(
          WidgetsBinding.instance.platformDispatcher.locales,
          preferred: language.preferred,
        );
      }
    }
    setState(() {
      _languagePreference = language;
      _motionPreference = motion;
      _themeFile = themeFile;
      if (widget.motionPreference == null && !userChangedMotion) {
        _simplifiedMotion = motion.simplified;
      }
      if (!userChangedTheme && loadedTheme != null) {
        _mode = loadedTheme;
      }
    });
    if (userChangedLanguage) {
      try {
        await language.save(userLocale);
      } on FileSystemException {
        // Keep the active in-session language if disk persistence fails.
      }
    }
    if (userChangedMotion) {
      try {
        await motion.save(userMotion);
      } on FileSystemException {
        // Keep the active in-session motion setting if disk persistence fails.
      }
    }
    if (userChangedTheme) {
      await _saveThemeMode(themeFile, userTheme);
    }
  }

  Future<void> _setSimplifiedMotion(bool value) async {
    _userChangedMotion = true;
    if (_savingMotion || _simplifiedMotion == value) return;
    _savingMotion = true;
    try {
      await _motionPreference.save(value);
      if (mounted) setState(() => _simplifiedMotion = value);
    } finally {
      _savingMotion = false;
    }
  }

  void _setThemeMode(ThemeMode next) {
    _userChangedTheme = true;
    if (_mode == next) return;
    setState(() => _mode = next);
    final file = _themeFile;
    if (file != null) {
      unawaited(_saveThemeMode(file, next));
    }
  }

  Future<void> _saveThemeMode(File file, ThemeMode value) async {
    try {
      await writeDesktopPreference(
        file,
        value == ThemeMode.light ? 'light' : 'dark',
      );
    } on FileSystemException {
      // Keep the active in-memory theme if disk persistence fails.
    }
  }

  @override
  void dispose() {
    _observedSession?.removeListener(_clearStaleToasts);
    vpn.removeListener(_onVpnChanged);
    desktopLocaleChanges.removeListener(_onLanguageChanged);
    WidgetsBinding.instance.removeObserver(this);
    vpn.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Ackwrap',
    debugShowCheckedModeBanner: false,
    theme: _lightTheme,
    darkTheme: _darkTheme,
    themeMode: _mode,
    themeAnimationDuration:
        !_foreground ||
            _simplifiedMotion ||
            MediaQuery.maybeOf(context)?.disableAnimations == true
        ? Duration.zero
        : DesktopMotion.transition,
    locale: desktopLocale,
    supportedLocales: supportedDesktopLocales,
    localizationsDelegates: desktopLocalizationDelegates,
    builder: (context, child) {
      final dark = Theme.of(context).brightness == Brightness.dark;
      final media = MediaQuery.of(context);
      return AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle(
          statusBarColor: Colors.transparent,
          statusBarIconBrightness: dark ? Brightness.light : Brightness.dark,
          statusBarBrightness: dark ? Brightness.dark : Brightness.light,
          systemNavigationBarColor: Colors.transparent,
          systemNavigationBarDividerColor: Colors.transparent,
          systemNavigationBarIconBrightness: dark
              ? Brightness.light
              : Brightness.dark,
          systemNavigationBarContrastEnforced: false,
        ),
        child: MediaQuery(
          data: media.copyWith(
            disableAnimations: media.disableAnimations || _simplifiedMotion,
          ),
          child: TickerMode(
            enabled: _foreground,
            child: AckwrapToastHost(
              key: _toast,
              labelForKind: desktopToastLabel,
              child: ListenableBuilder(
                listenable: vpn,
                child: child,
                builder: (_, navigator) => SystemVpnScope(
                  connected: vpn.connected,
                  pending: vpn.pending,
                  label: vpn.connected
                      ? _text('断开 VPN', 'Disconnect VPN')
                      : _text('连接 VPN', 'Connect VPN'),
                  toggle: vpn.pending || vpn.unavailable ? null : vpn.toggle,
                  child: navigator!,
                ),
              ),
            ),
          ),
        ),
      );
    },
    home: ListenableBuilder(
      listenable: vpn,
      builder: (context, _) {
        final session = vpn.session;
        if (session == null) {
          return _StartupScreen(vpn: vpn);
        }
        return ListenableBuilder(
          listenable: session,
          builder: (context, _) {
            final failure = vpn.error.isNotEmpty
                ? vpn.error
                : vpn.unavailable
                ? strings.connectionFailed
                : session.connectionError;
            return AckwrapWorkspace(
              key: ObjectKey(session),
              session: session,
              probe: widget.probe,
              allowConnectionEdit: false,
              languagePreference: _languagePreference,
              simplifiedMotion: _simplifiedMotion,
              onSimplifiedMotionChanged: _setSimplifiedMotion,
              changeTheme: (brightness) => _setThemeMode(
                brightness == Brightness.dark
                    ? ThemeMode.light
                    : ThemeMode.dark,
              ),
              notice: failure == null
                  ? null
                  : AckwrapNotice(
                      message: failure,
                      isError: true,
                      actionLabel: _text('重试', 'Retry'),
                      onAction: vpn.retry,
                    ),
            );
          },
        );
      },
    ),
  );
}

class _StartupScreen extends StatelessWidget {
  const _StartupScreen({required this.vpn});

  final VpnController vpn;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final failed = vpn.unavailable || vpn.error.isNotEmpty;
    return Scaffold(
      body: DecoratedBox(
        decoration: BoxDecoration(
          gradient: t.dark
              ? const LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    Color(0xff141315),
                    Color(0xff081518),
                    Color(0xff0d0e13),
                  ],
                )
              : null,
        ),
        child: SizedBox.expand(
          child: SafeArea(
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(28),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 16,
                  children: [
                    Image.asset(
                      'assets/ackwrap.png',
                      package: 'ackwrap_desktop',
                      width: 80,
                    ),
                    Text(
                      'AckWrap',
                      style: Theme.of(context).textTheme.headlineSmall,
                    ),
                    if (failed) ...[
                      Text(
                        vpn.error.isEmpty
                            ? strings.connectionFailed
                            : vpn.error,
                        textAlign: TextAlign.center,
                      ),
                      FilledButton(
                        onPressed: vpn.retry,
                        child: Text(_text('重试', 'Retry')),
                      ),
                    ] else ...[
                      const CircularProgressIndicator(),
                      Text(_text('正在启动本地服务…', 'Starting local service…')),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
