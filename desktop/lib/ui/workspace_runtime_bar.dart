import 'dart:async';
import 'dart:math' as math;

import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../ackwrap_api.dart';
import 'desktop_motion.dart';
import 'desktop_refresh_action.dart';
import 'desktop_session.dart';
import 'workspace_page_insets.dart';
import '../l10n/desktop_language.dart';

part 'workspace_runtime_art.dart';

/// Runtime and connection status shared by all workspace pages.
class WorkspaceRuntimeBar extends StatefulWidget {
  const WorkspaceRuntimeBar({
    super.key,
    required this.session,
    required this.title,
    required this.changeTheme,
    this.horizontalInset,
    required this.appearance,
    this.openNavigation,
    this.goBack,
    this.refreshLabel,
    this.onRefresh,
  });

  final DesktopSession session;
  final String title;
  final AckwrapAppearance appearance;
  final double? horizontalInset;
  final ValueChanged<AckwrapAppearance> changeTheme;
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
      if (DesktopMotion.isForeground(WidgetsBinding.instance.lifecycleState) &&
          (_sample?.uptimeSeconds != null ||
              _sample?.coreUptimeSeconds != null)) {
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
    return time.inDays == 0
        ? clock
        : strings.days2(time.inDays.toString(), clock.toString());
  }

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final theme = Theme.of(context);
    final width = MediaQuery.sizeOf(context).width;
    final session = widget.session;
    final vpn = SystemVpnScope.maybeOf(context);
    final wide = width >= workspaceWideWidth;
    final titleStyle = theme.textTheme.titleLarge?.copyWith(
      fontSize: wide ? 24 : (vpn != null ? 15 : 16),
      fontWeight: FontWeight.w800,
    );
    final showTimes = width >= 768;
    final runtime = session.runtime;
    if (!identical(runtime, _sample)) {
      _sample = runtime;
      _clock.reset();
    }
    final times = [
      (
        Icons.schedule_rounded,
        strings.runTime,
        _duration(runtime?.uptimeSeconds),
      ),
      (
        Icons.memory_rounded,
        strings.coreRunTime,
        runtime != null && !runtime.isRunning
            ? strings.notRunning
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
    final bar = ConstrainedBox(
      constraints: BoxConstraints(
        minHeight: wide ? 48 : (vpn != null ? 48 : 62),
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal:
              widget.horizontalInset ??
              (t.glass
                  ? (wide ? 16 : 8)
                  : wide
                  ? 22
                  : (vpn != null && width < 640 ? 10 : 20)),
          vertical: wide ? 0 : (vpn != null ? 4 : 6),
        ),
        child: LayoutBuilder(
          builder: (context, space) {
            final hasBack = widget.goBack != null;
            final measuredTitle = TextPainter.computeWidth(
              text: TextSpan(
                text: widget.title,
                style: DefaultTextStyle.of(context).style.merge(titleStyle),
              ),
              textDirection: Directionality.of(context),
              textScaler: MediaQuery.textScalerOf(context),
            ).ceilToDouble();
            final titleWidth = math.min(
              space.maxWidth * .45,
              math.max(
                wide ? 132.0 : 112.0,
                measuredTitle + (hasBack ? 36 : 0),
              ),
            );
            final menuButtonSize = vpn != null
                ? AckwrapButtonSize.regular
                : AckwrapButtonSize.large;
            final menuWidth = widget.openNavigation == null
                ? 0.0
                : t.controlHeight(menuButtonSize.height) + 8;
            final availableAfterMenu = math.max(
              0.0,
              space.maxWidth - menuWidth - 8,
            );
            final infoMaxWidth = math.max(
              0.0,
              availableAfterMenu - math.min(56.0, availableAfterMenu * .25),
            );
            final titleRow = Row(
              spacing: 4,
              children: [
                if (widget.goBack case final back?)
                  AckwrapIconAction(
                    label: strings.backToDashboard,
                    icon: Icons.arrow_back_rounded,
                    size: AckwrapButtonSize.small,
                    width: 32,
                    variant: AckwrapButtonVariant.ghost,
                    onPressed: back,
                  ),
                Expanded(
                  child: Padding(
                    padding: EdgeInsets.only(bottom: wide && !t.glass ? 12 : 0),
                    child: Semantics(
                      header: true,
                      child: Text(
                        widget.title,
                        maxLines: vpn == null ? null : 1,
                        overflow: vpn == null ? null : TextOverflow.ellipsis,
                        style: titleStyle,
                      ),
                    ),
                  ),
                ),
              ],
            );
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
                  _AppearanceMenu(
                    choice: widget.appearance,
                    onChanged: widget.changeTheme,
                    compact: !wide,
                    style: style,
                  ),
                ),
                if (widget.refreshLabel case final label?)
                  DesktopRefreshAction(
                    label: label,
                    busy: session.refreshing,
                    variant: AckwrapButtonVariant.secondary,
                    width: vpn != null ? 30 : 32,
                    onPressed: widget.onRefresh,
                  )
                else if (vpn == null)
                  const SizedBox(width: 32),
                if (vpn != null)
                  _WorkspaceVpnToggle(
                    vpn: vpn,
                    session: session,
                    maxWidth: math.max(96, space.maxWidth * .38),
                  )
                else
                  separated(_WorkspaceConnection(session: session)),
              ],
            );
            return Row(
              spacing: 8,
              children: [
                if (widget.openNavigation case final open?)
                  AckwrapIconAction(
                    label: strings.expandNavigation,
                    icon: Icons.menu_rounded,
                    size: menuButtonSize,
                    onPressed: open,
                  ),
                if (!wide && vpn != null) ...[
                  Expanded(child: titleRow),
                  ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: infoMaxWidth),
                    child: info,
                  ),
                ] else ...[
                  SizedBox(width: titleWidth, child: titleRow),
                  if (wide) ...[
                    Expanded(
                      child: t.glass
                          ? const SizedBox(height: 54)
                          : _WorkspaceSky(
                              coreRunning: runtime?.isRunning == true,
                              coreStopped: session.coreStopped,
                            ),
                    ),
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: space.maxWidth - titleWidth - 16,
                      ),
                      child: info,
                    ),
                  ] else
                    Expanded(child: info),
                ],
              ],
            );
          },
        ),
      ),
    );
    return AckwrapGlass(
      margin: EdgeInsets.fromLTRB(
        wide ? 22 : 10,
        wide ? 10 : 6,
        wide ? 22 : 10,
        wide ? 8 : 2,
      ),
      child: bar,
    );
  }
}

class _AppearanceMenu extends StatelessWidget {
  const _AppearanceMenu({
    required this.choice,
    required this.onChanged,
    required this.compact,
    required this.style,
  });
  final AckwrapAppearance choice;
  final ValueChanged<AckwrapAppearance> onChanged;
  final bool compact;
  final ButtonStyle style;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final options = {
      if (!t.mobile || choice == AckwrapAppearance.system)
        AckwrapAppearance.system: (
          Icons.brightness_auto_outlined,
          strings.languageSystem,
        ),
      AckwrapAppearance.dark: (Icons.dark_mode_outlined, strings.night),
      AckwrapAppearance.light: (Icons.light_mode_outlined, strings.day),
      AckwrapAppearance.glass: (Icons.water_drop_outlined, strings.liquidGlass),
    };
    final current = options[choice]!;
    return MenuAnchor(
      consumeOutsideTap: true,
      style: MenuStyle(
        backgroundColor: WidgetStatePropertyAll(t.elevated),
        surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
        padding: const WidgetStatePropertyAll(EdgeInsets.all(4)),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
      ),
      menuChildren: [
        for (final item in options.entries)
          Semantics(
            selected: choice == item.key,
            child: MenuItemButton(
              key: ValueKey('theme-${item.key.name}'),
              style: ButtonStyle(
                minimumSize: WidgetStatePropertyAll(
                  Size(0, t.mobile ? 44 : 32),
                ),
                foregroundColor: WidgetStatePropertyAll(
                  choice == item.key ? t.accent : t.text,
                ),
                textStyle: WidgetStatePropertyAll(
                  Theme.of(context).textTheme.bodySmall,
                ),
                padding: const WidgetStatePropertyAll(
                  EdgeInsets.symmetric(horizontal: 10),
                ),
              ),
              onPressed: () => onChanged(item.key),
              leadingIcon: Icon(item.value.$1, size: 15),
              trailingIcon: choice == item.key
                  ? const Icon(Icons.check, size: 14)
                  : null,
              child: Text(item.value.$2),
            ),
          ),
      ],
      builder: (context, menu, _) => Tooltip(
        message: strings.themePicker,
        child: Semantics(
          expanded: menu.isOpen,
          label: compact ? current.$2 : null,
          child: OutlinedButton(
            key: const ValueKey('theme-picker'),
            style: style.copyWith(
              minimumSize: WidgetStatePropertyAll(Size(30, t.mobile ? 36 : 32)),
            ),
            onPressed: () => menu.isOpen ? menu.close() : menu.open(),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 4,
              children: [
                Icon(current.$1, size: 15),
                if (!compact) ...[
                  Text(current.$2),
                  Icon(
                    menu.isOpen ? Icons.expand_less : Icons.expand_more,
                    size: 13,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _WorkspaceVpnToggle extends StatelessWidget {
  const _WorkspaceVpnToggle({
    required this.vpn,
    required this.session,
    required this.maxWidth,
  });

  final SystemVpnScope vpn;
  final DesktopSession session;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final color = vpn.connected ? t.success : t.accent;
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth),
      child: OutlinedButton(
        key: const Key('vpn-toggle'),
        style: ackwrapButtonStyle(context).copyWith(
          shape: const WidgetStatePropertyAll(StadiumBorder()),
          minimumSize: const WidgetStatePropertyAll(Size(0, 30)),
          padding: const WidgetStatePropertyAll(
            EdgeInsets.symmetric(horizontal: 10),
          ),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          backgroundColor: WidgetStatePropertyAll(color.withValues(alpha: .12)),
          side: WidgetStateProperty.resolveWith(
            (states) => BorderSide(
              color: states.contains(WidgetState.focused)
                  ? color
                  : color.withValues(alpha: .55),
              width: states.contains(WidgetState.focused) ? 1.5 : 1,
            ),
          ),
          foregroundColor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.disabled) && !vpn.pending
                ? color.withValues(alpha: .5)
                : color,
          ),
        ),
        onPressed: session.pendingAction != null ? null : vpn.toggle,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 6,
          children: [
            if (vpn.pending)
              SizedBox.square(
                dimension: 13,
                child: CircularProgressIndicator(
                  strokeWidth: 1.6,
                  color: color,
                ),
              )
            else
              const Icon(Icons.power_settings_new_rounded, size: 14),
            Flexible(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(vpn.label, maxLines: 1),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _WorkspaceConnection extends StatelessWidget {
  const _WorkspaceConnection({required this.session});

  final DesktopSession session;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final live = session.realtimeLive;
    final offline = session.status == ConnectionStatus.offline;
    final (label, ink, fill) = live
        ? (strings.connected, t.success, t.successWash)
        : offline
        ? (strings.notConnected, t.secondary, Colors.transparent)
        : (strings.connecting2, t.warning, t.amberSoft);
    return DesktopMotionCue(
      trigger: (live, offline),
      duration: DesktopMotion.quick,
      builder: DesktopMotion.fade,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
        decoration: BoxDecoration(
          color: fill,
          borderRadius: BorderRadius.circular(99),
          boxShadow: live
              ? [BoxShadow(color: t.successWash, blurRadius: 10)]
              : null,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 6,
          children: [
            DecoratedBox(
              key: const ValueKey('workspace-connection-dot'),
              decoration: BoxDecoration(
                color: offline ? t.disabled : ink,
                shape: BoxShape.circle,
              ),
              child: const SizedBox.square(dimension: 8),
            ),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodySmall
                    ?.copyWith(color: ink),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
