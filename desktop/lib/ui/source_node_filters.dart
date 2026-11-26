import 'package:ackwrap_ui/ackwrap_ui.dart';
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
        final t = AckwrapTokens.of(context);
        final facets = this.facets;
        final minimum = MediaQuery.textScalerOf(context).scale(118);
        const spacing = 8.0;
        final columns = ((constraints.maxWidth + spacing) / (minimum + spacing))
            .floor()
            .clamp(1, fields.length);
        final width =
            (constraints.maxWidth - (columns - 1) * spacing) / columns;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 12,
          children: [
            if (facets != null &&
                constraints.maxWidth >=
                    MediaQuery.textScalerOf(context).scale(640))
              DecoratedBox(
                decoration: BoxDecoration(
                  color: t.base,
                  borderRadius: BorderRadius.circular(t.radiusMedium),
                  border: Border.all(color: t.border),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 10,
                    children: [
                      _facets(
                        context,
                        SourceNodeFilter.protocol,
                        '按协议筛选',
                        facets.protocols,
                        facets.total,
                      ),
                      _facets(
                        context,
                        SourceNodeFilter.subscription,
                        '按订阅筛选',
                        facets.subscriptions,
                        facets.total,
                      ),
                    ],
                  ),
                ),
              ),
            Wrap(
              spacing: spacing,
              runSpacing: 8,
              children: [
                for (final field in fields)
                  SizedBox(width: width - .01, child: field),
              ],
            ),
          ],
        );
      },
    );
  }

  Widget _facets(
    BuildContext context,
    SourceNodeFilter filter,
    String heading,
    List<LibraryNodeFacet> options,
    int total,
  ) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    spacing: 6,
    children: [
      Text(
        heading,
        style: Theme.of(context).textTheme.bodySmall?.copyWith(
          color: AckwrapTokens.of(context).tertiary,
        ),
      ),
      Wrap(
        spacing: 8,
        runSpacing: 6,
        children: [
          for (final (value, label) in [
            ('', '全部 ($total)'),
            for (final item in options)
              (item.value, '${sourceLabel(item.label, '未命名')} (${item.count})'),
          ])
            AckwrapChoice(
              label: label,
              selected: (selected[filter] ?? '') == value,
              onPressed: onChanged == null
                  ? null
                  : () => onChanged!(filter, value),
            ),
        ],
      ),
    ],
  );

  Widget _field(
    SourceNodeFilter filter,
    String label,
    Map<String, String> items,
  ) {
    final value = selected[filter] ?? '';
    return AckwrapSelect<String>(
      fieldKey: ValueKey('node-filter-${filter.name}'),
      label: label,
      showLabel: false,
      value: value,
      items: [
        for (final item in items.entries)
          DropdownMenuItem(
            value: item.key,
            child: Text(
              item.value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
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
    );
  }
}
