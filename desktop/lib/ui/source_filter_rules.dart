import 'dart:async';

import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/material.dart';

import '../source_filter_rules_api.dart';
import 'source_filter_rule_dialog.dart';
import 'source_widgets.dart';
import 'workspace_page_insets.dart';
import '../l10n/desktop_language.dart';

class SourceFilterRules extends StatefulWidget {
  const SourceFilterRules({
    super.key,
    required this.api,
    required this.active,
    required this.refreshRevision,
  });

  final SourceFilterRulesApi api;
  final bool active;
  final int refreshRevision;

  @override
  State<SourceFilterRules> createState() => _SourceFilterRulesState();
}

class _SourceFilterRulesState extends State<SourceFilterRules> {
  final _dialogs = SourceDialogScope();
  List<SourceFilterRule> _rules = const [];
  int _readVersion = 0;
  bool _loading = true;
  bool _failed = false;
  bool _busy = false;

  bool get _canWrite => widget.active && !_loading && !_failed && !_busy;

  @override
  void initState() {
    super.initState();
    if (widget.active) unawaited(_load());
  }

  @override
  void didUpdateWidget(SourceFilterRules oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active &&
        (!oldWidget.active ||
            oldWidget.refreshRevision != widget.refreshRevision)) {
      unawaited(_load());
    }
  }

  @override
  void dispose() {
    _dialogs.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final version = ++_readVersion;
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final rules = await widget.api.list();
      if (mounted && version == _readVersion) {
        setState(() {
          _rules = rules;
          _loading = false;
        });
      }
    } catch (_) {
      if (mounted && version == _readVersion) {
        setState(() {
          _loading = false;
          _failed = true;
        });
      }
    }
  }

  Future<void> _edit([SourceFilterRule? rule]) async {
    if (!_canWrite) return;
    setState(() => _busy = true);
    try {
      final saved = await _dialogs.show<bool>(
        context,
        (_) => SourceFilterRuleDialog(
          rule: rule,
          onSave: (draft) {
            if (!mounted || !widget.active) {
              throw StateError(strings.sourcePageHasBeenSwitched);
            }
            return widget.api.save(
              id: rule?.id,
              name: draft.name,
              target: draft.target,
              pattern: draft.pattern,
              enabled: draft.enabled,
            );
          },
        ),
        dismissible: true,
      );
      if (!mounted || saved != true) return;
      AckwrapToastHost.show(
        context,
        rule == null
            ? strings.filterRulesHaveBeenAdded
            : strings.filterRulesHaveBeenUpdated,
        kind: AckwrapToastKind.success,
      );
      if (widget.active) await _load();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _change({
    required String success,
    required Future<void> Function() request,
  }) async {
    if (!_canWrite) return;
    setState(() => _busy = true);
    try {
      await request();
      if (!mounted) return;
      AckwrapToastHost.show(context, success, kind: AckwrapToastKind.success);
      if (widget.active) await _load();
    } catch (_) {
      if (mounted) {
        AckwrapToastHost.show(
          context,
          strings.cannotUpdateFilterRulesRefreshAnd,
          kind: AckwrapToastKind.error,
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _delete(SourceFilterRule rule) async {
    if (!_canWrite || _dialogs.isOpen) return;
    final confirmed = await _dialogs.show<bool>(
      context,
      (context) => AckwrapDialog(
        size: AckwrapDialogSize.small,
        title: Text(strings.removeFilterRule),
        content: Text(
          strings.confirmDeleteNamedItem(
            (sourceLabel(rule.name, strings.thisRule)).toString(),
          ),
        ),
        actions: [
          OutlinedButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(strings.cancel),
          ),
          FilledButton(
            style: ackwrapButtonStyle(
              context,
              variant: AckwrapButtonVariant.danger,
            ),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(strings.confirmDelete),
          ),
        ],
      ),
    );
    if (mounted && confirmed == true && _rules.contains(rule)) {
      await _change(
        success: strings.filterRulesDeleted,
        request: () => widget.api.delete(rule.id),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final theme = Theme.of(context);
    final narrow = MediaQuery.sizeOf(context).width < 640;
    final mobile = t.mobile || SystemVpnScope.maybeOf(context) != null;
    final empty = Padding(
      padding: EdgeInsets.symmetric(vertical: mobile ? 16 : (narrow ? 24 : 40)),
      child: Center(
        child: Text(
          _loading
              ? strings.readingFilterRules
              : strings.noFilterRulesAvailable,
        ),
      ),
    );
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: EdgeInsets.all(mobile ? 12 : 21),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: mobile ? 10 : 16,
          children: [
            Row(
              spacing: 12,
              children: [
                Expanded(
                  child: Semantics(
                    header: true,
                    child: Text(
                      strings.nodeFilteringRules,
                      style: theme.textTheme.titleSmall,
                    ),
                  ),
                ),
                OutlinedButton.icon(
                  style:
                      ackwrapButtonStyle(
                        context,
                        size: AckwrapButtonSize.action,
                      ).copyWith(
                        minimumSize: WidgetStatePropertyAll(
                          Size(99, t.controlHeight(32)),
                        ),
                      ),
                  onPressed: _canWrite ? _edit : null,
                  icon: const Icon(Icons.add, size: 15),
                  label: Text(strings.addRule),
                ),
              ],
            ),
            if (_failed)
              AckwrapNotice(
                message: strings.readNodeFiltersFailed,
                isError: true,
                actionLabel: strings.tryAgain,
                onAction: _load,
              ),
            if (!_failed || _rules.isNotEmpty)
              if (mobile || narrow)
                AckwrapMobileTable(
                  columns: [
                    AckwrapMobileColumn(strings.name, horizontalPadding: 8),
                    AckwrapMobileColumn(
                      strings.status,
                      width: 58,
                      align: TextAlign.center,
                      cellAlignment: Alignment.center,
                    ),
                    AckwrapMobileColumn(
                      strings.operation,
                      width: 58,
                      align: TextAlign.center,
                      cellAlignment: Alignment.center,
                      horizontalPadding: 1,
                    ),
                  ],
                  rowCount: _rules.length,
                  rowKey: (i) => ValueKey(_rules[i].id),
                  empty: empty,
                  cells: (context, i, _) {
                    final row = _row(_rules[i]);
                    return [
                      AckwrapMobileTitleCell(
                        title: row.title,
                        dimmed: !row.rule.enabled,
                        subtitle:
                            '${row.rule.target.label} · ${strings.hidden}',
                      ),
                      AckwrapMobileStatusChip(
                        label: row.rule.enabled
                            ? strings.enable
                            : strings.disable,
                        active: row.rule.enabled,
                        onPressed: row.onToggle,
                      ),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          AckwrapMobileIconBtn(
                            icon: Icons.edit_outlined,
                            label: strings.edit,
                            width: 26,
                            onPressed: row.onEdit,
                          ),
                          AckwrapMobileIconBtn(
                            icon: Icons.delete_outline_rounded,
                            label: strings.delete,
                            destructive: true,
                            width: 26,
                            onPressed: row.onDelete,
                          ),
                        ],
                      ),
                    ];
                  },
                )
              else
                AckwrapTable(
                  columns: [
                    (strings.name, 2),
                    (strings.targetField, 3),
                    (strings.regular, 2),
                    (strings.status, 2),
                    (strings.operation, 2),
                  ],
                  rowCount: _rules.length,
                  minimumWidth: 680,
                  cardViewportWidth: 640,
                  cellInset: 12,
                  shrinkWrap: true,
                  rowKey: (i) => ValueKey(_rules[i].id),
                  cells: (context, i) => _row(_rules[i]).cells(context),
                  compactRow: (_, i) => _row(_rules[i]),
                  empty: empty,
                ),
          ],
        ),
      ),
    );
  }

  _FilterRuleRow _row(SourceFilterRule rule) => _FilterRuleRow(
    key: ValueKey(rule.id),
    title: sourceLabel(rule.name, strings.unnamedRule),
    rule: rule,
    onEdit: _canWrite ? () => _edit(rule) : null,
    onDelete: _canWrite ? () => _delete(rule) : null,
    onToggle: _canWrite
        ? () => _change(
            success: rule.enabled
                ? strings.filterRulesDisabled
                : strings.filterRulesEnabled,
            request: () => widget.api.setEnabled(rule.id, !rule.enabled),
          )
        : null,
  );
}

class _FilterRuleRow extends StatelessWidget {
  const _FilterRuleRow({
    super.key,
    required this.title,
    required this.rule,
    required this.onToggle,
    required this.onEdit,
    required this.onDelete,
  });

  final String title;
  final SourceFilterRule rule;
  final VoidCallback? onToggle, onEdit, onDelete;

  Widget _button(BuildContext context, String label, VoidCallback? onPressed) =>
      OutlinedButton(
        style: ackwrapButtonStyle(context, size: AckwrapButtonSize.table),
        onPressed: onPressed,
        child: Text(label),
      );

  Widget _status(BuildContext context) => Align(
    alignment: AlignmentDirectional.centerStart,
    child: _button(
      context,
      rule.enabled ? strings.enable : strings.disable,
      onToggle,
    ),
  );

  List<Widget> _actions(BuildContext context) => [
    _button(context, strings.edit, onEdit),
    _button(context, strings.delete, onDelete),
  ];

  List<Widget> cells(BuildContext context) => [
    AckwrapTableText(title),
    Text(rule.target.label),
    Text(strings.hidden),
    _status(context),
    Wrap(spacing: 8, runSpacing: 8, children: _actions(context)),
  ];

  @override
  Widget build(BuildContext context) => AckwrapTableCard(
    title: title,
    fields: [
      AckwrapTableField(strings.targetField, Text(rule.target.label)),
      AckwrapTableField(strings.regular, Text(strings.hidden)),
      AckwrapTableField(strings.status, _status(context)),
    ],
    actions: _actions(context),
  );
}
