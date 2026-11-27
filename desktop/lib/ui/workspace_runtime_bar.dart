import 'dart:async';

import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/material.dart';

import '../ackwrap_api.dart';
import 'desktop_session.dart';

/// Runtime and connection status shared by all workspace pages.
class WorkspaceRuntimeBar extends StatefulWidget {
  const WorkspaceRuntimeBar({
    super.key,
    required this.session,
    required this.changeTheme,
    this.openNavigation,
    this.refreshOverview,
  });

  final DesktopSession session;
  final ValueChanged<Brightness> changeTheme;
  final VoidCallback? openNavigation;
  final VoidCallback? refreshOverview;

  @override
  State<WorkspaceRuntimeBar> createState() => _WorkspaceRuntimeBarState();
}

class _WorkspaceRuntimeBarState extends State<WorkspaceRuntimeBar> {
  final _clock = Stopwatch()..start();
  RuntimeInfo? _sample;
  late final Timer _ticker;

  @override
  void initState() {
    super.initState();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_sample?.uptimeSeconds != null ||
          _sample?.coreUptimeSeconds != null) {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _ticker.cancel();
    super.dispose();
  }

  String _duration(int? base) {
    if (base == null) return '--:--:--';
    final time = Duration(seconds: base + _clock.elapsed.inSeconds);
    String pad(int value) => '$value'.padLeft(2, '0');
    final clock =
        '${pad(time.inHours % 24)}:${pad(time.inMinutes % 60)}:${pad(time.inSeconds % 60)}';
    return time.inDays == 0 ? clock : '${time.inDays}天 $clock';
  }

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final theme = Theme.of(context);
    final width = MediaQuery.sizeOf(context).width;
    final session = widget.session;
    final runtime = session.runtime;
    if (!identical(runtime, _sample)) {
      _sample = runtime;
      _clock.reset();
    }
    final times = [
      (
        Icons.schedule_rounded,
        '运行时间',
        _duration(runtime?.uptimeSeconds),
        width >= 768,
      ),
      (
        Icons.memory_rounded,
        '核心运行时间',
        runtime != null && !runtime.isRunning
            ? '未运行'
            : _duration(runtime?.coreUptimeSeconds),
        width >= 1024,
      ),
    ];
    final fill = t.dark
        ? Color.alphaBlend(t.card.withValues(alpha: .65), t.base)
        : Colors.transparent;
    final shape = StadiumBorder(
      side: BorderSide(color: t.dark ? t.border : Colors.transparent),
    );
    final style = ackwrapButtonStyle(context, size: AckwrapButtonSize.large)
        .copyWith(
          shape: WidgetStatePropertyAll(
            t.dark
                ? shape
                : RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(t.radiusButton),
                  ),
          ),
          backgroundColor: WidgetStateProperty.resolveWith(
            (states) =>
                states.contains(WidgetState.hovered) ? t.buttonHover : fill,
          ),
          side: t.dark
              ? null
              : WidgetStateProperty.resolveWith(
                  (states) => states.contains(WidgetState.focused)
                      ? BorderSide(color: t.accent)
                      : BorderSide.none,
                ),
          textStyle: WidgetStatePropertyAll(theme.textTheme.bodySmall),
          padding: WidgetStatePropertyAll(
            EdgeInsets.symmetric(horizontal: t.dark ? 12 : 2, vertical: 2),
          ),
        );
    Widget separated(Widget child, {bool show = true}) => t.dark || !show
        ? child
        : Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 8,
            children: [
              SizedBox(
                width: 1,
                height: 12,
                child: ColoredBox(color: t.sidebarDivider),
              ),
              child,
            ],
          );
    final bar = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 62),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 6),
        child: Row(
          spacing: 8,
          children: [
            if (widget.openNavigation case final open?)
              AckwrapIconAction(
                label: '展开导航',
                icon: Icons.menu_rounded,
                size: AckwrapButtonSize.large,
                onPressed: open,
              ),
            if (!t.dark && session.page == DesktopPage.overview)
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: width >= 1024 ? 252 : 112,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 8,
                  children: [
                    Flexible(
                      child: Semantics(
                        header: true,
                        child: Text(
                          '控制面板',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleLarge?.copyWith(
                            fontSize: width >= 1024 ? 20 : 16,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                    if (width >= 1024)
                      const AckwrapCreamSticker(
                        CreamSticker.sleepingCat,
                        width: 128,
                      ),
                  ],
                ),
              ),
            Expanded(
              child: Wrap(
                alignment: WrapAlignment.end,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: width >= 640 ? 12 : 8,
                runSpacing: 4,
                children: [
                  if (width >= 640)
                    for (final (index, (icon, label, value, showLabel))
                        in times.indexed)
                      separated(
                        show: index > 0,
                        Tooltip(
                          message: label,
                          child: DecoratedBox(
                            decoration: ShapeDecoration(
                              color: fill,
                              shape: shape,
                            ),
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(minHeight: 36),
                              child: Padding(
                                padding: EdgeInsets.symmetric(
                                  horizontal: t.dark ? 12 : 0,
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  spacing: 8,
                                  children: [
                                    if (t.dark)
                                      Icon(icon, size: 15, color: t.secondary),
                                    if (showLabel || !t.dark)
                                      Text(
                                        label,
                                        style: theme.textTheme.bodySmall,
                                      ),
                                    Text(
                                      value,
                                      style: theme.textTheme.bodySmall
                                          ?.copyWith(
                                            fontFamily: 'monospace',
                                            fontFeatures: const [
                                              FontFeature.tabularFigures(),
                                            ],
                                          ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  separated(
                    show: width >= 640,
                    Tooltip(
                      message: t.dark ? '切换浅色界面' : '切换深色界面',
                      child: OutlinedButton.icon(
                        style: style,
                        onPressed: () => widget.changeTheme(t.brightness),
                        icon: t.dark
                            ? const Icon(Icons.light_mode_outlined, size: 15)
                            : null,
                        label: Text(t.dark ? '白天' : '夜间'),
                      ),
                    ),
                  ),
                  if (session.page == DesktopPage.overview)
                    AckwrapIconAction(
                      label: '刷新控制面板',
                      icon: Icons.refresh_rounded,
                      size: AckwrapButtonSize.small,
                      onPressed: widget.refreshOverview,
                    ),
                  separated(
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      spacing: 8,
                      children: [
                        DecoratedBox(
                          decoration: BoxDecoration(
                            color: session.realtimeLive
                                ? t.success
                                : (t.dark ? t.tertiary : t.disabled),
                            shape: BoxShape.circle,
                          ),
                          child: const SizedBox.square(dimension: 8),
                        ),
                        Text(
                          session.realtimeLive ? '已连接' : '连接中',
                          style: t.dark
                              ? null
                              : theme.textTheme.bodySmall?.copyWith(
                                  color: session.realtimeLive
                                      ? t.success
                                      : t.secondary,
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
    );
    return t.dark
        ? bar
        : DecoratedBox(
            decoration: BoxDecoration(
              color: t.sidebar,
              border: Border(bottom: BorderSide(color: t.sidebarDivider)),
            ),
            child: bar,
          );
  }
}
