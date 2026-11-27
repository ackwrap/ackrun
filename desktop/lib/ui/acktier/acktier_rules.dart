part of 'acktier_page.dart';

class _AckTierRules extends StatelessWidget {
  const _AckTierRules({
    required this.rules,
    required this.busy,
    required this.onEdit,
    required this.onRemove,
    required this.onMove,
    required this.onAliases,
  });

  final List<Map<String, Object?>> rules;
  final bool busy;
  final ValueChanged<int?> onEdit;
  final ValueChanged<int> onRemove;
  final void Function(int index, int offset) onMove;
  final VoidCallback onAliases;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: 6,
    children: [
      _AckTierItem(
        title: strings.ackTierAclRules,
        actions: [
          AckwrapActionButton(
            label: strings.ackTierAddRule,
            icon: Icons.add_rounded,
            onPressed: busy ? null : () => onEdit(null),
          ),
          AckwrapActionButton(
            label: strings.ackTierAliases,
            onPressed: busy ? null : onAliases,
          ),
        ],
      ),
      if (rules.isEmpty) Text(strings.ackTierNoRules),
      for (final (index, rule) in rules.indexed)
        _AckTierItem(
          title: '${index + 1}. ${_ackTierRuleTitle(rule)}',
          lines: _ackTierRuleLines(rule),
          actions: [
            AckwrapActionButton(
              label: strings.edit,
              onPressed: busy ? null : () => onEdit(index),
            ),
            AckwrapActionButton(
              label: strings.delete,
              onPressed: busy ? null : () => onRemove(index),
            ),
            IconButton(
              tooltip: strings.moveUp,
              icon: const Icon(Icons.arrow_upward_rounded),
              onPressed: busy || index == 0 ? null : () => onMove(index, -1),
            ),
            IconButton(
              tooltip: strings.moveDown,
              icon: const Icon(Icons.arrow_downward_rounded),
              onPressed: busy || index == rules.length - 1
                  ? null
                  : () => onMove(index, 1),
            ),
          ],
        ),
    ],
  );
}

class _AckTierRuleEditor extends StatefulWidget {
  const _AckTierRuleEditor({
    required this.active,
    required this.original,
    required this.save,
  });

  final bool Function() active;
  final Map<String, Object?>? original;
  final Future<AckTierDraft> Function(Map<String, Object?> rule) save;

  @override
  State<_AckTierRuleEditor> createState() => _AckTierRuleEditorState();
}

class _AckTierRuleEditorState extends State<_AckTierRuleEditor> {
  late String _action = _ackTierIsDrop(widget.original?['action'])
      ? 'drop'
      : 'accept';
  late final _proto = TextEditingController(
    text: _ackTierText(widget.original?['proto']),
  );
  late final _src = TextEditingController(
    text: _ackTierList(widget.original?['src']).join('\n'),
  );
  late final _dst = TextEditingController(
    text: _ackTierList(widget.original?['dst']).join('\n'),
  );

  @override
  void dispose() {
    _proto.dispose();
    _src.dispose();
    _dst.dispose();
    super.dispose();
  }

  List<String> _lines(TextEditingController controller) => const LineSplitter()
      .convert(controller.text)
      .map((line) => line.trim())
      .where((line) => line.isNotEmpty)
      .toList();

  Future<AckTierDraft> _submit() {
    final src = _lines(_src);
    final dst = _lines(_dst);
    if (src.isEmpty || dst.isEmpty) {
      throw ApiException(strings.ackTierSelectorsRequired);
    }
    return widget.save({
      ...?widget.original,
      'action': _action,
      'proto': _proto.text.trim(),
      'src': src,
      'dst': dst,
    });
  }

  @override
  Widget build(BuildContext context) => AdvancedEditDialog<AckTierDraft>(
    title: widget.original == null
        ? strings.ackTierAddRule
        : strings.ackTierEditRule,
    active: widget.active,
    submit: _submit,
    content: (saving) => Column(
      spacing: 10,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AckwrapField(
          label: strings.actions,
          child: DropdownButton<String>(
            value: _action,
            isExpanded: true,
            items: [
              DropdownMenuItem(
                value: 'accept',
                child: Text(strings.ackTierAllow),
              ),
              DropdownMenuItem(value: 'drop', child: Text(strings.ackTierDrop)),
            ],
            onChanged: saving
                ? null
                : (value) {
                    if (value != null) setState(() => _action = value);
                  },
          ),
        ),
        advancedTextField(
          strings.ackTierProtocol,
          _proto,
          enabled: !saving,
          hint: strings.ackTierProtocolHint,
        ),
        advancedTextField(
          strings.source,
          _src,
          enabled: !saving,
          lines: 3,
          hint: strings.ackTierSourceHint,
        ),
        advancedTextField(
          strings.ackTierDestinations,
          _dst,
          enabled: !saving,
          lines: 3,
          hint: strings.ackTierDestinationsHint,
        ),
      ],
    ),
  );
}

class _AckTierAliasesEditor extends StatefulWidget {
  const _AckTierAliasesEditor({
    required this.active,
    required this.acl,
    required this.save,
  });

  final bool Function() active;
  final Map<String, Object?> acl;
  final Future<AckTierDraft> Function(Map<String, Object?> acl) save;

  @override
  State<_AckTierAliasesEditor> createState() => _AckTierAliasesEditorState();
}

class _AckTierAliasesEditorState extends State<_AckTierAliasesEditor> {
  late final _groups = _editor('groups');
  late final _hosts = _editor('hosts');

  TextEditingController _editor(String key) => TextEditingController(
    text: const JsonEncoder.withIndent('  ').convert(widget.acl[key] ?? {}),
  );

  @override
  void dispose() {
    _groups.dispose();
    _hosts.dispose();
    super.dispose();
  }

  Future<AckTierDraft> _submit() {
    final groups = _parseObject(_groups.text);
    final hosts = _parseObject(_hosts.text);
    return widget.save({...widget.acl, 'groups': groups, 'hosts': hosts});
  }

  static Map<String, Object?> _parseObject(String source) {
    try {
      final value = jsonDecode(source);
      if (value is Map<String, Object?>) return value;
    } on FormatException {
      // Use a localized error instead of echoing the source.
    }
    throw ApiException(strings.ackTierInvalidAliases);
  }

  @override
  Widget build(BuildContext context) => AdvancedEditDialog<AckTierDraft>(
    title: strings.ackTierAliases,
    active: widget.active,
    submit: _submit,
    content: (saving) => Column(
      spacing: 10,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        advancedTextField(
          strings.ackTierGroupsJson,
          _groups,
          enabled: !saving,
          lines: 5,
        ),
        const SelectableText('{"group:ops":["tag:admin"]}'),
        advancedTextField(
          strings.ackTierHostsJson,
          _hosts,
          enabled: !saving,
          lines: 5,
        ),
        const SelectableText('{"gateway":"192.0.2.1"}'),
      ],
    ),
  );
}
