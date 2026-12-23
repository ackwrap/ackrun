import 'dart:async';
import 'dart:convert';

import 'package:acktier_app/acktier.dart' as tier;
import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../ackwrap_api.dart' show ApiException;
import '../../acktier_api.dart';
import '../../l10n/desktop_language.dart';
import '../advanced_tool_widgets.dart';
import '../source_widgets.dart';
import '../workspace_page_insets.dart';
import 'acktier_files.dart';

part 'acktier_center.dart';
part 'acktier_config.dart';
part 'acktier_keys.dart';
part 'acktier_enrollment.dart';
part 'acktier_logs.dart';
part 'acktier_local_workbench.dart';
part 'acktier_members.dart';
part 'acktier_p2p_policy.dart';
part 'acktier_policy.dart';
part 'acktier_policy_editor.dart';
part 'acktier_policy_metrics.dart';
part 'acktier_publication.dart';
part 'acktier_review.dart';
part 'acktier_rules.dart';
part 'acktier_theme.dart';

class AckTierPage extends StatelessWidget {
  const AckTierPage({
    super.key,
    required this.api,
    this.files = const AckTierFiles(),
    this.visible = true,
    this.refreshRevision = 0,
  });

  final AckTierApi api;
  final AckTierFiles files;
  final bool visible;
  final int refreshRevision;

  @override
  Widget build(BuildContext context) => _MeshTheme.apply(
    context,
    tier.CockpitCardSurface(
      builder: AckwrapTokens.of(context).glass ? _meshGlassCard : null,
      child: ScaffoldMessenger(
        child: Scaffold(
          backgroundColor: Colors.transparent,
          body: _AckTierLocalWorkbench(
            key: ObjectKey(api),
            api: api,
            files: files,
            visible: visible,
            refreshRevision: refreshRevision,
          ),
        ),
      ),
    ),
  );
}

// Captured routes otherwise keep the ThemeData from the moment they opened.
// Rebuild the mesh palette from the host above each popup, including nested ones.
class _MeshTheme extends InheritedTheme {
  const _MeshTheme({required super.child});

  @override
  Widget wrap(BuildContext context, Widget child) => apply(context, child);

  @override
  bool updateShouldNotify(_MeshTheme oldWidget) => false;

  static Widget apply(BuildContext context, Widget child) {
    final tokens = AckwrapTokens.of(context);
    final baseTheme = tier.ackTierTheme(
      Theme.of(context).brightness,
      platform: Theme.of(context).platform,
      palette: tokens.glass ? _MeshGlassPalette(context, tokens) : null,
    );
    var text = baseTheme.textTheme;
    if (tokens.glass) {
      final host = Theme.of(context).textTheme.bodyMedium;
      text = text.apply(
        fontFamily: host?.fontFamily,
        fontFamilyFallback: host?.fontFamilyFallback,
      );
    }
    if (_ackTierCompact(context)) {
      text = text.copyWith(bodySmall: text.bodySmall?.copyWith(fontSize: 10.5));
    }
    final extensions = Map<Object, ThemeExtension<dynamic>>.from(
      baseTheme.extensions,
    )..[AckwrapTokens] = tokens;
    return Theme(
      data: baseTheme.copyWith(textTheme: text, extensions: extensions.values),
      child: _MeshTheme(child: child),
    );
  }
}

class _AckTierItem extends StatelessWidget {
  const _AckTierItem({
    required this.title,
    this.badge,
    this.lines = const [],
    this.actions = const [],
  });

  final String title;
  final Widget? badge;
  final List<String> lines;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 8),
    child: Column(
      spacing: 5,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(title, style: Theme.of(context).textTheme.titleSmall),
            ?badge,
          ],
        ),
        for (final line in lines)
          SelectableText(line, style: Theme.of(context).textTheme.bodySmall),
        if (actions.isNotEmpty)
          Wrap(spacing: 8, runSpacing: 4, children: actions),
      ],
    ),
  );
}

Widget _ackTierError(Object? error) =>
    AckwrapNotice(message: advancedToolError(error), isError: true);

String _ackTierTime(BuildContext context, DateTime? time) {
  if (time == null) return '—';
  final date = time.toLocal();
  final format = MaterialLocalizations.of(context);
  final clock = format.formatTimeOfDay(
    TimeOfDay.fromDateTime(date),
    alwaysUse24HourFormat: true,
  );
  return '${format.formatCompactDate(date)} $clock';
}

String _ackTierName(String value, String fallback) =>
    value.trim().isEmpty ? fallback : value;

void _ackTierSuccess(BuildContext context, String message) =>
    AckwrapToastHost.show(context, message, kind: AckwrapToastKind.success);

bool _ackTierCompact(BuildContext context) =>
    AckwrapTokens.of(context).mobile ||
    SystemVpnScope.maybeOf(context) != null ||
    MediaQuery.sizeOf(context).width < 640;

String _ackTierShortKey(String key) {
  final trimmed = key.trim();
  if (trimmed.length <= 18) return trimmed;
  return '${trimmed.substring(0, 10)}…${trimmed.substring(trimmed.length - 6)}';
}
