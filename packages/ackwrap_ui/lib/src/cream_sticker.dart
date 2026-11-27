import 'package:flutter/material.dart';

enum CreamSticker {
  sleepingCat(0, 192, 72),
  puppy(192, 98, 80),
  squirrel(290, 88, 84),
  wavingCat(378, 96, 84),
  panda(474, 88, 76),
  paw(562, 48, 45);

  const CreamSticker(this.left, this.width, this.height);

  final double left, width, height;
}

/// Decorative art from the two-client cream theme sprite sheet.
class AckwrapCreamSticker extends StatelessWidget {
  const AckwrapCreamSticker(this.sticker, {super.key, required this.width});

  final CreamSticker sticker;
  final double width;

  @override
  Widget build(BuildContext context) {
    final scale = width / sticker.width;
    return IgnorePointer(
      child: SizedBox(
        width: width,
        height: sticker.height * scale,
        child: Stack(
          clipBehavior: Clip.hardEdge,
          children: [
            Positioned(
              left: -sticker.left * scale,
              top: 0,
              width: 610 * scale,
              height: 84 * scale,
              child: Image.asset(
                'assets/cream/stickers.webp',
                package: 'ackwrap_ui',
                fit: BoxFit.fill,
                excludeFromSemantics: true,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
