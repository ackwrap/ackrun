part of 'ai_workbench_page.dart';

class _ProviderEditor extends StatefulWidget {
  const _ProviderEditor({this.item, required this.save, required this.active});
  final _Row? item;
  final Future<bool> Function(_Row) save;
  final bool Function() active;
  @override
  State<_ProviderEditor> createState() => _ProviderEditorState();
}

class _ProviderEditorState extends State<_ProviderEditor> {
  _Row? get old => widget.item;
  late final name = TextEditingController(text: old?['name']);
  late final address = TextEditingController(text: old?['base_url']);
  late final models = TextEditingController(
    text: (old?['models'] as List?)?.join('\n'),
  );
  late final input = TextEditingController(
    text: old?['input_price']?.toString(),
  );
  late final output = TextEditingController(
    text: old?['output_price']?.toString(),
  );
  final keyText = TextEditingController();
  late String protocol = old?['protocol'] ?? 'openai';
  bool clear = false;
  @override
  void dispose() {
    for (final c in [name, address, models, input, output, keyText]) {
      c.dispose();
    }
    super.dispose();
  }

  double price(TextEditingController c) {
    final v = c.text.trim();
    final result = v.isEmpty ? 0.0 : double.tryParse(v);
    if (result == null || !result.isFinite || result < 0) {
      throw ApiException(strings.aiRequired);
    }
    return result;
  }

  Future<bool> submit() async {
    final uri = Uri.tryParse(address.text.trim());
    if (name.text.trim().isEmpty ||
        uri == null ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        !['http', 'https'].contains(uri.scheme)) {
      throw ApiException(strings.aiRequired);
    }
    return widget.save({
      'action': 'provider',
      'api_key': clear ? '' : keyText.text.trim(),
      'clear_key': clear,
      'provider': {
        if (old != null) 'id': old!['id'],
        'name': name.text.trim(),
        'protocol': protocol,
        'base_url': uri.toString(),
        'enabled': old?['enabled'] ?? true,
        'input_price': price(input),
        'output_price': price(output),
        'models': models.text
            .split('\n')
            .map((e) => e.trim())
            .where((e) => e.isNotEmpty)
            .toSet()
            .toList(),
      },
    });
  }

  @override
  Widget build(BuildContext context) => AdvancedEditDialog<bool>(
    title: old == null ? strings.aiProviderAdd : strings.aiProviderEdit,
    active: widget.active,
    submit: submit,
    content: (saving) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        advancedTextField(strings.aiName, name, enabled: !saving),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final mode in ['openai', 'anthropic'])
              AckwrapChoice(
                label: mode == 'openai' ? strings.aiOpen : 'Anthropic',
                selected: mode == protocol,
                onPressed: () {
                  if (!saving && protocol != mode) {
                    setState(() {
                      protocol = mode;
                      address.clear();
                      keyText.clear();
                    });
                  }
                },
              ),
          ],
        ),
        advancedTextField(
          strings.aiAddress,
          address,
          key: const ValueKey('ai-url'),
          hint: protocol == 'openai'
              ? 'https://api.openai.com/v1'
              : 'https://api.anthropic.com/v1',
          enabled: !saving,
        ),
        advancedTextField(
          strings.aiKey,
          keyText,
          key: const ValueKey('ai-secret'),
          hint: old?['has_key'] == true ? strings.aiKeyKeep : null,
          enabled: !saving && !clear,
          secret: true,
        ),
        if (old?['has_key'] == true) ...[
          Text(
            strings.aiKeyWarning,
            style: Theme.of(context).textTheme.bodySmall,
          ),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            value: clear,
            onChanged: saving
                ? null
                : (v) => setState(() {
                    clear = v == true;
                    keyText.clear();
                  }),
            title: Text(strings.aiKeyClear),
          ),
        ],
        advancedTextField(
          strings.aiModelsSaved,
          models,
          lines: 3,
          enabled: !saving,
        ),
        AckwrapFormColumns(
          columns: 2,
          children: [
            advancedTextField(strings.aiPriceIn, input, enabled: !saving),
            advancedTextField(strings.aiPriceOut, output, enabled: !saving),
          ],
        ),
        Text(strings.aiPriceHint, style: Theme.of(context).textTheme.bodySmall),
      ],
    ),
  );
}

class _RouteEditor extends StatefulWidget {
  const _RouteEditor({
    this.item,
    required this.providers,
    required this.save,
    required this.active,
  });
  final _Row? item;
  final List<_Row> providers;
  final Future<bool> Function(_Row) save;
  final bool Function() active;
  @override
  State<_RouteEditor> createState() => _RouteEditorState();
}

class _Member {
  _Member(this.provider, String model)
    : model = TextEditingController(text: model);
  String provider;
  final TextEditingController model;
}

class _RouteEditorState extends State<_RouteEditor> {
  late final name = TextEditingController(text: widget.item?['name']);
  late String strategy = widget.item?['strategy'] ?? 'priority';
  late final members = [
    for (final m in _rows(widget.item?['members']))
      _Member(m['provider'], m['model']),
  ];
  final removed = <_Member>[];
  @override
  void initState() {
    super.initState();
    if (members.isEmpty) _add();
  }

  void _add() {
    final p = widget.providers.where((p) => p['enabled'] == true).firstOrNull;
    if (p != null) members.add(_Member(p['id'], ''));
  }

  @override
  void dispose() {
    name.dispose();
    for (final m in [...members, ...removed]) {
      m.model.dispose();
    }
    super.dispose();
  }

  Future<bool> submit() async {
    if (name.text.trim().isEmpty ||
        members.isEmpty ||
        members.any((m) => m.model.text.trim().isEmpty)) {
      throw ApiException(strings.aiRequired);
    }
    return widget.save({
      'action': 'route',
      'route': {
        if (widget.item != null) 'id': widget.item!['id'],
        'name': name.text.trim(),
        'strategy': strategy,
        'members': [
          for (final m in members)
            {'provider': m.provider, 'model': m.model.text.trim()},
        ],
      },
    });
  }

  Widget _member(_Member m, int i, bool saving) {
    final provider = widget.providers.firstWhere((p) => p['id'] == m.provider);
    final ids = List<String>.from(provider['models'] ?? []);
    return Column(
      key: ObjectKey(m),
      spacing: 6,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(child: Text('${strings.aiTarget} ${i + 1}')),
            IconButton(
              tooltip: strings.aiUp,
              onPressed: saving || i == 0
                  ? null
                  : () => setState(() {
                      members.insert(i - 1, members.removeAt(i));
                    }),
              icon: const Icon(Icons.arrow_upward, size: 17),
            ),
            IconButton(
              tooltip: strings.aiDown,
              onPressed: saving || i == members.length - 1
                  ? null
                  : () => setState(() {
                      members.insert(i + 1, members.removeAt(i));
                    }),
              icon: const Icon(Icons.arrow_downward, size: 17),
            ),
            IconButton(
              tooltip: strings.aiRemove,
              onPressed: saving || members.length == 1
                  ? null
                  : () => setState(() {
                      removed.add(members.removeAt(i));
                    }),
              icon: const Icon(Icons.close, size: 17),
            ),
          ],
        ),
        DropdownButtonFormField<String>(
          initialValue: m.provider,
          isExpanded: true,
          items: [
            for (final p in widget.providers)
              DropdownMenuItem<String>(
                value: p['id'],
                enabled: p['enabled'] == true,
                child: Text(
                  "${p['name']}  ·  ${p['protocol']}",
                  overflow: TextOverflow.ellipsis,
                ),
              ),
          ],
          onChanged: saving
              ? null
              : (id) {
                  if (id != null) {
                    setState(() {
                      m.provider = id;
                      m.model.clear();
                    });
                  }
                },
        ),
        TextField(
          enabled: !saving,
          controller: m.model,
          decoration: InputDecoration(
            hintText: strings.aiModel,
            suffixIcon: ids.isEmpty
                ? null
                : PopupMenuButton<String>(
                    enabled: !saving,
                    onSelected: (id) => m.model.text = id,
                    itemBuilder: (_) => [
                      for (final id in ids)
                        PopupMenuItem(value: id, child: Text(id)),
                    ],
                    icon: const Icon(Icons.expand_more),
                  ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => AdvancedEditDialog<bool>(
    title: widget.item == null ? strings.aiRouteAdd : strings.aiRouteEdit,
    active: widget.active,
    submit: submit,
    content: (saving) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        advancedTextField(strings.aiName, name, enabled: !saving),
        Wrap(
          spacing: 8,
          children: [
            for (final mode in ['priority', 'round_robin'])
              AckwrapChoice(
                label: mode == 'priority'
                    ? strings.aiPriority
                    : strings.aiRound,
                selected: strategy == mode,
                onPressed: () {
                  if (!saving) setState(() => strategy = mode);
                },
              ),
          ],
        ),
        Text(strings.aiTargetHint),
        for (final (i, m) in members.indexed) _member(m, i, saving),
        AckwrapActionButton(
          label: strings.aiAddTarget,
          icon: Icons.add,
          onPressed: saving || members.length >= 8
              ? null
              : () => setState(_add),
        ),
      ],
    ),
  );
}
