import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

const _windowChannel = OptionalMethodChannel('ackwrap/window');
const windowsCaptionHeight = 34.0;
const _controlsWidth = 84.0;

/// The native runner keeps its standard caption if custom chrome is unavailable.
Future<bool> enableCustomWindowsCaption() async {
  try {
    return await _windowChannel.invokeMethod<bool>('enableCustomCaption') ??
        false;
  } on PlatformException {
    return false;
  }
}

class WindowsFramedContent extends StatelessWidget {
  const WindowsFramedContent({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      Padding(
        padding: const EdgeInsets.only(top: windowsCaptionHeight),
        child: child,
      ),
      const Positioned(top: 0, left: 0, right: 0, child: _WindowTitleBar()),
    ],
  );
}

class _WindowTitleBar extends StatefulWidget {
  const _WindowTitleBar();

  @override
  State<_WindowTitleBar> createState() => _WindowTitleBarState();
}

class _WindowTitleBarState extends State<_WindowTitleBar> {
  bool _hovered = false;

  Future<void> _command(String method) async {
    try {
      await _windowChannel.invokeMethod<void>(method);
    } on PlatformException {
      if (mounted) {
        AckwrapToastHost.show(context, '窗口操作失败。', kind: AckwrapToastKind.error);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    // Keep these bounds aligned with window_chrome.cpp. The rest of this
    // strip is hit-tested by Win32, so dragging works through modal dialogs.
    return Material(
      color: Theme.of(context).scaffoldBackgroundColor,
      child: SizedBox(
        height: windowsCaptionHeight,
        width: double.infinity,
        child: Align(
          alignment: Alignment.centerRight,
          child: SizedBox(
            width: _controlsWidth,
            child: MouseRegion(
              onEnter: (_) => setState(() => _hovered = true),
              onExit: (_) => setState(() => _hovered = false),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: Row(
                  children: [
                    for (final (method, label, color, icon) in const [
                      ('close', '关闭窗口', Color(0xffff6058), Icons.close_rounded),
                      (
                        'minimize',
                        '最小化',
                        Color(0xffffbd2e),
                        Icons.remove_rounded,
                      ),
                      (
                        'toggleMaximize',
                        '最大化 / 还原',
                        Color(0xff29ca42),
                        Icons.open_in_full_rounded,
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
