import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../ackwrap_api.dart' show ApiException;
import '../library_label.dart';
import '../library_options_api.dart';
import '../node_groups_api.dart';
import 'source_group_widgets.dart';
import '../l10n/desktop_language.dart';

typedef OpenGroupPicker =
    Future<void> Function(
      BuildContext context,
      Set<String> selection,
      ValueChanged<Set<String>> onChanged,
    );

class SourceGroupEditor extends StatefulWidget {
  const SourceGroupEditor({
    super.key,
    required this.original,
    required this.facets,
    required this.save,
    required this.openPicker,
  });

  final NodeGroup? original;
  final LibraryNodeFacets facets;
  final Future<void> Function(NodeGroupDraft) save;
  final OpenGroupPicker openPicker;

  @override
  State<SourceGroupEditor> createState() => _SourceGroupEditorState();
}

class _SourceGroupEditorState extends State<SourceGroupEditor> {
  NodeGroupDraft? get _original => widget.original?.values;
  late final _name = TextEditingController(text: _original?.name);
  late final _include = TextEditingController(text: _original?.include);
  late final _exclude = TextEditingController(text: _original?.exclude);
  late final _tolerance = TextEditingController(
    text: '${_original?.tolerance ?? 100}',
  );
  late final _protocols = {...?_original?.protocols};
  late final _subscriptions = {...?_original?.subscriptions};
  late var _fixed = {...?_original?.fixedNodes};
  late var _kind = _original?.kind ?? NodeGroupKind.selector;
  late var _enabled = _original?.enabled ?? true;

  @override
  void dispose() {
    for (final controller in [_name, _include, _exclude, _tolerance]) {
      controller.dispose();
    }
    super.dispose();
  }

  void _toggle(Set<String> field, String value) => setState(() {
    if (!field.remove(value)) field.add(value);
  });

  Future<void> _save() async {
    final name = _name.text.trim();
    final include = _include.text.trim();
    final exclude = _exclude.text.trim();
    final tolerance = _kind == NodeGroupKind.urltest
        ? int.tryParse(_tolerance.text)
        : _original?.tolerance ?? 100;
    if (name.isEmpty ||
        name == '全球直连' ||
        libraryDisplayLabel(name, '') != name) {
      throw _GroupInputError(strings.enterNameOfValidNodeGroup);
    }
    if (libraryDisplayLabel(include, '') != include ||
        libraryDisplayLabel(exclude, '') != exclude) {
      throw _GroupInputError(strings.keywordsCannotContainConnectionAddressOr);
    }
    if (tolerance == null || tolerance < 0 || tolerance > 2147483647) {
      throw _GroupInputError(strings.enterValidNonNegativeSwitchTolerance);
    }
    await widget.save((
      name: name,
      kind: _kind,
      enabled: _enabled,
      protocols: {..._protocols},
      subscriptions: {..._subscriptions},
      include: include,
      exclude: exclude,
      fixedNodes: {..._fixed},
      tolerance: tolerance,
    ));
  }

  @override
  Widget build(BuildContext context) => _GroupSubmit(
    save: _save,
    failure: strings.canNotSaveNodeGroupCheck,
    builder: (context, busy, error, submit) {
      final t = AckwrapTokens.of(context);
      final theme = Theme.of(context);
      return AckwrapDialog(
        panelKey: const ValueKey('node-group-editor'),
        title: Text(
          widget.original == null
              ? strings.addNodeGroup
              : strings.editNodeGroup,
        ),
        size: AckwrapDialogSize.large,
        focusClose: true,
        reserveScrollbarSpace: true,
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 16,
          children: [
            _GroupField(
              strings.nodeGroupName,
              TextField(
                key: const ValueKey('node-group-name'),
                controller: _name,
                enabled: !busy,
                onChanged: (_) => setState(() {}),
                autocorrect: false,
                enableSuggestions: false,
                enableIMEPersonalizedLearning: false,
                decoration: InputDecoration(
                  hintText: strings.forExampleHongKongNodesStream,
                ),
              ),
            ),
            AckwrapFormColumns(
              columns: 2,
              minViewportWidth: 768,
              minColumnWidth: 210,
              columnGap: 16,
              rowGap: 16,
              children: [
                _GroupField(
                  strings.nodeGroupType,
                  AckwrapSelect<NodeGroupKind>(
                    fieldKey: const ValueKey('node-group-kind'),
                    showLabel: false,
                    value: _kind,
                    items: [
                      for (final kind in NodeGroupKind.values)
                        DropdownMenuItem(
                          value: kind,
                          child: Text(
                            kind.option,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                    onChanged: busy
                        ? null
                        : (value) {
                            if (value != null) setState(() => _kind = value);
                          },
                  ),
                ),
                Padding(
                  padding: EdgeInsets.only(
                    top: MediaQuery.sizeOf(context).width >= 768 ? 28 : 0,
                  ),
                  child: SourceGroupChoice(
                    label: strings.enableThisNodeGroup,
                    checked: _enabled,
                    highlight: false,
                    onChanged: busy
                        ? null
                        : () => setState(() => _enabled = !_enabled),
                  ),
                ),
              ],
            ),
            DecoratedBox(
              decoration: BoxDecoration(
                color: t.base,
                border: Border.all(color: t.line),
                borderRadius: BorderRadius.circular(t.radiusLarge),
              ),
              child: Padding(
                padding: const EdgeInsets.all(13),
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final stacked =
                        constraints.maxWidth <
                        MediaQuery.textScalerOf(context).scale(550);
                    final button = SourceGroupButton(
                      strings.manualNodeSelectionSelected(
                        _fixed.length.toString(),
                      ),
                      width: 196,
                      onPressed: busy
                          ? null
                          : () => widget.openPicker(context, _fixed, (nodes) {
                              if (mounted) setState(() => _fixed = nodes);
                            }),
                    );
                    final text = Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 2,
                      children: [
                        Text(
                          strings.specifyFixedNode,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Text(
                          strings.nodeSelectedManuallyAndPriorityGiven,
                          style: TextStyle(
                            fontSize: 11,
                            height: 1.35,
                            color: t.tertiary,
                          ),
                        ),
                      ],
                    );
                    return stacked
                        ? Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            spacing: 8,
                            children: [
                              text,
                              Align(
                                alignment: AlignmentDirectional.centerEnd,
                                child: button,
                              ),
                            ],
                          )
                        : Row(
                            spacing: 8,
                            children: [
                              Expanded(child: text),
                              button,
                            ],
                          );
                  },
                ),
              ),
            ),
            if (_kind == NodeGroupKind.urltest) ...[
              DecoratedBox(
                decoration: BoxDecoration(
                  color: t.accentWash,
                  borderRadius: BorderRadius.circular(t.radiusMedium),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(
                    strings.speedMeasurementAddressUsedConsistentlyWith,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: t.secondary,
                    ),
                  ),
                ),
              ),
              _GroupField(
                strings.toggleConformityMs,
                TextField(
                  key: const ValueKey('node-group-tolerance'),
                  controller: _tolerance,
                  enabled: !busy,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                ),
              ),
            ],
            _GroupRange(
              title: strings.scopeOfAgreement,
              hint: strings.doNotSelectToAllowAll,
              entries: widget.facets.protocols,
              selected: _protocols,
              protocol: true,
              onToggle: busy ? null : (value) => _toggle(_protocols, value),
              onClear: busy || _protocols.isEmpty
                  ? null
                  : () => setState(_protocols.clear),
            ),
            _GroupRange(
              title: strings.subscriptions4,
              hint: strings.doNotSelectToIncludeAll,
              entries: widget.facets.subscriptions,
              selected: _subscriptions,
              onToggle: busy ? null : (value) => _toggle(_subscriptions, value),
              onClear: busy || _subscriptions.isEmpty
                  ? null
                  : () => setState(_subscriptions.clear),
            ),
            for (final (label, key, controller, hint) in [
              (
                strings.includeKeywords,
                'node-group-include',
                _include,
                strings.separationWithHongKongHkLeaving,
              ),
              (
                strings.excludeKeywords,
                'node-group-exclude',
                _exclude,
                strings.separatingEGExpiredFlow,
              ),
            ])
              _GroupField(
                label,
                TextField(
                  key: ValueKey(key),
                  controller: controller,
                  enabled: !busy,
                  autocorrect: false,
                  enableSuggestions: false,
                  enableIMEPersonalizedLearning: false,
                  decoration: InputDecoration(hintText: hint),
                ),
              ),
          ],
        ),
        actions: [
          if (error != null) _GroupError(error),
          SourceGroupButton(
            strings.cancel,
            onPressed: busy ? null : () => Navigator.of(context).pop(),
          ),
          SourceGroupButton(
            busy ? strings.saving : strings.save,
            onPressed: busy || _name.text.trim().isEmpty ? null : submit,
          ),
        ],
      );
    },
  );
}

class SourceGroupQuick extends StatefulWidget {
  const SourceGroupQuick({super.key, required this.facets, required this.save});

  final LibraryNodeFacets facets;
  final Future<void> Function(Set<String>, Set<String>) save;

  @override
  State<SourceGroupQuick> createState() => _SourceGroupQuickState();
}

class _SourceGroupQuickState extends State<SourceGroupQuick> {
  final _protocols = <String>{};
  final _subscriptions = <String>{};

  Set<String> _scope(Set<String> values, List<LibraryNodeFacet> items) =>
      items.every((item) => values.contains(item.value)) ? {} : {...values};

  @override
  Widget build(BuildContext context) => _GroupSubmit(
    save: () => widget.save(
      _scope(_protocols, widget.facets.protocols),
      _scope(_subscriptions, widget.facets.subscriptions),
    ),
    failure: strings.quickConfigurationFailedRefreshExistingGroup,
    builder: (context, busy, error, submit) => AckwrapDialog(
      panelKey: const ValueKey('node-group-quick'),
      title: Text(strings.smartQuickConfiguration),
      focusClose: true,
      reserveScrollbarSpace: true,
      content: Column(
        spacing: 20,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _GroupRange(
            title: strings.filterOnSubscriptionsNonSelectOr,
            entries: widget.facets.subscriptions,
            selected: _subscriptions,
            quick: true,
            onToggle: busy
                ? null
                : (value) => setState(() {
                    if (!_subscriptions.remove(value)) {
                      _subscriptions.add(value);
                    }
                  }),
          ),
          _GroupRange(
            title: strings.filterByProtocolNotSelectedOr,
            entries: widget.facets.protocols,
            selected: _protocols,
            protocol: true,
            quick: true,
            onToggle: busy
                ? null
                : (value) => setState(() {
                    if (!_protocols.remove(value)) _protocols.add(value);
                  }),
          ),
        ],
      ),
      actions: [
        if (error != null) _GroupError(error),
        Tooltip(
          message: strings.groupsThatMatchGeographicalUpdateAnd,
          child: SourceGroupButton(
            busy ? strings.configureing : strings.startConfiguration,
            width: 78,
            onPressed: busy ? null : submit,
          ),
        ),
      ],
    ),
  );
}

class SourceGroupDelete extends StatelessWidget {
  const SourceGroupDelete({
    super.key,
    required this.message,
    required this.save,
  });

  final String message;
  final Future<void> Function() save;

  @override
  Widget build(BuildContext context) => _GroupSubmit(
    save: save,
    failure: strings.deleteFailedRefreshAndTryAgain,
    builder: (context, busy, error, submit) {
      final theme = Theme.of(context);
      final t = AckwrapTokens.of(context);
      return Dialog(
        backgroundColor: t.elevated,
        surfaceTintColor: Colors.transparent,
        insetPadding: const EdgeInsets.all(16),
        constraints: const BoxConstraints(minWidth: 240, maxWidth: 448),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(t.radiusLarge),
          side: BorderSide(color: t.border),
        ),
        clipBehavior: Clip.antiAlias,
        child: IntrinsicWidth(
          key: const ValueKey('node-group-delete'),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 21,
                  vertical: 16,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 8,
                  children: [
                    Semantics(
                      header: true,
                      namesRoute: true,
                      child: Text(
                        strings.confirmDelete,
                        style: theme.textTheme.titleLarge,
                      ),
                    ),
                    Text(
                      message,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: t.secondary,
                      ),
                    ),
                    if (error != null) _GroupError(error),
                  ],
                ),
              ),
              Divider(height: 1, color: t.border),
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 21,
                  vertical: 16,
                ),
                child: OverflowBar(
                  alignment: MainAxisAlignment.end,
                  spacing: 8,
                  children: [
                    SourceGroupButton(
                      strings.cancel,
                      autofocus: true,
                      width: 60,
                      onPressed: busy
                          ? null
                          : () => Navigator.of(context).pop(),
                    ),
                    SourceGroupButton(
                      busy ? strings.removing : strings.delete,
                      danger: true,
                      width: 58,
                      onPressed: busy ? null : submit,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}

class _GroupField extends StatelessWidget {
  const _GroupField(this.label, this.field);
  final String label;
  final Widget field;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: 12,
    children: [
      ExcludeSemantics(
        child: Text(
          label,
          style: TextStyle(
            height: 4 / 3,
            fontSize: 12,
            color: AckwrapTokens.of(context).tertiary,
          ),
        ),
      ),
      Semantics(label: label, child: field),
    ],
  );
}

class _GroupRange extends StatelessWidget {
  const _GroupRange({
    required this.title,
    required this.entries,
    required this.selected,
    required this.onToggle,
    this.hint,
    this.onClear,
    this.quick = false,
    this.protocol = false,
  });

  final String title;
  final String? hint;
  final List<LibraryNodeFacet> entries;
  final Set<String> selected;
  final ValueChanged<String>? onToggle;
  final VoidCallback? onClear;
  final bool quick, protocol;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final narrow = MediaQuery.sizeOf(context).width < 640;
    final known = entries.map((item) => item.value).toSet();
    final items = [
      ...entries,
      for (final key in selected.difference(known))
        (
          value: key,
          label: protocol ? key : strings.subscriptions2(key.toString()),
          count: 0,
        ),
    ];
    final grid = AckwrapFormColumns(
      columns: protocol ? (narrow ? 2 : 3) : (narrow ? 1 : 2),
      minViewportWidth: 0,
      minColumnWidth: 82,
      columnGap: 8,
      rowGap: 8,
      children: [
        for (final entry in items)
          SourceGroupChoice(
            label: protocol && !quick ? entry.label.toUpperCase() : entry.label,
            checked: selected.contains(entry.value),
            count: quick ? null : entry.count,
            highlight: !quick,
            onChanged: onToggle == null ? null : () => onToggle!(entry.value),
          ),
      ],
    );
    return Column(
      spacing: quick ? 4 : 8,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          spacing: 8,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 2,
                children: [
                  Semantics(
                    header: true,
                    child: Text(
                      title,
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: quick ? 12 : 14,
                        height: 1.4,
                        color: quick ? t.secondary : t.text,
                      ),
                    ),
                  ),
                  if (hint case final hint?)
                    Text(
                      hint,
                      style: TextStyle(
                        fontSize: 11,
                        height: 1.35,
                        color: t.tertiary,
                      ),
                    ),
                ],
              ),
            ),
            if (onClear != null)
              SourceGroupButton(strings.clear2, onPressed: onClear),
          ],
        ),
        if (!quick && !protocol)
          DecoratedBox(
            decoration: BoxDecoration(
              color: t.base,
              border: Border.all(color: t.line),
              borderRadius: BorderRadius.circular(t.radiusLarge),
            ),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 192),
              child: SingleChildScrollView(
                primary: false,
                padding: const EdgeInsets.all(9),
                child: items.isEmpty
                    ? Padding(
                        padding: EdgeInsets.all(16),
                        child: Center(child: Text(strings.notAvailable4)),
                      )
                    : grid,
              ),
            ),
          )
        else if (items.isEmpty)
          Text(
            protocol ? strings.notAvailableForTimeBeing : strings.notAvailable4,
            style: TextStyle(fontSize: 12, color: t.tertiary),
          )
        else
          grid,
      ],
    );
  }
}

class _GroupInputError implements Exception {
  const _GroupInputError(this.text);
  final String text;
}

class _GroupError extends StatelessWidget {
  const _GroupError(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: true,
    child: Text(
      text,
      style: TextStyle(color: AckwrapTokens.of(context).error, fontSize: 12),
    ),
  );
}

typedef _SubmitBuilder =
    Widget Function(BuildContext, bool, String?, VoidCallback);

class _GroupSubmit extends StatefulWidget {
  const _GroupSubmit({
    required this.save,
    required this.failure,
    required this.builder,
  });
  final Future<void> Function() save;
  final String failure;
  final _SubmitBuilder builder;

  @override
  State<_GroupSubmit> createState() => _GroupSubmitState();
}

class _GroupSubmitState extends State<_GroupSubmit> {
  bool _busy = false;
  String? _error;

  Future<void> _submit() async {
    if (_busy || ModalRoute.of(context)?.isCurrent != true) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.save();
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.of(context).pop(true);
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = switch (error) {
          _GroupInputError(:final text) => text,
          ApiException(statusCode: 409) => strings.nodeGroupNameAlreadyExists,
          _ => widget.failure,
        };
      });
    }
  }

  @override
  Widget build(BuildContext context) => PopScope<bool>(
    canPop: !_busy,
    child: widget.builder(context, _busy, _error, _submit),
  );
}
