import 'dart:async';

import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/material.dart';

import '../ackwrap_api.dart';
import 'desktop_session.dart';
import 'workspace_page_insets.dart';

/// Runtime and connection status shared by all workspace pages.
class WorkspaceRuntimeBar extends StatefulWidget {
  const WorkspaceRuntimeBar({
    super.key,
    required this.session,
    required this.title,
    required this.changeTheme,
    this.openNavigation,
    this.goBack,
    this.refreshLabel,
    this.onRefresh,
  });

  final DesktopSession session;
  final String title;
  final ValueChanged<Brightness> changeTheme;
  final VoidCallback? openNavigation;
  final VoidCallback? goBack;
  final String? refreshLabel;
  final VoidCallback? onRefresh;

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
    final wide = width >= workspaceWideWidth;
    final titleWidth = wide ? 132.0 : 112.0;
    final showTimes = width >= 768;
    final runtime = session.runtime;
    if (!identical(runtime, _sample)) {
      _sample = runtime;
      _clock.reset();
    }
    final times = [
      (Icons.schedule_rounded, '运行时间', _duration(runtime?.uptimeSeconds)),
      (
        Icons.memory_rounded,
        '核心运行时间',
        runtime != null && !runtime.isRunning
            ? '未运行'
            : _duration(runtime?.coreUptimeSeconds),
      ),
    ];
    final style = ackwrapButtonStyle(context, size: AckwrapButtonSize.large)
        .copyWith(
          shape: WidgetStatePropertyAll(
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          ),
          backgroundColor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.hovered)
                ? t.buttonHover
                : Colors.transparent,
          ),
          side: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.focused)
                ? BorderSide(color: t.accent)
                : BorderSide.none,
          ),
          textStyle: WidgetStatePropertyAll(theme.textTheme.bodySmall),
          padding: const WidgetStatePropertyAll(
            EdgeInsets.symmetric(horizontal: 2, vertical: 2),
          ),
        );
    Widget separated(Widget child, {bool show = true}) => !show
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
    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: wide ? 48 : 62),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: wide ? 22 : 20,
          vertical: wide ? 0 : 6,
        ),
        child: LayoutBuilder(
          builder: (context, space) {
            final info = Wrap(
              alignment: WrapAlignment.end,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: width >= 640 ? 12 : 8,
              runSpacing: 4,
              children: [
                if (showTimes)
                  for (final (index, (icon, label, value)) in times.indexed)
                    separated(
                      show: index > 0,
                      Tooltip(
                        message: label,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(minHeight: 36),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            spacing: 8,
                            children: [
                              if (wide)
                                Icon(icon, size: 12, color: t.secondary),
                              if (width >= 900)
                                Text(label, style: theme.textTheme.bodySmall),
                              Text(
                                value,
                                style: theme.textTheme.bodySmall?.copyWith(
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
                separated(
                  show: showTimes,
                  Tooltip(
                    message: t.dark ? '切换浅色界面' : '切换深色界面',
                    child: OutlinedButton.icon(
                      style: style,
                      onPressed: () => widget.changeTheme(t.brightness),
                      icon: wide
                          ? Icon(
                              t.dark
                                  ? Icons.light_mode_outlined
                                  : Icons.dark_mode_outlined,
                              size: 14,
                            )
                          : null,
                      label: Text(t.dark ? '白天' : '夜间'),
                    ),
                  ),
                ),
                if (widget.refreshLabel case final label?)
                  AckwrapIconAction(
                    label: label,
                    icon: Icons.refresh_rounded,
                    size: AckwrapButtonSize.small,
                    width: 32,
                    onPressed: widget.onRefresh,
                  )
                else
                  const SizedBox(width: 32),
                separated(
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 3,
                    ),
                    decoration: session.realtimeLive
                        ? BoxDecoration(
                            color: t.successWash,
                            borderRadius: BorderRadius.circular(99),
                            boxShadow: [
                              BoxShadow(color: t.successWash, blurRadius: 12),
                            ],
                          )
                        : null,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      spacing: 6,
                      children: [
                        DecoratedBox(
                          decoration: BoxDecoration(
                            color: session.realtimeLive
                                ? t.success
                                : t.disabled,
                            shape: BoxShape.circle,
                          ),
                          child: const SizedBox.square(dimension: 8),
                        ),
                        Text(
                          session.realtimeLive ? '已连接' : '连接中',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: session.realtimeLive
                                ? t.success
                                : t.secondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            );
            return Row(
              spacing: 8,
              children: [
                if (widget.openNavigation case final open?)
                  AckwrapIconAction(
                    label: '展开导航',
                    icon: Icons.menu_rounded,
                    size: AckwrapButtonSize.large,
                    onPressed: open,
                  ),
                SizedBox(
                  width: titleWidth,
                  child: Row(
                    spacing: 4,
                    children: [
                      if (widget.goBack case final back?)
                        AckwrapIconAction(
                          label: '返回控制面板',
                          icon: Icons.arrow_back_rounded,
                          size: AckwrapButtonSize.small,
                          variant: AckwrapButtonVariant.ghost,
                          onPressed: back,
                        ),
                      Expanded(
                        child: Transform.translate(
                          offset: Offset(0, wide ? -6 : 0),
                          child: Semantics(
                            header: true,
                            child: Text(
                              widget.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleLarge?.copyWith(
                                fontSize: wide ? 24 : 16,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                if (wide) ...[
                  const Expanded(child: _WorkspaceSky()),
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: space.maxWidth - titleWidth - 16,
                    ),
                    child: info,
                  ),
                ] else
                  Expanded(child: info),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _WorkspaceSky extends StatelessWidget {
  const _WorkspaceSky();

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 48,
    child: LayoutBuilder(
      builder: (context, space) => Stack(
        clipBehavior: Clip.none,
        children: [
          AckwrapCreamSticker(
            CreamSticker.sky,
            width: space.maxWidth,
            height: 44,
          ),
          if (space.maxWidth >= 90)
            const PositionedDirectional(
              bottom: -8,
              end: 0,
              child: AckwrapCreamSticker(CreamSticker.sleepingCat, width: 106),
            ),
        ],
      ),
    ),
  );
}
