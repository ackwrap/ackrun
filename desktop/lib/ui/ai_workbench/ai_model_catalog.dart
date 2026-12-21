import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/material.dart';

import '../../l10n/desktop_language.dart';
import '../advanced_tool_widgets.dart';

class AiModelCatalog extends StatefulWidget {
  const AiModelCatalog({
    super.key,
    required this.instance,
    required this.load,
    required this.copy,
    required this.onSave,
    required this.saved,
  });

  final String? instance;
  final Future<Object?> Function() load;
  final ValueChanged<String> copy;
  final ValueChanged<String>? onSave;
  final List<String> saved;

  @override
  State<AiModelCatalog> createState() => _AiModelCatalogState();
}

class _AiModelCatalogState extends State<AiModelCatalog> {
  final _filter = TextEditingController();
  List<String>? _ids;
  String? _error;
  bool _busy = false, _partial = false;
  int _page = 0;
  static const _pageSize = 8;

  @override
  void dispose() {
    _filter.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final data = await widget.load() as Map;
      if (!mounted) return;
      if (data['instance'] != widget.instance) {
        _error = strings.aiModelsChanged;
        _ids = null;
      } else {
        _ids = List<String>.from(data['ids'] as List);
        _partial = data['more'] == true;
        _page = 0;
      }
    } catch (error) {
      if (mounted) {
        _error = advancedToolError(error);
        _ids = null;
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ids = _ids;
    final t = AckwrapTokens.of(context);
    final q = _filter.text.trim().toLowerCase();
    final matches =
        ids?.where((id) => id.toLowerCase().contains(q)).toList() ??
        const <String>[];
    final visible = matches.skip(_page * _pageSize).take(_pageSize);
    final pages = (matches.length / _pageSize).ceil();
    return AdvancedToolSection(
      title: strings.aiModels,
      description: ids == null ? strings.aiModelsHint : strings.aiModelsNote,
      actions: [
        AckwrapActionButton(
          key: const ValueKey('ai-load-models'),
          label: ids == null ? strings.aiLoadModels : strings.aiReloadModels,
          icon: ids == null ? Icons.cloud_download_outlined : Icons.refresh,
          variant: ids == null
              ? AckwrapButtonVariant.primary
              : AckwrapButtonVariant.secondary,
          onPressed: _busy ? null : _load,
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 10,
        children: [
          if (_busy) const LinearProgressIndicator(),
          if (_error != null)
            Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          if (ids != null && ids.isEmpty) Text(strings.aiEmptyModels),
          if (ids != null && ids.isNotEmpty) ...[
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _filter,
                    onChanged: (_) => setState(() => _page = 0),
                    decoration: InputDecoration(
                      hintText: strings.aiFilter,
                      prefixIcon: const Icon(Icons.search, size: 18),
                      suffixIcon: _filter.text.isEmpty
                          ? null
                          : IconButton(
                              icon: const Icon(Icons.close, size: 16),
                              onPressed: () {
                                _filter.clear();
                                setState(() => _page = 0);
                              },
                            ),
                    ),
                  ),
                ),
                const SizedBox(width: 14),
                Text(
                  '${strings.aiModelTotal}  ${matches.length} / ${ids.length}',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
            if (_partial) Text(strings.aiModelsMore),
            if (matches.isEmpty) Text(strings.aiNoMatch),
            LayoutBuilder(
              builder: (context, box) {
                final width = box.maxWidth >= 690
                    ? (box.maxWidth - 10) / 2
                    : box.maxWidth;
                return Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  children: [
                    for (final id in visible)
                      Container(
                        width: width,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(t.radiusSmall),
                          border: Border.all(color: t.line),
                        ),
                        padding: const EdgeInsets.only(
                          left: 12,
                          right: 4,
                          top: 4,
                          bottom: 4,
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.view_in_ar_outlined,
                              color: t.secondary,
                              size: 17,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Tooltip(
                                message: id,
                                child: Text(
                                  id,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ),
                            IconButton(
                              tooltip: widget.saved.contains(id)
                                  ? strings.aiModelSaved
                                  : strings.aiImportModel,
                              onPressed:
                                  widget.saved.contains(id) ||
                                      widget.onSave == null
                                  ? null
                                  : () => widget.onSave!(id),
                              icon: Icon(
                                widget.saved.contains(id)
                                    ? Icons.bookmark
                                    : Icons.bookmark_add_outlined,
                                size: 18,
                              ),
                            ),
                            IconButton(
                              tooltip: strings.aiCopyId,
                              onPressed: () => widget.copy(id),
                              icon: const Icon(Icons.copy_rounded, size: 16),
                            ),
                          ],
                        ),
                      ),
                  ],
                );
              },
            ),
            if (pages > 1)
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  IconButton(
                    onPressed: _page > 0 ? () => setState(() => _page--) : null,
                    icon: const Icon(Icons.chevron_left),
                  ),
                  Text('${_page + 1} / $pages'),
                  IconButton(
                    onPressed: _page + 1 < pages
                        ? () => setState(() => _page++)
                        : null,
                    icon: const Icon(Icons.chevron_right),
                  ),
                ],
              ),
          ],
        ],
      ),
    );
  }
}
