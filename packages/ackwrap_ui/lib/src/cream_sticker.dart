import 'package:material_ui/material_ui.dart';

import 'tokens.dart';

enum CreamSticker {
  sleepingCat(0, 192, 72),
  puppy(192, 98, 80),
  squirrel(290, 88, 84),
  wavingCat(378, 96, 84),
  panda(474, 88, 76),
  paw(562, 48, 45),
  bird(610, 51, 51),
  sidebarSky(661, 142, 78),
  sky(0, 308, 70, top: 88),
  rabbit(308, 76, 75, top: 88),
  bear(384, 78, 78, top: 88),
  reachingPaw(462, 53, 70, top: 88),
  catBadge(515, 90, 62, top: 88),
  koala(605, 71, 70, top: 88),
  fish(676, 42, 32, top: 88),
  bag(718, 41, 48, top: 88);

  const CreamSticker(this.left, this.width, this.height, {this.top = 0});

  final double left, top, width, height;
}

/// Decorative art from the two-client cream theme sprite sheet.
class AckwrapCreamSticker extends StatelessWidget {
  const AckwrapCreamSticker(
    this.sticker, {
    super.key,
    required this.width,
    this.height,
  });

  final CreamSticker sticker;
  final double width;
  final double? height;

  @override
  Widget build(BuildContext context) {
    if (AckwrapTokens.of(context).glass) return const SizedBox.shrink();
    final scaleX = width / sticker.width;
    final stickerHeight = height ?? sticker.height * scaleX;
    final scaleY = stickerHeight / sticker.height;
    return IgnorePointer(
      child: SizedBox(
        width: width,
        height: stickerHeight,
        child: Stack(
          clipBehavior: Clip.hardEdge,
          children: [
            Positioned(
              left: -sticker.left * scaleX,
              top: -sticker.top * scaleY,
              width: 820 * scaleX,
              height: 174 * scaleY,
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
