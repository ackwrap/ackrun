import 'package:flutter/material.dart';

import '../library_options_api.dart';
import 'source_widgets.dart';

enum SourceNodeFilter { subscription, protocol, status, enabled, preferred }

class SourceNodeFilters extends StatelessWidget {
  const SourceNodeFilters({
    super.key,
    required this.facets,
    required this.selected,
    required this.onChanged,
  });

  final LibraryNodeFacets? facets;
  final Map<SourceNodeFilter, String> selected;
  final void Function(SourceNodeFilter, String)? onChanged;

  @override
  Widget build(BuildContext context) {
    final total = facets == null ? '' : ' (${facets!.total})';
    final fields = <Widget>[
      _field(SourceNodeFilter.subscription, '订阅', {
        '': '全部订阅$total',
        for (final item in facets?.subscriptions ?? const <LibraryNodeFacet>[])
          item.value: '${sourceLabel(item.label, '未命名订阅')} (${item.count})',
      }),
      _field(SourceNodeFilter.protocol, '协议', {
        '': '全部协议$total',
        for (final item in facets?.protocols ?? const <LibraryNodeFacet>[])
          item.value:
              '${sourceLabel(item.label.toUpperCase(), '未知协议')} (${item.count})',
      }),
      _field(SourceNodeFilter.status, '可用状态', const {
        '': '全部状态',
        'unknown': '未知',
        'available': '可用',
        'unavailable': '不可用',
      }),
      _field(SourceNodeFilter.enabled, '启用', const {
        '': '全部',
        'true': '已启用',
        'false': '已禁用',
      }),
      _field(SourceNodeFilter.preferred, '首选', const {
        '': '全部',
        'true': '首选',
        'false': '非首选',
      }),
    ];
    return LayoutBuilder(
      builder: (context, constraints) {
        final minimum = MediaQuery.textScalerOf(context).scale(118);
        const spacing = 8.0;
        final columns = ((constraints.maxWidth + spacing) / (minimum + spacing))
            .floor()
            .clamp(1, fields.length);
        final width =
            (constraints.maxWidth - (columns - 1) * spacing) / columns;
        return Wrap(
          spacing: spacing,
          runSpacing: 8,
          children: [
            for (final field in fields) SizedBox(width: width, child: field),
          ],
        );
      },
    );
  }

  Widget _field(
    SourceNodeFilter filter,
    String label,
    Map<String, String> items,
  ) {
    final value = selected[filter] ?? '';
    return InputDecorator(
      decoration: InputDecoration(
        labelText: label,
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          key: ValueKey('node-filter-${filter.name}'),
          value: value,
          isDense: true,
          isExpanded: true,
          items: [
            for (final item in items.entries)
              DropdownMenuItem(
                value: item.key,
                child: Text(item.value, overflow: TextOverflow.ellipsis),
              ),
            if (!items.containsKey(value))
              DropdownMenuItem(
                value: value,
                child: const Text('原筛选无统计', overflow: TextOverflow.ellipsis),
              ),
          ],
          onChanged: onChanged == null || (items.length == 1 && value.isEmpty)
              ? null
              : (newValue) {
                  if (newValue != null) onChanged!(filter, newValue);
                },
        ),
      ),
    );
  }
}
