import 'package:material_ui/material_ui.dart';

final _regionEmoji = RegExp(r'[\u{1f1e6}-\u{1f1ff}]{2}', unicode: true);

// Flags present in the bundled Twemoji atlas, including non-ISO region codes.
const _supported =
    ' AC AD AE AF AG AI AL AM AO AQ AR AS AT AU AW AX AZ'
    ' BA BB BD BE BF BG BH BI BJ BL BM BN BO BQ BR BS BT BV BW BY BZ'
    ' CA CC CD CF CG CH CI CK CL CM CN CO CP CR CU CV CW CX CY CZ'
    ' DE DG DJ DK DM DO DZ EA EC EE EG EH ER ES ET EU'
    ' FI FJ FK FM FO FR GA GB GD GE GF GG GH GI GL GM GN GP GQ GR GS GT GU GW GY'
    ' HK HM HN HR HT HU IC ID IE IL IM IN IO IQ IR IS IT JE JM JO JP'
    ' KE KG KH KI KM KN KP KR KW KY KZ LA LB LC LI LK LR LS LT LU LV LY'
    ' MA MC MD ME MF MG MH MK ML MM MN MO MP MQ MR MS MT MU MV MW MX MY MZ'
    ' NA NC NE NF NG NI NL NO NP NR NU NZ OM PA PE PF PG PH PK PL PM PN PR PS PT PW PY'
    ' QA RE RO RS RU RW SA SB SC SD SE SG SH SI SJ SK SL SM SN SO SR SS ST SV SX SY SZ'
    ' TA TC TD TF TG TH TJ TK TL TM TN TO TR TT TV TW TZ UA UG UM UN US UY UZ'
    ' VA VC VE VG VI VN VU WF WS XK YE YT ZA ZM ZW ';

/// A local flag instead of relying on the system emoji font (or a CDN).
class AckwrapCountryFlag extends StatelessWidget {
  const AckwrapCountryFlag(this.countryCode, {super.key, this.size = 16});

  final String countryCode;
  final double size;

  static bool supports(String code) =>
      code.length == 2 && _supported.contains(' ${code.toUpperCase()} ');

  static String? codeForEmoji(String emoji) {
    if (_regionEmoji.matchAsPrefix(emoji)?.end != emoji.length) return null;
    final code = String.fromCharCodes(
      emoji.runes.map((rune) => rune - 0x1f1e6 + 65),
    );
    return supports(code) ? code : null;
  }

  static String? firstCodeInText(String text) {
    for (final match in _regionEmoji.allMatches(text)) {
      final code = codeForEmoji(match[0]!);
      if (code != null) return code;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final code = countryCode.toUpperCase();
    if (!supports(code)) return const SizedBox.shrink();
    double alignment(int index) => (code.codeUnitAt(index) - 65) * 2 / 25 - 1;
    // The 26×26 atlas shares one cached image across all sizes instead of
    // decoding separate scaled copies for 16/20/24 px callers.
    const atlas = AssetImage('assets/flags/regions.png', package: 'ackwrap_ui');
    final sheet = size * 26;
    return SizedBox(
      width: size,
      height: size,
      child: ClipRect(
        child: OverflowBox(
          alignment: Alignment(alignment(0), alignment(1)),
          minWidth: sheet,
          maxWidth: sheet,
          minHeight: sheet,
          maxHeight: sheet,
          child: Image(
            image: atlas,
            width: sheet,
            height: sheet,
            fit: BoxFit.fill,
            filterQuality: FilterQuality.medium,
            excludeFromSemantics: true,
          ),
        ),
      ),
    );
  }
}

/// Renders embedded region emoji without rewriting the name or its semantics.
class AckwrapFlagText extends StatelessWidget {
  const AckwrapFlagText(
    this.text, {
    super.key,
    this.style,
    this.maxLines,
    this.overflow,
    this.textAlign,
    this.flagSize = 16,
  });

  final String text;
  final TextStyle? style;
  final int? maxLines;
  final TextOverflow? overflow;
  final TextAlign? textAlign;
  final double flagSize;

  @override
  Widget build(BuildContext context) {
    final spans = <InlineSpan>[];
    var start = 0;
    for (final match in _regionEmoji.allMatches(text)) {
      final code = AckwrapCountryFlag.codeForEmoji(match[0]!);
      if (code == null) continue;
      if (match.start > start) {
        spans.add(TextSpan(text: text.substring(start, match.start)));
      }
      spans.add(
        WidgetSpan(
          alignment: PlaceholderAlignment.middle,
          child: AckwrapCountryFlag(code, size: flagSize),
        ),
      );
      start = match.end;
    }
    if (spans.isEmpty) {
      return Text(
        text,
        style: style,
        maxLines: maxLines,
        overflow: overflow,
        textAlign: textAlign,
      );
    }
    if (start < text.length) spans.add(TextSpan(text: text.substring(start)));
    return Text.rich(
      TextSpan(children: spans),
      semanticsLabel: text,
      style: style,
      maxLines: maxLines,
      overflow: overflow,
      textAlign: textAlign,
    );
  }
}
