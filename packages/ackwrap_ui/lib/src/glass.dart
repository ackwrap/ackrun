part of 'theme.dart';

/// Keep the backdrop filter bounded by the navigation surface, not the window.
class AckwrapGlass extends StatelessWidget {
  const AckwrapGlass({
    super.key,
    required this.child,
    this.margin = EdgeInsets.zero,
    this.radius = 26,
    this.fallback,
  });

  final Widget child;
  final EdgeInsets margin;
  final double radius;
  final Color? fallback;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    if (!t.glass) {
      return fallback == null ? child : Material(color: fallback, child: child);
    }
    final solid = MediaQuery.highContrastOf(context);
    final corners = BorderRadius.circular(radius);
    final rim = Colors.white.withValues(alpha: t.dark ? .26 : .85);
    final tint = t.sidebar.withValues(alpha: t.dark ? .58 : .45);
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
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [
                          Color.alphaBlend(
                            Colors.white.withValues(alpha: t.dark ? .12 : .36),
                            tint,
                          ),
                          tint,
                          tint,
                          Color.alphaBlend(
                            Colors.white.withValues(alpha: t.dark ? .09 : .27),
                            tint,
                          ),
                        ],
                        stops: const [0, .28, .74, 1],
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
    final glint = LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [
        highlight,
        Colors.transparent,
        highlight,
        Colors.transparent,
        highlight,
      ],
      stops: const [0, .25, .53, .72, 1],
    ).createShader(bounds);
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..shader = glint;
    canvas.drawRRect(shape.deflate(.75), line..strokeWidth = 1.5);
    line.maskFilter = const MaskFilter.blur(BlurStyle.normal, 2);
    canvas.drawRRect(shape.deflate(1), line..strokeWidth = 3);
  }

  @override
  bool shouldRepaint(_GlassRim old) =>
      radius != old.radius || highlight != old.highlight;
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
      Color(0xff1938db),
      Color(0xff62b3ff),
      Color(0xff72ffe7),
      Color(0xff046bfc),
    ];
    const foam = [Color(0xd9ffffff), Color(0x12b8fcff), Color(0xa3c4eeff)];
    layer(Path()..addRect(bounds), const [
      Color(0xff157efd),
      Color(0xff7feaff),
      Color(0xffc1eaff),
      Color(0xffacaaff),
      Color(0xff287aff),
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
      const [Color(0xff6554fc), Color(0xffec9eff), Color(0xff287aff)],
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
    canvas.drawRect(
      bounds,
      Paint()..color = dark ? const Color(0x99040b27) : const Color(0x55eaf3ff),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(AckwrapTide oldDelegate) => dark != oldDelegate.dark;
}
