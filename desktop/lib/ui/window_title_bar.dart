import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/desktop_language.dart';

const ackwrapWindowChannel = OptionalMethodChannel('ackwrap/window');
const windowsCaptionHeight = 34.0;
const _controlsWidth = 84.0;

Future<void> syncDesktopTrayLanguage([
  Map<String, String> ai = const {},
]) async {
  try {
    await ackwrapWindowChannel.invokeMethod<void>('setDesktopLanguage', {
      'locale': desktopLocale.toLanguageTag(),
      'open': strings.trayOpen,
      'stop': strings.stopCore,
      'quit': strings.trayQuit,
      ...ai,
    });
  } on PlatformException {
    // Flutter's window language is available without the native runner.
  }
}

/// The native runner keeps its standard caption if custom chrome is unavailable.
Future<bool> enableCustomWindowsCaption() async {
  try {
    return await ackwrapWindowChannel.invokeMethod<bool>(
          'enableCustomCaption',
        ) ??
        false;
  } on PlatformException {
    return false;
  }
}

class WindowsFramedContent extends StatelessWidget {
  const WindowsFramedContent({super.key, required this.child, this.title});

  final Widget child;
  final String? title;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final glass = t.glass && !MediaQuery.highContrastOf(context);
    return CustomPaint(
      // One continuous backdrop, including the native drag region.
      painter: glass ? AckwrapTide(t.dark) : null,
      child: Stack(
        fit: StackFit.expand,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: windowsCaptionHeight),
            child: child,
          ),
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: _WindowTitleBar(title: title, glass: glass),
          ),
        ],
      ),
    );
  }
}

class _WindowTitleBar extends StatefulWidget {
  const _WindowTitleBar({this.title, required this.glass});

  final String? title;
  final bool glass;

  @override
  State<_WindowTitleBar> createState() => _WindowTitleBarState();
}

class _WindowTitleBarState extends State<_WindowTitleBar> {
  bool _hovered = false;

  Future<void> _command(String method) async {
    try {
      await ackwrapWindowChannel.invokeMethod<void>(method);
    } on PlatformException {
      if (mounted) {
        AckwrapToastHost.show(
          context,
          strings.windowFailed,
          kind: AckwrapToastKind.error,
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    // Keep these bounds aligned with window_chrome.cpp. The rest of this
    // strip is hit-tested by Win32, so dragging works through modal dialogs.
    final theme = Theme.of(context);
    return Material(
      type: widget.glass ? MaterialType.transparency : MaterialType.canvas,
      color: widget.glass ? null : theme.scaffoldBackgroundColor,
      child: Container(
        height: windowsCaptionHeight,
        width: double.infinity,
        decoration: widget.glass
            ? BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    theme.brightness == Brightness.dark
                        ? const Color(0x14ffffff)
                        : const Color(0x26ffffff),
                    const Color(0x00ffffff),
                  ],
                ),
              )
            : null,
        child: Row(
          children: [
            Expanded(
              child: widget.title == null
                  ? const SizedBox.shrink()
                  : Padding(
                      padding: const EdgeInsets.only(left: 13, right: 8),
                      child: Text(
                        widget.title!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                    ),
            ),
            SizedBox(
              width: _controlsWidth,
              child: MouseRegion(
                onEnter: (_) => setState(() => _hovered = true),
                onExit: (_) => setState(() => _hovered = false),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: Row(
                    children: [
                      for (final (method, label, color, icon) in [
                        (
                          'minimize',
                          strings.minimize,
                          Color(0xffffbd2e),
                          Icons.remove_rounded,
                        ),
                        (
                          'toggleMaximize',
                          strings.maximizeRestore,
                          Color(0xff29ca42),
                          Icons.open_in_full_rounded,
                        ),
                        (
                          'close',
                          strings.closeWindow,
                          Color(0xffff6058),
                          Icons.close_rounded,
                        ),
                      ])
                        _WindowButton(
                          label: label,
                          color: color,
                          icon: icon,
                          showGlyph: _hovered,
                          onPressed: () => _command(method),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _WindowButton extends StatelessWidget {
  const _WindowButton({
    required this.label,
    required this.color,
    required this.icon,
    required this.showGlyph,
    required this.onPressed,
  });

  final String label;
  final Color color;
  final IconData icon;
  final bool showGlyph;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    label: label,
    child: IconButton(
      onPressed: onPressed,
      style: IconButton.styleFrom(
        fixedSize: const Size(24, 28),
        minimumSize: const Size(24, 28),
        maximumSize: const Size(24, 28),
        padding: EdgeInsets.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        visualDensity: VisualDensity.standard,
      ),
      icon: DecoratedBox(
        decoration: BoxDecoration(
          color: color,
          shape: BoxShape.circle,
          border: Border.all(color: const Color(0x20000000)),
        ),
        child: SizedBox.square(
          dimension: 13,
          child: showGlyph
              ? Icon(icon, size: 9, color: const Color(0xbf28170f))
              : null,
        ),
      ),
    ),
  );
}
