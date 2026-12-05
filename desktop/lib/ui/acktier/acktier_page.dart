import 'dart:async';
import 'dart:convert';

import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../ackwrap_api.dart' show ApiException;
import '../../acktier_api.dart';
import '../../l10n/desktop_language.dart';
import '../advanced_tool_widgets.dart';
import '../source_widgets.dart';
import 'acktier_files.dart';

part 'acktier_center.dart';
part 'acktier_keys.dart';
part 'acktier_local.dart';
part 'acktier_local_workbench.dart';
part 'acktier_members.dart';
part 'acktier_policy.dart';
part 'acktier_policy_editor.dart';
part 'acktier_publication.dart';
part 'acktier_review.dart';
part 'acktier_rules.dart';

class AckTierPage extends StatelessWidget {
  const AckTierPage({
    super.key,
    required this.api,
    this.files = const AckTierFiles(),
  });

  final AckTierApi api;
  final AckTierFiles files;

  @override
  Widget build(BuildContext context) => AdvancedToolScroll(
    key: const ValueKey('acktier-page'),
    children: [_AckTierLocalPanel(api, files), _AckTierCenterPanel(api, files)],
  );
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
