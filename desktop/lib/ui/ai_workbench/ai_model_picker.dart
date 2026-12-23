part of 'ai_workbench_page.dart';

/// Unified model/route selection value returned by [showAiModelPicker].
class AiModelSelection {
  const AiModelSelection({
    required this.modelId,
    this.providerId,
    this.providerName,
    this.routeId,
    this.routeName,
    this.isCustom = false,
  });

  final String modelId;
  final String? providerId;
  final String? providerName;
  final String? routeId;
  final String? routeName;
  final bool isCustom;

  bool get isRoute => routeId != null && routeId!.isNotEmpty;

  String get displayLabel {
    if (isRoute) return routeName ?? routeId!;
    if (providerName != null && providerName!.isNotEmpty) {
      return '$modelId · $providerName';
    }
    return modelId;
  }

  /// Key used for favorites and recent usage lists.
  String get uniqueKey =>
      isRoute ? 'route:$routeId' : '${providerId ?? 'custom'}:$modelId';
}

bool _isRouteEnabled(
  List<_Row> routes,
  List<_Row> providers,
  _Row routeItem, [
  Set<String>? seen,
]) {
  final visited = seen ?? <String>{};
  final id = routeItem['id'] as String? ?? '';
  if (id.isNotEmpty && !visited.add(id)) return false;
  final members = _rows(routeItem['members']);
  if (members.isEmpty) return false;
  return members.every((m) {
    final childRouteId = m['route'] as String? ?? '';
    if (childRouteId.isNotEmpty) {
      final child = routes.where((r) => r['id'] == childRouteId).firstOrNull;
      return child != null &&
          _isRouteEnabled(routes, providers, child, {...visited});
    }
    return providers.any(
      (p) => p['id'] == m['provider'] && p['enabled'] == true,
    );
  });
}

enum _ModelPickerSort { grouped, cheapest, largestContext }

class AiModelPickerTrigger extends StatelessWidget {
  const AiModelPickerTrigger({
    super.key,
    required this.label,
    required this.onTap,
    this.placeholder = '',
    this.enabled = true,
    this.compact = false,
  });

  final String label;
  final String placeholder;
  final VoidCallback? onTap;
  final bool enabled;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final effectiveText = label.trim().isEmpty ? placeholder : label.trim();
    final isPlaceholder = label.trim().isEmpty;
    if (compact) {
      final border = t.dark
          ? t.fieldBorder.copyWith(borderSide: BorderSide.none)
          : t.fieldBorder;
      return Tooltip(
        message: effectiveText,
        excludeFromSemantics: true,
        child: OutlinedButton(
          onPressed: enabled ? onTap : null,
          style: ackwrapButtonStyle(context, size: AckwrapButtonSize.field)
              .copyWith(
                alignment: AlignmentDirectional.centerStart,
                shape: WidgetStatePropertyAll(
                  RoundedRectangleBorder(borderRadius: border.borderRadius),
                ),
                padding: const WidgetStatePropertyAll(_aiFieldPadding),
                side: WidgetStateProperty.resolveWith((states) {
                  if (states.contains(WidgetState.focused)) {
                    return BorderSide(color: t.accent);
                  }
                  if (states.contains(WidgetState.hovered)) {
                    return BorderSide(color: t.accentBorder);
                  }
                  return border.borderSide;
                }),
              ),
          child: Row(
            spacing: 8,
            children: [
              Icon(
                Icons.view_in_ar_outlined,
                size: 16,
                color: !enabled
                    ? t.disabled
                    : isPlaceholder
                    ? t.secondary
                    : t.accent,
              ),
              Expanded(
                child: Text(
                  effectiveText,
                  overflow: TextOverflow.ellipsis,
                  maxLines: 1,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: !enabled
                        ? t.disabled
                        : isPlaceholder
                        ? t.secondary
                        : t.text,
                  ),
                ),
              ),
              const Icon(Icons.keyboard_arrow_down_rounded, size: 16),
            ],
          ),
        ),
      );
    }
    return InkWell(
      borderRadius: BorderRadius.circular(t.radiusSmall),
      onTap: enabled ? onTap : null,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          border: Border.all(color: t.line),
          borderRadius: BorderRadius.circular(t.radiusSmall),
          color: t.panelInset(context),
        ),
        child: Row(
          children: [
            Icon(
              Icons.view_in_ar_outlined,
              size: 16,
              color: isPlaceholder ? t.secondary : t.accent,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                effectiveText,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodyMedium
                    ?.copyWith(color: isPlaceholder ? t.secondary : null),
              ),
            ),
            const SizedBox(width: 4),
            Icon(Icons.arrow_drop_down_rounded, size: 18, color: t.secondary),
          ],
        ),
      ),
    );
  }
}

Future<AiModelSelection?> showAiModelPicker(
  BuildContext context, {
  required List<Map<String, dynamic>> providers,
  required List<Map<String, dynamic>> routes,
  Map<String, Map<String, dynamic>> providerTests = const {},
  Set<String> favorites = const {},
  List<String> recentKeys = const [],
  ValueChanged<String>? onToggleFavorite,
  bool allowRoutes = true,
  bool allowCustom = true,
  String? filterProviderId,
  String? initialValue,
  String? title,
}) => _showAiDialog<AiModelSelection>(
  context: context,
  builder: (_) => _AiModelPickerDialog(
    providers: providers,
    routes: routes,
    providerTests: providerTests,
    favorites: favorites,
    recentKeys: recentKeys,
    onToggleFavorite: onToggleFavorite,
    allowRoutes: allowRoutes,
    allowCustom: allowCustom,
    filterProviderId: filterProviderId,
    initialValue: initialValue,
    title: title,
  ),
);

class _PickerModelEntry {
  const _PickerModelEntry({
    required this.provider,
    required this.modelId,
    this.spec,
    this.probe,
  });

  final _Row provider;
  final String modelId;
  final _Row? spec;
  final _Row? probe;

  String get providerId => provider['id'] as String? ?? '';
  String get providerName => provider['name'] as String? ?? '';
  String get protocol => provider['protocol'] as String? ?? 'openai';
  bool get providerEnabled => provider['enabled'] == true;
  bool get disabled => spec?['disabled'] == true || !providerEnabled;
  String get alias => spec?['alias'] as String? ?? '';
  int get contextWindow => (spec?['context_window'] as num? ?? 0).toInt();
  bool get supportsTools => spec?['supports_tools'] == true;
  bool get supportsVision => spec?['supports_vision'] == true;
  bool get supportsReasoning => spec?['supports_reasoning'] == true;

  double? get inputPrice => _effectivePrice(spec, provider, 'input');
  double? get outputPrice => _effectivePrice(spec, provider, 'output');
  double? get cacheReadPrice => _effectivePrice(spec, provider, 'cache_read');
  double get sortCost => inputPrice == null || outputPrice == null
      ? double.infinity
      : inputPrice! + outputPrice!;

  int get latencyMs => (probe?['latency_ms'] as num? ?? 0).toInt();
  bool get probeOk => probe?['ok'] == true;
  String get uniqueKey => '$providerId:$modelId';

  AiModelSelection toSelection() => AiModelSelection(
    modelId: modelId,
    providerId: providerId,
    providerName: providerName,
  );
}

class _AiModelPickerDialog extends StatefulWidget {
  const _AiModelPickerDialog({
    required this.providers,
    required this.routes,
    required this.providerTests,
    required this.favorites,
    required this.recentKeys,
    required this.onToggleFavorite,
    required this.allowRoutes,
    required this.allowCustom,
    required this.filterProviderId,
    required this.initialValue,
    required this.title,
  });

  final List<_Row> providers;
  final List<_Row> routes;
  final Map<String, _Row> providerTests;
  final Set<String> favorites;
  final List<String> recentKeys;
  final ValueChanged<String>? onToggleFavorite;
  final bool allowRoutes;
  final bool allowCustom;
  final String? filterProviderId;
  final String? initialValue;
  final String? title;

  @override
  State<_AiModelPickerDialog> createState() => _AiModelPickerDialogState();
}

class _AiModelPickerDialogState extends State<_AiModelPickerDialog> {
  final _search = TextEditingController();
  late final Set<String> _favorites = Set<String>.from(widget.favorites);
  bool _onlyFavorites = false;
  bool _onlyTools = false;
  bool _onlyVision = false;
  bool _onlyReasoning = false;
  bool _onlyRoutes = false;
  _ModelPickerSort _sort = _ModelPickerSort.grouped;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  List<_PickerModelEntry> _allEntries() {
    final list = <_PickerModelEntry>[];
    for (final p in widget.providers) {
      if (widget.filterProviderId != null &&
          p['id'] != widget.filterProviderId) {
        continue;
      }
      final specs = <String, _Row>{};
      for (final s in _rows(p['model_catalog'])) {
        final sid = s['id'] as String? ?? '';
        if (sid.isNotEmpty) specs[sid] = s;
      }
      final seen = <String>{};
      for (final id in List<String>.from(p['models'] ?? [])) {
        if (seen.add(id)) {
          list.add(
            _PickerModelEntry(
              provider: p,
              modelId: id,
              spec: specs[id],
              probe: widget.providerTests[p['id']],
            ),
          );
        }
      }
    }
    return list;
  }

  void _toggleFav(String key) {
    setState(() {
      if (!_favorites.add(key)) _favorites.remove(key);
    });
    widget.onToggleFavorite?.call(key);
  }

  String _formatCtx(int ctx) {
    if (ctx <= 0) return '';
    if (ctx >= 1000000) return '${(ctx / 1000000).toStringAsFixed(1)}M ctx';
    if (ctx >= 1000) return '${(ctx / 1000).round()}K ctx';
    return '$ctx ctx';
  }

  String _formatPrice(double? inP, double? outP, double? cacheP) {
    if (inP == null && outP == null && cacheP == null) return '';
    final base = '${_priceLabel(inP)} / ${_priceLabel(outP)}';
    return cacheP == null ? base : '$base · C ${_priceLabel(cacheP)}';
  }

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final q = _search.text.trim().toLowerCase();
    final all = _allEntries();

    final matchingRoutes =
        !widget.allowRoutes || widget.filterProviderId != null
        ? const <_Row>[]
        : widget.routes.where((r) {
            final key = 'route:${r['id']}';
            if (_onlyFavorites && !_favorites.contains(key)) return false;
            if (q.isEmpty) return true;
            return (r['name'] ?? '').toString().toLowerCase().contains(q) ||
                (r['strategy'] ?? '').toString().toLowerCase().contains(q);
          }).toList();

    final matchingModels = _onlyRoutes
        ? <_PickerModelEntry>[]
        : all.where((e) {
            if (_onlyFavorites && !_favorites.contains(e.uniqueKey)) {
              return false;
            }
            if (_onlyTools && !e.supportsTools) return false;
            if (_onlyVision && !e.supportsVision) return false;
            if (_onlyReasoning && !e.supportsReasoning) return false;
            if (q.isEmpty) return true;
            return e.modelId.toLowerCase().contains(q) ||
                e.alias.toLowerCase().contains(q) ||
                e.providerName.toLowerCase().contains(q) ||
                e.protocol.toLowerCase().contains(q);
          }).toList();

    if (_sort == _ModelPickerSort.cheapest) {
      matchingModels.sort((a, b) => a.sortCost.compareTo(b.sortCost));
    } else if (_sort == _ModelPickerSort.largestContext) {
      matchingModels.sort((a, b) => b.contextWindow.compareTo(a.contextWindow));
    }

    final recentEntries = <Widget>[];
    if (q.isEmpty && !_onlyFavorites) {
      for (final key in widget.recentKeys) {
        final route = matchingRoutes
            .where((r) => 'route:${r['id']}' == key)
            .firstOrNull;
        final model = matchingModels
            .where((m) => !m.disabled && m.uniqueKey == key)
            .firstOrNull;
        if (route != null) {
          recentEntries.add(_routeTile(context, route, t, recent: true));
        }
        if (model != null) {
          recentEntries.add(_modelTile(context, model, t, recent: true));
        }
        if (recentEntries.length >= 4) break;
      }
    }

    final grouped = <String, List<_PickerModelEntry>>{};
    for (final e in matchingModels) {
      (grouped[e.providerName] ??= []).add(e);
    }

    final rawQuery = _search.text.trim();
    final exactModelMatch =
        rawQuery.isNotEmpty &&
        matchingModels.any(
          (e) => e.modelId.toLowerCase() == rawQuery.toLowerCase(),
        );

    return AlertDialog(
      title: Text(widget.title ?? strings.aiPickerTitle),
      content: SizedBox(
        width: 640,
        height: 520,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 10,
          children: [
            TextField(
              key: const ValueKey('ai-model-picker-search'),
              controller: _search,
              autofocus: true,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search_rounded),
                hintText: strings.aiPickerSearchHint,
                suffixIcon: rawQuery.isEmpty
                    ? null
                    : IconButton(
                        onPressed: () {
                          _search.clear();
                          setState(() {});
                        },
                        icon: const Icon(Icons.close_rounded, size: 18),
                      ),
              ),
            ),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                AckwrapChoice(
                  key: const ValueKey('ai-picker-filter-fav'),
                  label: strings.aiPickerFavorites,
                  selected: _onlyFavorites,
                  onPressed: () =>
                      setState(() => _onlyFavorites = !_onlyFavorites),
                ),
                if (widget.allowRoutes && widget.filterProviderId == null)
                  AckwrapChoice(
                    key: const ValueKey('ai-picker-filter-routes'),
                    label: strings.aiRouting,
                    selected: _onlyRoutes,
                    onPressed: () => setState(() => _onlyRoutes = !_onlyRoutes),
                  ),
                AckwrapChoice(
                  key: const ValueKey('ai-picker-filter-tools'),
                  label: strings.aiModelTools,
                  selected: _onlyTools,
                  onPressed: () => setState(() => _onlyTools = !_onlyTools),
                ),
                AckwrapChoice(
                  key: const ValueKey('ai-picker-filter-vision'),
                  label: strings.aiModelVision,
                  selected: _onlyVision,
                  onPressed: () => setState(() => _onlyVision = !_onlyVision),
                ),
                AckwrapChoice(
                  key: const ValueKey('ai-picker-filter-reasoning'),
                  label: strings.aiModelReasoning,
                  selected: _onlyReasoning,
                  onPressed: () =>
                      setState(() => _onlyReasoning = !_onlyReasoning),
                ),
                AckwrapChoice(
                  label: strings.aiPickerSortPrice,
                  selected: _sort == _ModelPickerSort.cheapest,
                  onPressed: () => setState(
                    () => _sort = _sort == _ModelPickerSort.cheapest
                        ? _ModelPickerSort.grouped
                        : _ModelPickerSort.cheapest,
                  ),
                ),
                AckwrapChoice(
                  label: strings.aiPickerSortContext,
                  selected: _sort == _ModelPickerSort.largestContext,
                  onPressed: () => setState(
                    () => _sort = _sort == _ModelPickerSort.largestContext
                        ? _ModelPickerSort.grouped
                        : _ModelPickerSort.largestContext,
                  ),
                ),
              ],
            ),
            const Divider(height: 1),
            Expanded(
              child: ListView(
                children: [
                  if (widget.allowCustom &&
                      rawQuery.isNotEmpty &&
                      !exactModelMatch)
                    ListTile(
                      key: const ValueKey('ai-picker-use-custom'),
                      leading: Icon(Icons.edit_note_rounded, color: t.accent),
                      title: Text(strings.aiPickerUseCustom(rawQuery)),
                      onTap: () => Navigator.pop(
                        context,
                        AiModelSelection(modelId: rawQuery, isCustom: true),
                      ),
                    ),
                  if (matchingRoutes.isNotEmpty) ...[
                    _sectionHeader(context, strings.aiRouting, t),
                    for (final r in matchingRoutes) _routeTile(context, r, t),
                  ],
                  if (recentEntries.isNotEmpty) ...[
                    _sectionHeader(context, strings.aiPickerRecent, t),
                    ...recentEntries,
                  ],
                  if (_sort == _ModelPickerSort.grouped)
                    for (final entry in grouped.entries) ...[
                      _sectionHeader(context, entry.key, t),
                      for (final e in entry.value) _modelTile(context, e, t),
                    ]
                  else
                    for (final e in matchingModels) _modelTile(context, e, t),
                  if (matchingRoutes.isEmpty &&
                      matchingModels.isEmpty &&
                      rawQuery.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 32),
                      child: Center(child: Text(strings.aiNoSavedModels)),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(strings.aiCancel),
        ),
      ],
    );
  }

  Widget _sectionHeader(BuildContext context, String label, AckwrapTokens t) =>
      Padding(
        padding: const EdgeInsets.fromLTRB(4, 10, 4, 4),
        child: Text(
          label,
          style: Theme.of(context).textTheme.labelMedium
              ?.copyWith(color: t.secondary, fontWeight: FontWeight.w600),
        ),
      );

  Widget _routeTile(
    BuildContext context,
    _Row r,
    AckwrapTokens t, {
    bool recent = false,
  }) {
    final id = r['id'] as String? ?? '';
    final name = r['name'] as String? ?? '';
    final key = 'route:$id';
    final fav = _favorites.contains(key);
    final members = _rows(r['members']);
    final selected = widget.initialValue == key || widget.initialValue == id;
    final enabled = _isRouteEnabled(widget.routes, widget.providers, r);
    return ListTile(
      key: ValueKey(
        recent ? 'ai-picker-recent-route-$id' : 'ai-picker-route-$id',
      ),
      enabled: enabled,
      dense: true,
      selected: selected,
      leading: Icon(Icons.alt_route_rounded, size: 18, color: t.accent),
      title: Text(name),
      subtitle: Text(
        '${r['strategy'] ?? 'priority'} · ${members.length} ${strings.aiTarget}',
      ),
      trailing: IconButton(
        icon: Icon(
          fav ? Icons.star_rounded : Icons.star_outline_rounded,
          size: 18,
          color: fav ? t.warning : t.secondary,
        ),
        onPressed: () => _toggleFav(key),
      ),
      onTap: !enabled
          ? null
          : () => Navigator.pop(
              context,
              AiModelSelection(modelId: name, routeId: id, routeName: name),
            ),
    );
  }

  Widget _modelTile(
    BuildContext context,
    _PickerModelEntry e,
    AckwrapTokens t, {
    bool recent = false,
  }) {
    final fav = _favorites.contains(e.uniqueKey);
    final ctx = _formatCtx(e.contextWindow);
    final price = _formatPrice(e.inputPrice, e.outputPrice, e.cacheReadPrice);
    final selected =
        widget.initialValue == e.uniqueKey ||
        (widget.initialValue == e.modelId &&
            widget.filterProviderId == e.providerId);
    return ListTile(
      key: ValueKey(
        recent
            ? 'ai-picker-recent-model-${e.uniqueKey}'
            : 'ai-picker-model-${e.providerId}-${e.modelId}',
      ),
      dense: true,
      enabled: !e.disabled,
      selected: selected,
      leading: Icon(
        Icons.view_in_ar_outlined,
        size: 18,
        color: e.disabled ? t.secondary : t.accent,
      ),
      title: Text(
        e.alias.isEmpty ? e.modelId : '${e.modelId}  (${e.alias})',
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Wrap(
        spacing: 6,
        runSpacing: 4,
        children: [
          Text(
            '${e.providerName} · ${e.protocol}',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          if (ctx.isNotEmpty) _tag(context, ctx),
          if (e.supportsTools) _tag(context, strings.aiModelTools),
          if (e.supportsVision) _tag(context, strings.aiModelVision),
          if (e.supportsReasoning) _tag(context, strings.aiModelReasoning),
          if (price.isNotEmpty) _tag(context, price),
          if (e.probeOk && e.latencyMs > 0)
            _tag(context, '${e.latencyMs} ms', active: true),
          if (e.disabled) _tag(context, strings.aiModelDisabled),
        ],
      ),
      trailing: IconButton(
        icon: Icon(
          fav ? Icons.star_rounded : Icons.star_outline_rounded,
          size: 18,
          color: fav ? t.warning : t.secondary,
        ),
        onPressed: () => _toggleFav(e.uniqueKey),
      ),
      onTap: e.disabled ? null : () => Navigator.pop(context, e.toSelection()),
    );
  }
}
