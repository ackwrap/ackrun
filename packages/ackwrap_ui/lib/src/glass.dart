part of 'theme.dart';

/// Keep the backdrop filter bounded by the navigation surface, not the window.
class AckwrapGlass extends StatelessWidget {
  const AckwrapGlass({
    super.key,
    required this.child,
    this.margin = EdgeInsets.zero,
    this.radius = 26,
    this.fallback,
    this.card = false,
  });

  final Widget child;
  final EdgeInsets margin;
  final double radius;
  final Color? fallback;
  final bool card;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    if (!t.glass) {
      return fallback == null ? child : Material(color: fallback, child: child);
    }
    final solid = MediaQuery.highContrastOf(context);
    final corners = BorderRadius.circular(radius);
    final rim = Colors.white.withValues(
      alpha: t.dark ? (card ? .26 : .38) : .80,
    );
    final tint = t.dark
        ? (card ? const Color(0x299aaecf) : const Color(0x368fa4c7))
        : (card ? t.card : t.sidebar).withValues(alpha: card ? .18 : .32);
    return Padding(
      padding: margin,
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: corners,
          boxShadow: t.cardShadows,
        ),
        child: ClipRRect(
          borderRadius: corners,
          child: BackdropFilter(
            enabled: !solid,
            filter: ui.ImageFilter.blur(sigmaX: 12, sigmaY: 12),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: solid ? t.elevated : null,
                borderRadius: corners,
                gradient: solid
                    ? null
                    : LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Color.alphaBlend(
                            Colors.white.withValues(alpha: t.dark ? .045 : .15),
                            tint,
                          ),
                          tint,
                          tint,
                          Color.alphaBlend(
                            Colors.white.withValues(alpha: t.dark ? .035 : .12),
                            tint,
                          ),
                        ],
                        stops: const [0, .12, .88, 1],
                      ),
              ),
              child: CustomPaint(
                foregroundPainter: solid ? null : _GlassRim(radius, rim),
                child: Material(type: MaterialType.transparency, child: child),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Catch light on opposing corners, fading towards the sides of the lens.
class _GlassRim extends CustomPainter {
  const _GlassRim(this.radius, this.highlight);
  final double radius;
  final Color highlight;

  @override
  void paint(Canvas canvas, Size size) {
    final bounds = Offset.zero & size;
    final shape = RRect.fromRectAndRadius(bounds, Radius.circular(radius));
    final dim = highlight.withValues(alpha: highlight.a * .22);
    final glint = LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [highlight, dim, dim, highlight],
      stops: const [0, .25, .72, 1],
    ).createShader(bounds);
    canvas.drawRRect(
      shape.deflate(.5),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..shader = glint,
    );
  }

  @override
  bool shouldRepaint(_GlassRim old) =>
      radius != old.radius || highlight != old.highlight;
}

/// Limit filtering to the visible rounded surface. The highlight paints below
/// the content and never takes over a button press or scroll gesture.
class AckwrapCard extends StatelessWidget {
  const AckwrapCard({
    super.key,
    required this.child,
    this.clipBehavior,
    this.shape,
    this.padding,
  }) : _panel = false,
       gradient = null,
       shadows = null;

  /// A bordered surface with the same glass treatment as a material card.
  const AckwrapCard.panel({
    super.key,
    required this.child,
    required this.padding,
    this.gradient,
    this.shadows,
  }) : _panel = true,
       clipBehavior = null,
       shape = null;

  final Widget child;
  final Clip? clipBehavior;
  final ShapeBorder? shape;
  final EdgeInsetsGeometry? padding;
  final bool _panel;
  final Gradient? gradient;
  final List<BoxShadow>? shadows;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    if (_panel && !t.glass) {
      return Container(
        decoration: BoxDecoration(
          color: t.card,
          gradient: gradient,
          border: Border.all(color: t.cardBorder),
          borderRadius: BorderRadius.circular(t.radiusCard),
          boxShadow: shadows ?? t.cardShadows,
        ),
        padding: padding,
        child: child,
      );
    }
    final body = padding == null
        ? child
        : Padding(padding: padding!, child: child);
    if (!t.glass) {
      return Card(
        margin: EdgeInsets.zero,
        clipBehavior: clipBehavior,
        shape: shape,
        child: body,
      );
    }
    final still =
        MediaQuery.disableAnimationsOf(context) ||
        MediaQuery.reduceMotionOf(context) ||
        MediaQuery.highContrastOf(context);
    return AckwrapGlass(
      radius: t.radiusCard,
      card: true,
      child: InputDecorationTheme(
        data: InputDecorationTheme.of(context)
            .copyWith(fillColor: t.panelInset(context, strong: true)),
        child: still ? body : _CardLight(dark: t.dark, child: body),
      ),
    );
  }
}

/// A bordered inset. Unlike a material card this adds no margin or shadow.
class AckwrapInsetPanel extends StatelessWidget {
  const AckwrapInsetPanel({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(13),
    this.color,
    this.tone,
    this.outlined = true,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final Color? color, tone;
  final bool outlined;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: tone?.withValues(alpha: .12) ?? color ?? t.base,
        borderRadius: BorderRadius.circular(t.radiusLarge),
        border: outlined
            ? Border.all(color: tone?.withValues(alpha: .35) ?? t.border)
            : null,
      ),
      child: Padding(padding: padding, child: child),
    );
  }
}

class _CardLight extends StatefulWidget {
  const _CardLight({required this.dark, required this.child});
  final bool dark;
  final Widget child;

  @override
  State<_CardLight> createState() => _CardLightState();
}

class _CardLightState extends State<_CardLight> {
  final _position = ValueNotifier<Offset?>(null);

  @override
  void dispose() {
    _position.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MouseRegion(
    onHover: (event) => _position.value = event.localPosition,
    onExit: (_) => _position.value = null,
    child: Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (event) => _position.value = event.localPosition,
      onPointerMove: (event) => _position.value = event.localPosition,
      onPointerUp: (_) => _position.value = null,
      onPointerCancel: (_) => _position.value = null,
      child: CustomPaint(
        painter: _CardLightPainter(_position, widget.dark),
        child: widget.child,
      ),
    ),
  );
}

class _CardLightPainter extends CustomPainter {
  _CardLightPainter(this.position, this.dark) : super(repaint: position);
  final ValueNotifier<Offset?> position;
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    final point = position.value;
    if (point == null) return;
    final light = Colors.white.withValues(alpha: dark ? .12 : .48);
    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..shader = ui.Gradient.radial(point, 185, [
          light,
          light.withValues(alpha: 0),
        ]),
    );
  }

  @override
  bool shouldRepaint(_CardLightPainter old) =>
      old.dark != dark || old.position != position;
}

/// A single highlight shared by a row of equally sized destinations.
/// The tween restarts at the visible bounds if another tap interrupts it.
class AckwrapLiquidIndicator extends StatelessWidget {
  const AckwrapLiquidIndicator({
    super.key,
    required this.selected,
    required this.count,
    this.inset = EdgeInsets.zero,
    this.dragIndex,
    this.pressed = false,
    this.destinations,
  }) : assert(selected >= 0 && selected < count);

  final int selected, count;
  final EdgeInsets inset;
  final double? dragIndex;
  final bool pressed;

  /// Monochrome dock controls tinted by the part of the lens over them.
  final Widget? destinations;

  @override
  Widget build(BuildContext context) {
    final index = Directionality.of(context) == TextDirection.rtl
        ? count - 1 - selected
        : selected;
    final lift =
        pressed &&
        !MediaQuery.disableAnimationsOf(context) &&
        !MediaQuery.reduceMotionOf(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth / count;
        final target = inset.deflateRect(
          Rect.fromLTWH(
            (dragIndex ?? index) * width,
            0,
            width,
            constraints.maxHeight,
          ),
        );
        return AckwrapLiquidThumb(
          key: ValueKey((constraints.biggest, count)),
          target: lift ? target.inflate(2.5) : target,
          tracking: dragIndex != null,
          destinations: destinations,
        );
      },
    );
  }
}

/// Follows an arbitrary destination in a fixed-size navigation layer.
class AckwrapLiquidThumb extends StatelessWidget {
  const AckwrapLiquidThumb({
    super.key,
    required this.target,
    this.tracking = false,
    this.destinations,
  });

  final Rect target;
  final bool tracking;
  final Widget? destinations;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final solid = MediaQuery.highContrastOf(context);
    final still =
        MediaQuery.disableAnimationsOf(context) ||
        MediaQuery.reduceMotionOf(context);
    final dock = destinations != null;
    return TweenAnimationBuilder<Rect>(
      key: ValueKey(still),
      duration: still || tracking
          ? Duration.zero
          : Duration(milliseconds: dock ? 350 : 420),
      tween: _LiquidBounds(target, dock: dock),
      child: destinations,
      builder: (context, rect, controls) {
        final moving = dock && !still && !solid && (tracking || rect != target);
        return Stack(
          fit: StackFit.expand,
          clipBehavior: Clip.none,
          children: [
            Positioned.fromRect(
              rect: rect,
              child: IgnorePointer(
                child: DecoratedBox(
                  key: const ValueKey('glass-indicator'),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    color: solid
                        ? t.card
                        : dock
                        ? (moving
                              ? Colors.white.withValues(
                                  alpha: t.dark ? .16 : .32,
                                )
                              : t.text.withValues(alpha: .09))
                        : t.dark
                        ? const Color(0x556e8bae)
                        : const Color(0xf7ffffff),
                    border: solid
                        ? Border.all(color: t.accent)
                        : moving
                        ? Border.all(
                            color: Colors.white.withValues(
                              alpha: t.dark ? .32 : .8,
                            ),
                          )
                        : null,
                    boxShadow: solid || (dock && !moving)
                        ? null
                        : [
                            BoxShadow(
                              offset: const Offset(0, 1),
                              blurRadius: moving ? 6 : 3,
                              color: t.dark
                                  ? const Color(0x33000000)
                                  : const Color(0x19141b26),
                            ),
                          ],
                  ),
                ),
              ),
            ),
            if (controls != null)
              // Shade a single interactive row, preserving hit targets and
              // semantics even when the lens straddles two destinations.
              ShaderMask(
                key: const ValueKey('glass-dock-ink'),
                blendMode: BlendMode.srcIn,
                shaderCallback: (_) => ui.Gradient.linear(
                  rect.centerLeft,
                  rect.centerRight,
                  [t.text, t.text, t.accent, t.accent, t.text, t.text],
                  const [0, .035, .065, .935, .965, 1],
                ),
                child: controls,
              ),
          ],
        );
      },
    );
  }
}

class _LiquidBounds extends Tween<Rect> {
  _LiquidBounds(Rect target, {required this.dock})
    : super(begin: target, end: target);
  final bool dock;

  @override
  Rect lerp(double t) {
    final a = begin!;
    final b = end!;
    if (dock && b.width > 0) {
      // Move early, then let the trailing edge and the height settle.
      final travel = const Cubic(.18, .36, .24, 1.12).transform(t);
      final lift = t <= .22
          ? Curves.easeOut.transform(t / .22)
          : 1 - const Cubic(.3, .08, .28, 1.06).transform((t - .22) / .78);
      final shape = Rect.lerp(a, b, travel)!;
      final pull = (b.center.dx - a.center.dx).abs().clamp(0.0, b.width);
      return Rect.fromCenter(
        center: shape.center,
        width: shape.width + .56 * pull * lift,
        height: shape.height + 5 * lift * (pull / b.width),
      );
    }
    final progress = const Cubic(.32, .04, .22, 1.08).transform(t);
    final shape = Rect.lerp(a, b, progress)!;
    // Lead with the near edge and catch up with the tail. Limit deformation
    // for a jump across several tabs, and ease back to the resting height.
    final phase = progress.clamp(0.0, 1.0);
    final stretch = 4 * phase * (1 - phase);
    final delta = b.center - a.center;
    final vertical = delta.dy.abs() > delta.dx.abs();
    final length = vertical ? b.height : b.width;
    final lead = .55 * stretch * delta.distance.clamp(0.0, length);
    return Rect.fromCenter(
      center: shape.center,
      width: shape.width + (vertical ? -.06 * b.width * stretch : lead),
      height: shape.height + (vertical ? lead : -.12 * b.height * stretch),
    );
  }
}

/// Broad, static waves supply colour behind the toolbar even on empty pages.
class AckwrapTide extends CustomPainter {
  const AckwrapTide(this.dark);
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.scale(size.width / 1440, size.height / 940);
    const bounds = Rect.fromLTWH(0, 0, 1440, 940);
    if (dark) {
      canvas.drawRect(
        bounds,
        Paint()
          ..shader = const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Color(0xff1c2739),
              Color(0xff101929),
              Color(0xff152033),
              Color(0xff213044),
            ],
            stops: [0, .37, .69, 1],
          ).createShader(bounds),
      );
      for (final (x, y, color) in const [
        (.77, .04, Color(0x8555647e)),
        (.18, .12, Color(0x70627594)),
      ]) {
        final centre = Offset(x * bounds.width, y * bounds.height);
        canvas.save();
        canvas.translate(centre.dx, centre.dy);
        canvas.scale(1, .18);
        canvas.drawCircle(
          Offset.zero,
          770,
          Paint()
            ..shader = ui.Gradient.radial(Offset.zero, 770, [
              color,
              color.withValues(alpha: 0),
            ]),
        );
        canvas.restore();
      }
      canvas.restore();
      return;
    }
    void layer(Path shape, List<Color> colors) {
      final gradient = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: colors,
      );
      canvas.drawPath(
        shape,
        Paint()..shader = gradient.createShader(shape.getBounds()),
      );
    }

    const swell = [
      Color(0xff7899be),
      Color(0xff9dbad3),
      Color(0xffd6e6e8),
      Color(0xff88a2c5),
    ];
    const foam = [Color(0xd9ffffff), Color(0x12f4f7fa), Color(0xa3f1f5fa)];
    layer(Path()..addRect(bounds), const [
      Color(0xff8da9c6),
      Color(0xffc8dbea),
      Color(0xffdae5ed),
      Color(0xffeee1d3),
      Color(0xff7e9fbf),
    ]);
    layer(
      Path()
        ..moveTo(-40, 550)
        ..cubicTo(160, 480, 94, 195, 331, 95)
        ..cubicTo(568, -5, 784, 150, 828, -70)
        ..lineTo(-40, -70)
        ..close(),
      swell,
    );
    layer(
      Path()
        ..moveTo(-50, 610)
        ..cubicTo(184, 515, 92, 184, 364, 88)
        ..cubicTo(636, -8, 756, 121, 835, -60)
        ..cubicTo(692, 123, 601, -45, 298, 61)
        ..cubicTo(-5, 167, 111, 409, -50, 449)
        ..close(),
      foam,
    );
    layer(
      Path()
        ..moveTo(868, -85)
        ..cubicTo(838, 226, 1340, 160, 1226, 444)
        ..cubicTo(1112, 728, 670, 699, 656, 980)
        ..lineTo(1490, 980)
        ..lineTo(1490, -85)
        ..close(),
      const [Color(0xffacbed2), Color(0xffdacdc4), Color(0xff7e9fbf)],
    );
    layer(
      Path()
        ..moveTo(-40, 825)
        ..cubicTo(170, 780, 115, 498, 421, 553)
        ..cubicTo(727, 608, 939, 1144, 1520, 386)
        ..lineTo(1520, 990)
        ..lineTo(-40, 990)
        ..close(),
      swell,
    );
    layer(
      Path()
        ..moveTo(-40, 880)
        ..cubicTo(190, 770, 187, 539, 389, 577)
        ..cubicTo(591, 615, 1077, 1090, 1490, 394)
        ..cubicTo(1082, 994, 676, 518, 354, 524)
        ..cubicTo(32, 530, 191, 723, -40, 736)
        ..close(),
      foam,
    );
    canvas.drawRect(bounds, Paint()..color = const Color(0x0ff0f3f6));
    canvas.restore();
  }

  @override
  bool shouldRepaint(AckwrapTide oldDelegate) => dark != oldDelegate.dark;
}
