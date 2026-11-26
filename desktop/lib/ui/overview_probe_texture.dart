part of 'overview_page.dart';

/// Restrained top-right decoration, behind the labels and controls.
class _ProbeTexture extends CustomPainter {
  const _ProbeTexture({required this.addresses, required this.ink});

  final bool addresses;
  final Color ink;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.translate(size.width - 360, 0);
    final paint = Paint()
      ..shader = RadialGradient(
        colors: [ink, ink.withValues(alpha: 0)],
      ).createShader(const Rect.fromLTWH(100, -220, 480, 440))
      ..strokeWidth = 1
      ..style = PaintingStyle.stroke;
    if (addresses) {
      for (var i = 0.0; i < 8; i++) {
        final offset = i * 13;
        final path = Path()
          ..moveTo(153 - offset, -18)
          ..cubicTo(
            142 - offset * 1.3,
            38 + offset,
            208 - offset,
            7 + offset,
            267,
            16 + offset * .75,
          )
          ..cubicTo(310, 18 + offset, 337, 39 + offset, 375, 63 + offset);
        canvas.drawPath(path, paint);
      }
    } else {
      const points = [
        Offset(174, 10),
        Offset(234, 38),
        Offset(304, 12),
        Offset(346, 73),
        Offset(278, 114),
        Offset(172, 96),
        Offset(188, 154),
        Offset(323, 184),
      ];
      final path = Path()..addPolygon(points, false);
      for (final (from, to) in [(1, 4), (1, 5), (4, 7), (2, 3)]) {
        path.moveTo(points[from].dx, points[from].dy);
        path.lineTo(points[to].dx, points[to].dy);
      }
      canvas.drawPath(path, paint);
      paint.style = PaintingStyle.fill;
      for (final point in points) {
        canvas.drawCircle(point, 2, paint);
      }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_ProbeTexture oldDelegate) =>
      addresses != oldDelegate.addresses || ink != oldDelegate.ink;
}
