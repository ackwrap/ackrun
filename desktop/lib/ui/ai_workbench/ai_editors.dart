part of 'ai_workbench_page.dart';

double? _effectivePrice(_Row? spec, _Row? provider, String field) {
  for (final row in [spec, provider]) {
    final value = row?['${field}_price'] as num? ?? 0;
    if (value > 0 ||
        ((row?['price_fields'] as List?)?.contains(field) ?? false)) {
      return value.toDouble();
    }
  }
  return null;
}

String _priceText(_Row? row, String field) =>
    _effectivePrice(row, null, field)?.toString() ?? '';
String _priceLabel(double? value) => value == null ? '—' : 'USD $value';
List<String> _priceFields(
  TextEditingController input,
  TextEditingController output,
  TextEditingController read,
  TextEditingController write,
) => [
  if (input.text.trim().isNotEmpty) 'input',
  if (output.text.trim().isNotEmpty) 'output',
  if (read.text.trim().isNotEmpty) 'cache_read',
  if (write.text.trim().isNotEmpty) 'cache_write',
];

class _ProviderEditor extends StatefulWidget {
  const _ProviderEditor({
    this.item,
    required this.save,
    required this.active,
    required this.exitEditor,
    this.probeModels,
  });
  final Widget Function(_Row?, ValueChanged<_Row>) exitEditor;
  final _Row? item;
  final Future<bool> Function(_Row) save;
  final bool Function() active;
  final Future<_Row> Function(_Row body)? probeModels;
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
  late final input = TextEditingController(text: _priceText(old, 'input'));
  late final output = TextEditingController(text: _priceText(old, 'output'));
  late final cacheRead = TextEditingController(
    text: _priceText(old, 'cache_read'),
  );
  late final cacheWrite = TextEditingController(
    text: _priceText(old, 'cache_write'),
  );
  late final timeoutSec = TextEditingController(
    text: (old?['timeout_sec'] as num? ?? 0) > 0
        ? '${old!['timeout_sec']}'
        : '',
  );
  final keyText = TextEditingController();
  _Row? _newExit;
  late String protocol = old?['protocol'] ?? 'openai';
  bool get _hasAccounts =>
      old?['has_key'] == true || _rows(old?['accounts']).isNotEmpty;
  bool get _canChangeEndpoint =>
      !_hasAccounts ||
      (_rows(old?['accounts']).length == 1 &&
          _rows(old?['accounts']).first['kind'] == 'api_key');
  AiPresetCategory? _presetCategory;
  String? _selectedPresetId;
  AiProviderPreset? _selectedPreset;
  List<Map<String, Object?>>? _presetCatalog;
  bool _fetchingModels = false;
  bool _showAdvanced = false;
  List<String> _fetchedModels = const [];
  String? _fetchStatus;
  bool _fetchFailed = false;

  Future<void> _fetchAvailableModels() async {
    final probe = widget.probeModels;
    if (probe == null || _fetchingModels) return;
    final cleanUrl = address.text.trim().replaceFirst(RegExp(r'/+$'), '');
    final uri = Uri.tryParse(cleanUrl);
    if (uri == null ||
        uri.host.isEmpty ||
        !['http', 'https'].contains(uri.scheme)) {
      setState(() {
        _fetchFailed = true;
        _fetchStatus = strings.aiRequired;
      });
      return;
    }
    setState(() {
      _fetchingModels = true;
      _fetchStatus = null;
      _fetchFailed = false;
    });
    try {
      final useSaved =
          old != null &&
          cleanUrl == (old?['base_url'] ?? '') &&
          protocol == (old?['protocol'] ?? '') &&
          keyText.text.trim().isEmpty;
      final body = useSaved
          ? <String, dynamic>{'id': old!['id'], 'sync_models': true}
          : <String, dynamic>{
              'protocol': protocol,
              'base_url': cleanUrl,
              if (keyText.text.trim().isNotEmpty) 'api_key': keyText.text.trim(),
            };
      final result = await probe(body);
      if (!mounted) return;
      final ok = result['ok'] == true;
      final list = List<String>.from(result['models'] ?? const []);
      if (ok && list.isNotEmpty) {
        final merged = <String>[
          ...list,
          ...models.text
              .split('\n')
              .map((e) => e.trim())
              .where((e) => e.isNotEmpty && !list.contains(e)),
        ];
        final capped = merged.take(128).toList();
        setState(() {
          _fetchedModels = capped;
          models.text = capped.join('\n');
          _presetCatalog = enrichModelCatalogSpecs(
            capped,
            existing: _presetCatalog ?? const [],
          );
          _fetchFailed = false;
          _fetchStatus = strings.aiProviderFetchedCount(capped.length);
        });
      } else {
        setState(() {
          _fetchFailed = !ok;
          _fetchStatus = ok
              ? strings.aiDirectoryEmpty
              : strings.aiDirectoryFailed;
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _fetchFailed = true;
        _fetchStatus = advancedToolError(e);
      });
    } finally {
      if (mounted) setState(() => _fetchingModels = false);
    }
  }

  void _applyPreset(AiProviderPreset preset) {
    setState(() {
      _selectedPresetId = preset.id;
      _selectedPreset = preset;
      protocol = preset.protocol;
      name.text = preset.name;
      address.text = preset.baseUrl;
      models.text = preset.models.map((m) => m.id).join('\n');
      input.text = preset.defaultInputPrice > 0
          ? '${preset.defaultInputPrice}'
          : '';
      output.text = preset.defaultOutputPrice > 0
          ? '${preset.defaultOutputPrice}'
          : '';
      cacheRead.text = preset.defaultCacheReadPrice > 0
          ? '${preset.defaultCacheReadPrice}'
          : '';
      cacheWrite.text = preset.defaultCacheWritePrice > 0
          ? '${preset.defaultCacheWritePrice}'
          : '';
      _presetCatalog = [for (final m in preset.models) m.toSpecJson()];
    });
  }

  String _categoryLabel(AiPresetCategory? cat) => switch (cat) {
    null => strings.aiPresetAll,
    AiPresetCategory.international => strings.aiPresetInternational,
    AiPresetCategory.domestic => strings.aiPresetDomestic,
    AiPresetCategory.aggregator => strings.aiPresetAggregator,
    AiPresetCategory.local => strings.aiPresetLocal,
    AiPresetCategory.custom => strings.aiPresetCustom,
  };
  @override
  void dispose() {
    for (final c in [
      name,
      address,
      models,
      input,
      output,
      cacheRead,
      cacheWrite,
      timeoutSec,
      keyText,
    ]) {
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

  int timeoutValue() {
    final v = timeoutSec.text.trim();
    if (v.isEmpty) return 0;
    final parsed = int.tryParse(v);
    if (parsed == null || parsed < 0 || parsed > 1800) {
      throw ApiException(strings.aiRequired);
    }
    return parsed;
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
    if (!_localProviderAddress(address.text) &&
        ((_newExit?['mode'] == 'node' && _newExit?['node_uid'] == null) ||
            (_newExit?['mode'] == 'group' && _newExit?['group'] == null))) {
      throw ApiException(strings.aiExitUnavailable);
    }
    final finalModels = models.text
        .split('\n')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toSet()
        .take(128)
        .toList();
    final existingCatalog = <Map<String, Object?>>[
      if (old?['model_catalog'] is List)
        for (final item in (old!['model_catalog'] as List))
          if (item is Map) Map<String, Object?>.from(item),
      ...?_presetCatalog,
    ];
    final enrichedCatalog = enrichModelCatalogSpecs(
      finalModels,
      existing: existingCatalog,
    );
    return widget.save({
      'action': 'provider',
      if (_newExit != null && !_localProviderAddress(address.text))
        'network_exit': _newExit,
      if ((!_hasAccounts ||
              uri.toString().replaceFirst(RegExp(r'/+$'), '') !=
                  old?['base_url'] ||
              protocol != old?['protocol']) &&
          keyText.text.trim().isNotEmpty)
        'api_key': keyText.text.trim(),
      'provider': {
        if (old != null) 'id': old!['id'],
        if (enrichedCatalog.isNotEmpty) 'model_catalog': enrichedCatalog,
        'name': name.text.trim(),
        'protocol': protocol,
        'base_url': uri.toString(),
        'enabled': old?['enabled'] ?? true,
        'price_fields': _priceFields(input, output, cacheRead, cacheWrite),
        'input_price': price(input),
        'output_price': price(output),
        'cache_read_price': price(cacheRead),
        'cache_write_price': price(cacheWrite),
        'timeout_sec': timeoutValue(),
        'models': finalModels,
      },
    });
  }

  @override
  Widget build(BuildContext context) => AdvancedEditDialog<bool>(
    actionSize: AckwrapButtonSize.field,
    title: old == null ? strings.aiProviderAdd : strings.aiProviderEdit,
    active: widget.active,
    submit: submit,
    content: (saving) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        if (old == null) ...[
          Text(
            strings.aiPresetTitle,
            style: Theme.of(context).textTheme.bodySmall,
          ),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final cat in <AiPresetCategory?>[
                null,
                ...AiPresetCategory.values,
              ])
                AckwrapChoice(
                  key: ValueKey('ai-preset-cat-${cat?.name ?? 'all'}'),
                  label: _categoryLabel(cat),
                  selected: _presetCategory == cat,
                  onPressed: () {
                    if (!saving) setState(() => _presetCategory = cat);
                  },
                ),
            ],
          ),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 140),
            child: SingleChildScrollView(
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final preset in kAiProviderPresets.where(
                    (p) =>
                        _presetCategory == null ||
                        p.category == _presetCategory,
                  ))
                    AckwrapChoice(
                      key: ValueKey('ai-preset-${preset.id}'),
                      label: preset.name,
                      selected: _selectedPresetId == preset.id,
                      onPressed: () {
                        if (!saving) _applyPreset(preset);
                      },
                    ),
                ],
              ),
            ),
          ),
          const Divider(height: 1),
        ],
        advancedTextField(strings.aiName, name, enabled: !saving),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final mode in ['openai', 'anthropic', 'gemini'])
              AckwrapChoice(
                label: switch (mode) {
                  'openai' => strings.aiOpen,
                  'anthropic' => 'Anthropic',
                  _ => strings.aiGemini,
                },
                selected: mode == protocol,
                onPressed: () {
                  if (!saving && _canChangeEndpoint && protocol != mode) {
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
        if (_selectedPreset != null &&
            (_selectedPreset!.recommendedAccountKind.isNotEmpty ||
                _selectedPreset!.hasUrlPlaceholder))
          AckwrapNotice(
            key: const ValueKey('ai-preset-cloud-hint'),
            message: [
              if (_selectedPreset!.hasUrlPlaceholder)
                strings.aiCloudUrlPlaceholderHint,
              if (_selectedPreset!.recommendedAccountKind.isNotEmpty)
                strings.aiCloudAccountSetupHint(
                  _accountKindLabel(_selectedPreset!.recommendedAccountKind),
                ),
            ].join(' '),
          ),
        advancedTextField(
          strings.aiAddress,
          address,
          key: const ValueKey('ai-url'),
          hint: switch (protocol) {
            'openai' => 'https://api.openai.com/v1',
            'anthropic' => 'https://api.anthropic.com/v1',
            _ => 'https://generativelanguage.googleapis.com/v1beta',
          },
          enabled: !saving && _canChangeEndpoint,
        ),
        ValueListenableBuilder<TextEditingValue>(
          valueListenable: address,
          builder: (context, value, _) => _localProviderAddress(value.text)
              ? Text(
                  strings.aiExitLocal,
                  key: const ValueKey('ai-editor-local'),
                )
              : AbsorbPointer(
                  key: const ValueKey('ai-editor-exit'),
                  absorbing: saving,
                  child: widget.exitEditor(
                    _newExit ?? old?['network_exit'],
                    (choice) => _newExit = choice,
                  ),
                ),
        ),
        if (_hasAccounts)
          Text(
            _canChangeEndpoint
                ? strings.aiAccountEndpoint
                : strings.aiAccountsManage,
            style: Theme.of(context).textTheme.bodySmall,
          ),
        if (_canChangeEndpoint)
          ValueListenableBuilder<TextEditingValue>(
            valueListenable: address,
            builder: (_, value, child) {
              final changed =
                  value.text.trim().replaceFirst(RegExp(r'/+$'), '') !=
                      old?['base_url'] ||
                  protocol != old?['protocol'];
              if (_hasAccounts && !changed) return const SizedBox.shrink();
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 6,
                children: [
                  advancedTextField(
                    strings.aiKey,
                    keyText,
                    key: const ValueKey('ai-secret'),
                    enabled: !saving,
                    secret: true,
                  ),
                  if (!_hasAccounts && _openRouter(protocol, value.text))
                    Text(
                      strings.aiAuthOptional,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                ],
              );
            },
          ),
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            border: Border.all(color: AckwrapTokens.of(context).line),
            borderRadius: BorderRadius.circular(
              AckwrapTokens.of(context).radiusSmall,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 8,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    strings.aiProviderAutoFetchHint,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  if (widget.probeModels != null)
                    _aiAction(
                      key: const ValueKey('ai-provider-fetch-models'),
                      label: _fetchingModels
                          ? strings.aiProviderFetchingModels
                          : strings.aiProviderFetchModels,
                      icon: Icons.cloud_download_outlined,
                      onPressed: saving || _fetchingModels
                          ? null
                          : _fetchAvailableModels,
                    ),
                ],
              ),
              if (_fetchStatus != null)
                AckwrapNotice(message: _fetchStatus!, isError: _fetchFailed),
              if (_fetchedModels.isNotEmpty)
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final m in _fetchedModels.take(8)) _tag(context, m),
                    if (_fetchedModels.length > 8)
                      _tag(context, '+${_fetchedModels.length - 8}'),
                  ],
                ),
            ],
          ),
        ),
        Align(
          alignment: Alignment.centerLeft,
          child: _aiAction(
            key: const ValueKey('ai-provider-advanced-toggle'),
            label: strings.aiProviderAdvancedToggle,
            icon: _showAdvanced
                ? Icons.expand_less_rounded
                : Icons.expand_more_rounded,
            variant: AckwrapButtonVariant.ghost,
            onPressed: saving
                ? null
                : () => setState(() => _showAdvanced = !_showAdvanced),
          ),
        ),
        if (_showAdvanced) ...[
          Text(
            strings.aiProviderManualModelsHint,
            style: Theme.of(context).textTheme.bodySmall,
          ),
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
          AckwrapFormColumns(
            columns: 2,
            children: [
              advancedTextField(
                strings.aiPriceCacheRead,
                cacheRead,
                enabled: !saving,
              ),
              advancedTextField(
                strings.aiPriceCacheWrite,
                cacheWrite,
                enabled: !saving,
              ),
            ],
          ),
          advancedTextField(
            strings.aiTimeoutSec,
            timeoutSec,
            enabled: !saving,
            keyboardType: TextInputType.number,
          ),
          Text(
            strings.aiPriceHint,
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ],
    ),
  );
}

class _ModelSpecEditor extends StatefulWidget {
  const _ModelSpecEditor({
    required this.providerId,
    required this.modelId,
    this.spec,
    required this.save,
    required this.active,
  });
  final String providerId;
  final String modelId;
  final _Row? spec;
  final Future<bool> Function(_Row) save;
  final bool Function() active;

  @override
  State<_ModelSpecEditor> createState() => _ModelSpecEditorState();
}

class _ModelSpecEditorState extends State<_ModelSpecEditor> {
  _Row? get s => widget.spec;
  late final alias = TextEditingController(text: s?['alias'] as String? ?? '');
  late String apiFormat = (s?['api_format'] as String? ?? '').trim();
  late final contextWindow = TextEditingController(
    text: (s?['context_window'] as num? ?? 0) > 0
        ? '${s!['context_window']}'
        : '',
  );
  late final inPrice = TextEditingController(text: _priceText(s, 'input'));
  late final outPrice = TextEditingController(text: _priceText(s, 'output'));
  late final cacheRead = TextEditingController(
    text: _priceText(s, 'cache_read'),
  );
  late final cacheWrite = TextEditingController(
    text: _priceText(s, 'cache_write'),
  );
  late bool supportsTools = s?['supports_tools'] == true;
  late bool supportsVision = s?['supports_vision'] == true;
  late bool supportsReasoning = s?['supports_reasoning'] == true;
  late bool disabled = s?['disabled'] == true;

  @override
  void dispose() {
    for (final c in [
      alias,
      contextWindow,
      inPrice,
      outPrice,
      cacheRead,
      cacheWrite,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  double _num(TextEditingController c) {
    final v = c.text.trim();
    if (v.isEmpty) return 0;
    final n = double.tryParse(v);
    if (n == null || !n.isFinite || n < 0) {
      throw ApiException(strings.aiRequired);
    }
    return n;
  }

  Future<bool> _submit() {
    final ctxText = contextWindow.text.trim();
    final ctxVal = ctxText.isEmpty ? 0 : int.tryParse(ctxText);
    if (ctxVal == null || ctxVal < 0) {
      throw ApiException(strings.aiRequired);
    }
    return widget.save({
      'action': 'model_spec',
      'id': widget.providerId,
      'model_spec': {
        'id': widget.modelId,
        'alias': alias.text.trim(),
        if (apiFormat.isNotEmpty) 'api_format': apiFormat,
        'context_window': ctxVal,
        'supports_tools': supportsTools,
        'supports_vision': supportsVision,
        'supports_reasoning': supportsReasoning,
        'price_fields': _priceFields(inPrice, outPrice, cacheRead, cacheWrite),
        'input_price': _num(inPrice),
        'output_price': _num(outPrice),
        'cache_read_price': _num(cacheRead),
        'cache_write_price': _num(cacheWrite),
        'disabled': disabled,
      },
    });
  }

  @override
  Widget build(BuildContext context) => AdvancedEditDialog<bool>(
    actionSize: AckwrapButtonSize.field,
    title: '${strings.aiModelSpecEdit} · ${widget.modelId}',
    active: widget.active,
    submit: _submit,
    content: (saving) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 10,
      children: [
        advancedTextField(strings.aiModelAlias, alias, enabled: !saving),
        Text(
          strings.aiModelApiFormat,
          style: Theme.of(context).textTheme.bodySmall,
        ),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final fmt in const [
              ('', 'auto'),
              ('chat', 'Chat'),
              ('responses', 'Responses'),
              ('messages', 'Messages'),
              ('gemini', 'Gemini'),
            ])
              AckwrapChoice(
                key: ValueKey(
                  'ai-model-format-${fmt.$1.isEmpty ? 'auto' : fmt.$1}',
                ),
                label: fmt.$1.isEmpty ? strings.aiModelApiFormatAuto : fmt.$2,
                selected: apiFormat == fmt.$1,
                onPressed: () {
                  if (!saving) setState(() => apiFormat = fmt.$1);
                },
              ),
          ],
        ),
        Text(strings.aiPriceHint, style: Theme.of(context).textTheme.bodySmall),
        advancedTextField(
          strings.aiModelContext,
          contextWindow,
          enabled: !saving,
          keyboardType: TextInputType.number,
        ),
        AckwrapFormColumns(
          columns: 2,
          children: [
            advancedTextField(strings.aiPriceIn, inPrice, enabled: !saving),
            advancedTextField(strings.aiPriceOut, outPrice, enabled: !saving),
          ],
        ),
        AckwrapFormColumns(
          columns: 2,
          children: [
            advancedTextField(
              strings.aiPriceCacheRead,
              cacheRead,
              enabled: !saving,
            ),
            advancedTextField(
              strings.aiPriceCacheWrite,
              cacheWrite,
              enabled: !saving,
            ),
          ],
        ),
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          value: supportsTools,
          onChanged: saving
              ? null
              : (v) => setState(() => supportsTools = v == true),
          title: Text(strings.aiModelTools),
        ),
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          value: supportsVision,
          onChanged: saving
              ? null
              : (v) => setState(() => supportsVision = v == true),
          title: Text(strings.aiModelVision),
        ),
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          value: supportsReasoning,
          onChanged: saving
              ? null
              : (v) => setState(() => supportsReasoning = v == true),
          title: Text(strings.aiModelReasoning),
        ),
        ackwrapSwitch(
          context,
          value: disabled,
          onChanged: saving ? null : (v) => setState(() => disabled = v),
          title: Text(strings.aiModelDisabled),
        ),
      ],
    ),
  );
}

class _RouteEditor extends StatefulWidget {
  const _RouteEditor({
    this.item,
    required this.providers,
    required this.routes,
    required this.save,
    required this.active,
  });
  final _Row? item;
  final List<_Row> providers;
  final List<_Row> routes;
  final Future<bool> Function(_Row) save;
  final bool Function() active;
  @override
  State<_RouteEditor> createState() => _RouteEditorState();
}

class _Member {
  _Member({
    this.isNested = false,
    this.provider = '',
    this.routeId = '',
    String model = '',
    int weight = 1,
  }) : model = TextEditingController(text: model),
       weight = TextEditingController(text: '${weight < 1 ? 1 : weight}');
  bool isNested;
  String provider;
  String routeId;
  final TextEditingController model;
  final TextEditingController weight;
}

class _RouteEditorState extends State<_RouteEditor> {
  static const _strategies = [
    'priority',
    'round_robin',
    'weighted',
    'cost',
    'latency',
    'sticky',
    'quota',
    'context',
  ];

  late final name = TextEditingController(text: widget.item?['name']);
  late String strategy = widget.item?['strategy'] ?? 'priority';
  late final members = [
    for (final m in _rows(widget.item?['members']))
      _Member(
        isNested: (m['route'] as String? ?? '').isNotEmpty,
        provider: (m['provider'] as String?) ?? '',
        routeId: (m['route'] as String?) ?? '',
        model: (m['model'] as String?) ?? '',
        weight: (m['weight'] as num? ?? 1).toInt(),
      ),
  ];
  final removed = <_Member>[];

  List<_Row> get _nestableRoutes =>
      widget.routes.where((r) => r['id'] != widget.item?['id']).toList();

  @override
  void initState() {
    super.initState();
    if (members.isEmpty) _add();
  }

  void _add({bool nested = false}) {
    if (nested && _nestableRoutes.isNotEmpty) {
      members.add(
        _Member(isNested: true, routeId: _nestableRoutes.first['id']),
      );
      return;
    }
    final p = widget.providers.where((p) => p['enabled'] == true).firstOrNull;
    if (p != null) {
      members.add(_Member(provider: p['id']));
    } else if (_nestableRoutes.isNotEmpty) {
      members.add(
        _Member(isNested: true, routeId: _nestableRoutes.first['id']),
      );
    }
  }

  @override
  void dispose() {
    name.dispose();
    for (final m in [...members, ...removed]) {
      m.model.dispose();
      m.weight.dispose();
    }
    super.dispose();
  }

  Future<bool> submit() async {
    if (name.text.trim().isEmpty ||
        members.isEmpty ||
        members.any(
          (m) => m.isNested
              ? m.routeId.trim().isEmpty
              : (m.provider.trim().isEmpty || m.model.text.trim().isEmpty),
        )) {
      throw ApiException(strings.aiRequired);
    }
    final memberPayloads = <Map<String, Object?>>[];
    for (final m in members) {
      final w = int.tryParse(m.weight.text.trim()) ?? 1;
      if (w < 1 || w > 1000) throw ApiException(strings.aiRequired);
      if (m.isNested) {
        memberPayloads.add({'route': m.routeId, 'weight': w});
      } else {
        memberPayloads.add({
          'provider': m.provider,
          'model': m.model.text.trim(),
          'weight': w,
        });
      }
    }
    return widget.save({
      'action': 'route',
      'route': {
        if (widget.item != null) 'id': widget.item!['id'],
        'name': name.text.trim(),
        'strategy': strategy,
        'members': memberPayloads,
      },
    });
  }

  String _strategyLabel(String s) => switch (s) {
    'priority' => strings.aiPriority,
    'round_robin' => strings.aiRound,
    'weighted' => strings.aiStrategyWeighted,
    'cost' => strings.aiStrategyCost,
    'latency' => strings.aiStrategyLatency,
    'sticky' => strings.aiStrategySticky,
    'quota' => strings.aiStrategyQuota,
    'context' => strings.aiStrategyContext,
    _ => s,
  };

  Widget _member(_Member m, int i, bool saving) {
    final nestable = _nestableRoutes;
    final provider = widget.providers
        .where((p) => p['id'] == m.provider)
        .firstOrNull;
    final ids = List<String>.from(provider?['models'] ?? []);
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
        if (nestable.isNotEmpty)
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              AckwrapChoice(
                key: ValueKey('ai-member-kind-provider-$i'),
                label: strings.aiMemberProvider,
                selected: !m.isNested,
                onPressed: () {
                  if (saving || !m.isNested) return;
                  final p = widget.providers
                      .where((p) => p['enabled'] == true)
                      .firstOrNull;
                  if (p == null) return;
                  setState(() {
                    m.isNested = false;
                    m.provider = p['id'];
                    m.routeId = '';
                    m.model.clear();
                  });
                },
              ),
              AckwrapChoice(
                key: ValueKey('ai-member-kind-route-$i'),
                label: strings.aiMemberNestedRoute,
                selected: m.isNested,
                onPressed: () {
                  if (saving || m.isNested) return;
                  setState(() {
                    m.isNested = true;
                    m.routeId = nestable.first['id'];
                    m.provider = '';
                    m.model.clear();
                  });
                },
              ),
            ],
          ),
        if (m.isNested)
          _aiSelect(
            key: ValueKey('ai-member-route-dropdown-$i'),
            value: nestable.any((r) => r['id'] == m.routeId)
                ? m.routeId
                : (nestable.isNotEmpty ? nestable.first['id'] : null),
            items: [
              for (final r in nestable)
                DropdownMenuItem<String>(
                  value: r['id'],
                  child: Text(
                    "${r['name']}  ·  ${_strategyLabel(r['strategy'] ?? 'priority')}",
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
            onChanged: saving
                ? null
                : (id) {
                    if (id != null) setState(() => m.routeId = id);
                  },
          )
        else ...[
          _aiSelect(
            value: provider != null ? m.provider : null,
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
              suffixIcon: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: strings.aiPickerTitle,
                    onPressed: saving || m.provider.isEmpty
                        ? null
                        : () async {
                            final picked = await showAiModelPicker(
                              context,
                              providers: widget.providers,
                              routes: const [],
                              allowRoutes: false,
                              allowCustom: true,
                              filterProviderId: m.provider,
                              initialValue: m.model.text.trim(),
                            );
                            if (picked != null) {
                              setState(() => m.model.text = picked.modelId);
                            }
                          },
                    icon: const Icon(Icons.search_rounded, size: 18),
                  ),
                  if (ids.isNotEmpty)
                    PopupMenuButton<String>(
                      enabled: !saving,
                      onSelected: (id) => m.model.text = id,
                      itemBuilder: (_) => [
                        for (final id in ids)
                          PopupMenuItem(value: id, child: Text(id)),
                      ],
                      icon: const Icon(Icons.expand_more),
                    ),
                ],
              ),
            ),
          ),
        ],
        if (strategy == 'weighted')
          advancedTextField(
            strings.aiWeight,
            m.weight,
            enabled: !saving,
            keyboardType: TextInputType.number,
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => AdvancedEditDialog<bool>(
    actionSize: AckwrapButtonSize.field,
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
          runSpacing: 8,
          children: [
            for (final mode in _strategies)
              AckwrapChoice(
                label: _strategyLabel(mode),
                selected: strategy == mode,
                onPressed: () {
                  if (!saving) setState(() => strategy = mode);
                },
              ),
          ],
        ),
        Text(strings.aiTargetHint),
        for (final (i, m) in members.indexed) _member(m, i, saving),
        _aiAction(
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
