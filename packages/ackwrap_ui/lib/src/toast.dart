import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'tokens.dart';

enum AckwrapToastKind { success, error, info }

/// Top-center, non-interactive feedback. Put it above the navigator so alerts
/// from any page are placed consistently without resizing page content.
class AckwrapToastHost extends StatefulWidget {
  const AckwrapToastHost({
    super.key,
    required this.child,
    this.topOffset = 80,
    this.labelForKind,
  });

  final Widget child;
  final double topOffset;
  final String Function(AckwrapToastKind kind)? labelForKind;

  /// Shows a toast in the nearest host, if the app has installed one.
  static void show(
    BuildContext context,
    String message, {
    AckwrapToastKind kind = AckwrapToastKind.info,
  }) => context.findAncestorStateOfType<AckwrapToastHostState>()?.show(
    message,
    kind: kind,
  );

  @override
  State<AckwrapToastHost> createState() => AckwrapToastHostState();
}

class AckwrapToastHostState extends State<AckwrapToastHost> {
  static const _transition = Duration(milliseconds: 180);
  final _entries = <_ToastEntry>[];
  final _timers = <_ToastEntry, Timer>{};

  void show(String message, {AckwrapToastKind kind = AckwrapToastKind.info}) {
    if (message.trim().isEmpty) return;
    final entry = _ToastEntry(message, kind);
    final lifetime = Duration(seconds: kind == AckwrapToastKind.error ? 5 : 3);
    setState(() {
      if (_entries.length == 3) _remove(_entries.first);
      _entries.add(entry);
      _timers[entry] = Timer(lifetime, () => _expire(entry));
    });
  }

  void clear() {
    if (_entries.isNotEmpty) setState(_cancel);
  }

  void _expire(_ToastEntry entry) {
    if (!mounted) return;
    setState(() {
      if (MediaQuery.disableAnimationsOf(context)) {
        _remove(entry);
      } else {
        entry.leaving = true;
        _timers[entry] = Timer(_transition, () {
          if (mounted) setState(() => _remove(entry));
        });
      }
    });
  }

  void _remove(_ToastEntry entry) {
    _timers.remove(entry)?.cancel();
    _entries.remove(entry);
  }

  void _cancel() {
    for (final timer in _timers.values) {
      timer.cancel();
    }
    _timers.clear();
    _entries.clear();
  }

  @override
  void dispose() {
    _cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final safe = MediaQuery.paddingOf(context);
    final animate = !MediaQuery.disableAnimationsOf(context);
    return Stack(
      fit: StackFit.expand,
      children: [
        widget.child,
        if (_entries.isNotEmpty)
          Positioned(
            top: widget.topOffset + safe.top,
            left: 16 + safe.left,
            right: 16 + safe.right,
            child: IgnorePointer(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final width = math.min(constraints.maxWidth, 544.0);
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 12,
                    children: [
                      for (final entry in _entries)
                        TweenAnimationBuilder<double>(
                          key: ObjectKey(entry),
                          tween: Tween(
                            begin: animate ? 0 : 1,
                            end: entry.leaving ? 0 : 1,
                          ),
                          duration: animate ? _transition : Duration.zero,
                          curve: Curves.easeOut,
                          builder: (context, progress, card) => Opacity(
                            opacity: progress,
                            child: Transform.translate(
                              offset: Offset(0, -8 * (1 - progress)),
                              child: card,
                            ),
                          ),
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              minWidth: math.min(width, 320.0),
                              maxWidth: width,
                            ),
                            child: IntrinsicWidth(
                              child: _ToastCard(
                                entry,
                                widget.labelForKind?.call(entry.kind),
                              ),
                            ),
                          ),
                        ),
                    ],
                  );
                },
              ),
            ),
          ),
      ],
    );
  }
}

class _ToastEntry {
  _ToastEntry(this.message, this.kind);

  final String message;
  final AckwrapToastKind kind;
  bool leaving = false;
}

class _ToastCard extends StatelessWidget {
  const _ToastCard(this.entry, this.label);

  final _ToastEntry entry;
  final String? label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final t = AckwrapTokens.of(context);
    final (
      icon,
      from,
      to,
      ink,
      border,
      glow,
      iconShadow,
    ) = switch (entry.kind) {
      AckwrapToastKind.success => (
        Icons.check_rounded,
        const Color(0xff22c55e),
        const Color(0xff06b6d4),
        t.dark ? const Color(0xff6ee7b7) : const Color(0xff047857),
        t.dark ? const Color(0x4d34d399) : const Color(0x4710b981),
        const Color(0x6122c55e),
        const Color(0x3d06b6d4),
      ),
      AckwrapToastKind.error => (
        Icons.warning_amber_rounded,
        const Color(0xfffb7185),
        const Color(0xfff97316),
        t.dark ? const Color(0xfffda4af) : const Color(0xffbe123c),
        t.dark ? const Color(0x57fb7185) : const Color(0x47f43f5e),
        const Color(0x6bf43f5e),
        const Color(0x40f97316),
      ),
      AckwrapToastKind.info => (
        Icons.info_outline,
        t.dark ? const Color(0xffc87938) : const Color(0xff38bdf8),
        t.dark ? const Color(0xffac6029) : const Color(0xff8b5cf6),
        t.dark ? t.accent : const Color(0xff4f46e5),
        t.dark ? t.accentBorder : const Color(0x476366f1),
        t.dark ? t.accentWash : const Color(0x6b6366f1),
        const Color(0x3d38bdf8),
      ),
    };
    const corners = BorderRadius.all(Radius.circular(16));
    final shadow = t.dark ? Colors.black : const Color(0xff231d30);
    return Semantics(
      container: true,
      liveRegion: true,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: t.elevated,
          borderRadius: corners,
          boxShadow: [
            BoxShadow(
              color: shadow.withValues(alpha: t.dark ? .40 : .18),
              blurRadius: t.dark ? 64 : 80,
              offset: const Offset(0, 24),
            ),
            BoxShadow(
              color: shadow.withValues(alpha: t.dark ? .18 : .06),
              blurRadius: 20,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(
            border: Border.all(color: border),
            borderRadius: corners,
          ),
          child: ClipRRect(
            borderRadius: corners,
            child: Stack(
              children: [
                Positioned(
                  top: -60,
                  right: -36,
                  width: 132,
                  height: 132,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: RadialGradient(
                        // End the radial fade before it hits a straight edge.
                        radius: .5,
                        colors: [
                          glow.withValues(alpha: glow.a * (t.dark ? .15 : .5)),
                          glow.withValues(alpha: 0),
                        ],
                      ),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 17,
                    vertical: 15,
                  ),
                  child: Row(
                    spacing: 14,
                    children: [
                      Container(
                        width: 40,
                        height: 40,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: [from, to],
                          ),
                          shape: BoxShape.circle,
                          boxShadow: t.dark
                              ? null
                              : [
                                  BoxShadow(
                                    color: iconShadow,
                                    blurRadius: 20,
                                    offset: const Offset(0, 7),
                                  ),
                                ],
                        ),
                        child: Icon(icon, size: 19, color: Colors.white),
                      ),
                      Expanded(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          spacing: 2,
                          children: [
                            if (label case final title?)
                              Text(
                                title,
                                style: theme.textTheme.titleSmall?.copyWith(
                                  color: ink,
                                  fontSize: 13,
                                  height: 18 / 13,
                                  fontWeight: FontWeight.w600,
                                  letterSpacing: 0,
                                  decoration: TextDecoration.none,
                                ),
                              ),
                            Text(
                              entry.message,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: t.text,
                                fontSize: 14,
                                height: 1.5,
                                fontWeight: FontWeight.w400,
                                decoration: TextDecoration.none,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
