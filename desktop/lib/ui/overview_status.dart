part of 'overview_page.dart';

class _EngineStatus extends StatelessWidget {
  const _EngineStatus({required this.session});

  final DesktopSession session;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final info = session.runtime;
    final running = info?.isRunning == true;
    final action = running ? CoreAction.stop : CoreAction.start;
    final pending = session.pendingAction;
    final checking = session.status == ConnectionStatus.checking;
    final status = switch (info?.status) {
      'running' => '运行中',
      'stopped' => '已停止',
      'no_config' => '等待配置',
      'error' => '核心异常',
      'not_installed' => '核心不可用',
      _ when checking => '连接中',
      _ => '未连接',
    };
    final detail = switch (info?.status) {
      'running' => '处理本机代理流量',
      'stopped' => '可手动启动或重载',
      'no_config' => '先选用或生成一份配置',
      'error' => '请查看日志',
      _ => '连接本机 Ackwrap 服务',
    };
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: Stack(
        fit: StackFit.expand,
        children: [
          IgnorePointer(
            child: CustomPaint(
              painter: _ControlBackdrop(
                running ? colors.primaryContainer : colors.surfaceContainer,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 13, 14, 12),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          const _Caption(Icons.monitor_heart_outlined, '核心状态'),
                          _EngineBadge(
                            label: status,
                            running: running,
                            failed: info?.status == 'error',
                          ),
                        ],
                      ),
                      const SizedBox(height: 5),
                      Text(
                        'sing-box',
                        style: theme.textTheme.headlineSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      Text(
                        detail,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                      const Spacer(),
                      if (pending != null)
                        Text(
                          '正在$pending…',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelMedium,
                        )
                      else if (running && info?.coreUptimeSeconds != null)
                        _Uptime(
                          key: ObjectKey(session.connectionIdentity),
                          snapshot: info!,
                        )
                      else
                        Text(
                          info?.platform == 'windows'
                              ? '内嵌核心 · Windows'
                              : '内嵌核心',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                Tooltip(
                  message: running ? '停止核心' : '启动核心',
                  child: FilledButton(
                    key: const ValueKey('core-power'),
                    style: FilledButton.styleFrom(
                      fixedSize: const Size.square(82),
                      padding: EdgeInsets.zero,
                      elevation: 2,
                      shape: const StarBorder(
                        points: 9,
                        innerRadiusRatio: .84,
                        pointRounding: .53,
                        valleyRounding: .44,
                      ),
                    ),
                    onPressed: session.canRunCoreAction(action)
                        ? () => session.runCoreAction(action)
                        : null,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          running
                              ? Icons.pause_rounded
                              : Icons.play_arrow_rounded,
                          size: 33,
                        ),
                        SizedBox(
                          width: 46,
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(running ? '停止' : '启动'),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (checking)
            const Positioned(
              bottom: 0,
              left: 0,
              right: 0,
              child: LinearProgressIndicator(
                minHeight: 2,
                semanticsLabel: '正在连接本机服务',
              ),
            ),
        ],
      ),
    );
  }
}

class _EngineBadge extends StatelessWidget {
  const _EngineBadge({
    required this.label,
    required this.running,
    required this.failed,
  });

  final String label;
  final bool running;
  final bool failed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final (fill, text) = failed
        ? (colors.errorContainer, colors.onErrorContainer)
        : running
        ? (colors.secondaryContainer, colors.onSecondaryContainer)
        : (colors.surfaceContainer, colors.onSurfaceVariant);
    return DecoratedBox(
      decoration: ShapeDecoration(color: fill, shape: const StadiumBorder()),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.circle, size: 7, color: text),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall?.copyWith(color: text),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Uptime extends StatefulWidget {
  const _Uptime({super.key, required this.snapshot});

  final RuntimeInfo snapshot;

  @override
  State<_Uptime> createState() => _UptimeState();
}

class _UptimeState extends State<_Uptime> {
  final _clock = Stopwatch();
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    _clock.start();
    _ticker = Timer.periodic(
      const Duration(seconds: 1),
      (_) => setState(() {}),
    );
  }

  @override
  void didUpdateWidget(covariant _Uptime oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.snapshot, widget.snapshot)) _clock.reset();
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final time =
        Duration(seconds: widget.snapshot.coreUptimeSeconds!) + _clock.elapsed;
    String pad(int number) => number.toString().padLeft(2, '0');
    final display =
        '${pad(time.inHours)}:${pad(time.inMinutes % 60)}:${pad(time.inSeconds % 60)}';
    final theme = Theme.of(context);
    return Text(
      '运行时长  $display',
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: theme.textTheme.labelMedium?.copyWith(
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );
  }
}

class _ControlBackdrop extends CustomPainter {
  const _ControlBackdrop(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final (w, h) = (size.width, size.height);
    final x = w - math.min(145, w * .34);
    final path = Path()
      ..moveTo(x, 0)
      ..cubicTo(x + 14, h * .22, x - 22, h * .24, x - 10, h * .43)
      ..cubicTo(x + 12, h * .60, x - 15, h * .68, x + 9, h * .83)
      ..quadraticBezierTo(x + 25, h * .92, x + 45, h)
      ..lineTo(w, h)
      ..lineTo(w, 0)
      ..close();
    canvas.drawPath(path, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_ControlBackdrop oldDelegate) =>
      color != oldDelegate.color;
}
