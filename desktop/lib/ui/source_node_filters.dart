import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/material.dart';

import '../library_options_api.dart';
import 'source_widgets.dart';

enum SourceNodeFilter { subscription, protocol, status, enabled, preferred }

class SourceNodeFilters extends StatelessWidget {
  const SourceNodeFilters({
    super.key,
    required this.search,
    required this.facets,
    required this.selected,
    required this.onChanged,
  });

  final Widget search;
  final LibraryNodeFacets? facets;
  final Map<SourceNodeFilter, String> selected;
  final void Function(SourceNodeFilter, String)? onChanged;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final subscriptions = facets?.subscriptions ?? const <LibraryNodeFacet>[];
    final protocols = facets?.protocols ?? const <LibraryNodeFacet>[];
    final subscription = _field(SourceNodeFilter.subscription, '全部订阅', {
      for (final item in subscriptions)
        item.value: sourceLabel(item.label, '未命名订阅'),
    });
    final protocol = _field(SourceNodeFilter.protocol, '全部协议', {
      for (final item in protocols) item.value: sourceLabel(item.label, '未知协议'),
    });
    final status = _field(SourceNodeFilter.status, '全部状态', const {
      'unknown': '未知',
      'available': '可用',
      'unavailable': '不可用',
    });
    final toggles = Row(
      spacing: 8,
      children: [
        Expanded(
          child: _field(SourceNodeFilter.enabled, '启用状态', const {
            'true': '已启用',
            'false': '已禁用',
          }),
        ),
        Expanded(
          child: _field(SourceNodeFilter.preferred, '首选状态', const {
            'true': '首选',
            'false': '非首选',
          }),
        ),
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 16,
      children: [
        if (facets != null)
          DecoratedBox(
            key: const ValueKey('node-facets'),
            decoration: BoxDecoration(
              color: t.base,
              borderRadius: BorderRadius.circular(t.radiusMedium),
              border: Border.all(color: t.border),
            ),
            child: Padding(
              padding: const EdgeInsets.all(13),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 12,
                children: [
                  _facetGroup(
                    context,
                    SourceNodeFilter.protocol,
                    '按协议筛选',
                    protocols,
                  ),
                  _facetGroup(
                    context,
                    SourceNodeFilter.subscription,
                    '按订阅筛选',
                    subscriptions,
                  ),
                ],
              ),
            ),
          ),
        LayoutBuilder(
          builder: (context, constraints) {
            final viewport = MediaQuery.sizeOf(context).width;
            final scale = MediaQuery.textScalerOf(context);
            final wide =
                viewport >= 1280 && constraints.maxWidth >= scale.scale(1080);
            if (wide) {
              const gap = 12.0;
              final unit = (constraints.maxWidth - 5 * gap) / 6;
              return Row(
                spacing: gap,
                children: [
                  SizedBox(width: unit * 2 + gap, child: search),
                  for (final filter in [
                    subscription,
                    protocol,
                    status,
                    toggles,
                  ])
                    Expanded(child: filter),
                ],
              );
            }
            return AckwrapFormColumns(
              columns: 2,
              minViewportWidth: 768,
              minColumnWidth: 218,
              children: [search, subscription, protocol, status, toggles],
            );
          },
        ),
      ],
    );
  }

  Widget _facetGroup(
    BuildContext context,
    SourceNodeFilter filter,
    String heading,
    List<LibraryNodeFacet> options,
  ) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    spacing: 8,
    children: [
      Text(
        heading,
        style: Theme.of(context).textTheme.bodySmall?.copyWith(
          height: 4 / 3,
          color: AckwrapTokens.of(context).tertiary,
        ),
      ),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final (value, label) in [
            ('', '全部 (${facets!.total})'),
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
    final choices = [
      for (final item in items.entries)
        DropdownMenuItem(
          value: item.key,
          child: Text(item.value, maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
      if (value.isNotEmpty && !items.containsKey(value))
        DropdownMenuItem(
          value: value,
          child: const Text('原筛选无统计', overflow: TextOverflow.ellipsis),
        ),
    ];
    return LayoutBuilder(
      builder: (context, constraints) {
        final tight =
            constraints.maxWidth < MediaQuery.textScalerOf(context).scale(100);
        final placeholder = Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        );
        return AckwrapSelect<String>(
          fieldKey: ValueKey('node-filter-${filter.name}'),
          label: label,
          showLabel: false,
          // Material reserves an additional margin around the dropdown arrow.
          contentPadding: tight
              ? const EdgeInsetsDirectional.fromSTEB(6, 5, 0, 5)
              : const EdgeInsetsDirectional.fromSTEB(12, 5, 4, 5),
          value: value,
          items: [
            DropdownMenuItem(
              value: '',
              child: tight
                  ? FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: AlignmentDirectional.centerStart,
                      child: placeholder,
                    )
                  : placeholder,
            ),
            ...choices,
          ],
          onChanged: onChanged == null || (items.isEmpty && value.isEmpty)
              ? null
              : (next) {
                  if (next != null) onChanged!(filter, next);
                },
        );
      },
    );
  }
}
