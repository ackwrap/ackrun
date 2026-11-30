part of 'overview_page.dart';

class _UsageMeter extends StatefulWidget {
  const _UsageMeter({required this.bytes, required this.quota});

  final int? bytes, quota;

  @override
  State<_UsageMeter> createState() => _UsageMeterState();
}

class _UsageMeterState extends State<_UsageMeter> {
  static const _squirrelWidth = 28.0;
  int _hops = 0;

  @override
  Widget build(BuildContext context) {
    final bytes = widget.bytes;
    final quota = widget.quota;
    final ratio = bytes != null && quota != null && quota > 0
        ? (bytes / quota).clamp(0.0, 1.0).toDouble()
        : null;
    final enabled = DesktopMotion.enabledOf(context);
    final tokens = AckwrapTokens.of(context);
    final direction = Directionality.of(context);
    final fromStart = direction == TextDirection.ltr ? 1.0 : -1.0;
    final radius = BorderRadius.circular(99);
    return Semantics(
      label: strings.localTrafficComparedWithQuota,
      value: ratio == null ? null : '${(ratio * 100).round()}%',
      child: Tooltip(
        message: bytes == null
            ? ''
            : '${strings.fieldValue(strings.monthlyTrafficUsed, '$bytes B')}\n'
                  '${strings.fieldValue(strings.subscriptionTotal, quota == null ? '—' : '$quota B')}',
        child: MouseRegion(
          onEnter: ratio != null && enabled
              ? (_) => setState(() => _hops++)
              : null,
          child: LayoutBuilder(
            builder: (context, track) => TweenAnimationBuilder<double>(
              duration: enabled ? DesktopMotion.transition : Duration.zero,
              curve: DesktopMotion.rebound,
              tween: Tween(end: ratio ?? 0),
              builder: (_, value, squirrel) {
                final progress = enabled
                    ? value.clamp(0.0, 1.0).toDouble()
                    : ratio ?? 0;
                final position =
                    (track.maxWidth * progress - _squirrelWidth / 2)
                        .clamp(
                          0.0,
                          math.max(0.0, track.maxWidth - _squirrelWidth),
                        )
                        .toDouble();
                return SizedBox(
                  height: ratio == null ? 6 : 32,
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        height: 6,
                        child: ClipRRect(
                          borderRadius: radius,
                          child: ColoredBox(
                            color: tokens.inset,
                            child: Transform.scale(
                              alignment: AlignmentDirectional.centerStart
                                  .resolve(direction),
                              scaleX: progress,
                              scaleY: 1,
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  gradient: LinearGradient(
                                    begin: AlignmentDirectional.centerStart,
                                    end: AlignmentDirectional.centerEnd,
                                    colors: [
                                      tokens.amber,
                                      tokens.dark
                                          ? tokens.warning
                                          : const Color(0xfff0ba51),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      if (ratio != null && track.maxWidth >= _squirrelWidth)
                        PositionedDirectional(
                          start: 0,
                          bottom: 4,
                          child: Transform.translate(
                            key: const ValueKey('dashboard-usage-squirrel'),
                            offset: Offset(position * fromStart, 0),
                            child: squirrel,
                          ),
                        ),
                    ],
                  ),
                );
              },
              child: DesktopMotionCue(
                trigger: _hops == 0 ? null : _hops,
                duration: DesktopMotion.quick,
                builder: (_, phase, child) => Transform.translate(
                  offset: Offset(0, -4 * math.sin(math.pi * phase)),
                  child: child,
                ),
                child: const AckwrapCreamSticker(
                  CreamSticker.squirrel,
                  width: _squirrelWidth,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
