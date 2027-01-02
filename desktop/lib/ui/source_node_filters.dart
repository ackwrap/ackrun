import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../library_options_api.dart';
import 'source_widgets.dart';
import 'workspace_page_insets.dart';
import '../l10n/desktop_language.dart';

String nodeSubscriptionLabel(String value, String fallback) =>
    value == '手动导入' ? strings.manualImport : sourceLabel(value, fallback);

enum SourceNodeFilter { subscription, protocol, status, enabled, preferred }

class SourceNodeFilters extends StatefulWidget {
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
  State<SourceNodeFilters> createState() => _SourceNodeFiltersState();
}

class _SourceNodeFiltersState extends State<SourceNodeFilters> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final facets = widget.facets;
    final subscriptions = facets?.subscriptions ?? const <LibraryNodeFacet>[];
    final protocols = facets?.protocols ?? const <LibraryNodeFacet>[];
    final subscription = _field(
      SourceNodeFilter.subscription,
      strings.subscriptionAll,
      {
        for (final item in subscriptions)
          item.value: nodeSubscriptionLabel(
            item.label,
            strings.unnamedSubscription,
          ),
      },
    );
    final protocol = _field(SourceNodeFilter.protocol, strings.allProtocols, {
      for (final item in protocols)
        item.value: sourceLabel(item.label, strings.unknownProtocol),
    });
    final status = _field(SourceNodeFilter.status, strings.allStatus, {
      'unknown': strings.unknown,
      'available': strings.available2,
      'unavailable': strings.notAvailable5,
    });
    final enabled = _field(SourceNodeFilter.enabled, strings.enableStatus, {
      'true': strings.enabled,
      'false': strings.disabledStatus,
    });
    final preferred = _field(
      SourceNodeFilter.preferred,
      strings.preferredStatus,
      {'true': strings.preferred, 'false': strings.nonPreferred},
    );
    final toggles = Row(
      spacing: 8,
      children: [
        Expanded(child: enabled),
        Expanded(child: preferred),
      ],
    );
    if (SystemVpnScope.maybeOf(context) != null) {
      final activeCount = widget.selected.values
          .where((v) => v.isNotEmpty)
          .length;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 8,
        children: [
          Row(
            spacing: 8,
            children: [
              Expanded(child: widget.search),
              AckwrapChoice(
                key: const ValueKey('mobile-node-filters-toggle'),
                icon: Icons.tune_rounded,
                label:
                    '${desktopLocale.languageCode == 'zh' ? '筛选' : 'Filter'}${activeCount > 0 ? ' ($activeCount)' : ''}',
                selected: _expanded || activeCount > 0,
                onPressed: () => setState(() => _expanded = !_expanded),
              ),
            ],
          ),
          if (facets != null && protocols.isNotEmpty)
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                spacing: 6,
                children: [
                  for (final (value, label) in [
                    ('', strings.all2((facets.total).toString())),
                    for (final item in protocols)
                      (
                        item.value,
                        '${sourceLabel(item.label, strings.unnamed)} (${item.count})',
                      ),
                  ])
                    AckwrapChoice(
                      label: label,
                      selected:
                          (widget.selected[SourceNodeFilter.protocol] ?? '') ==
                          value,
                      onPressed: widget.onChanged == null
                          ? null
                          : () => widget.onChanged!(
                              SourceNodeFilter.protocol,
                              value,
                            ),
                    ),
                ],
              ),
            ),
          if (_expanded)
            DecoratedBox(
              decoration: BoxDecoration(
                color: t.base,
                borderRadius: BorderRadius.circular(t.radiusMedium),
                border: Border.all(color: t.border),
              ),
              child: Padding(
                padding: const EdgeInsets.all(10),
                child: AckwrapFormColumns(
                  columns: 2,
                  minColumnWidth: 120,
                  columnGap: 8,
                  rowGap: 8,
                  children: [
                    subscription,
                    protocol,
                    status,
                    enabled,
                    preferred,
                  ],
                ),
              ),
            ),
        ],
      );
    }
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
                    strings.filterOnProtocol,
                    protocols,
                  ),
                  _facetGroup(
                    context,
                    SourceNodeFilter.subscription,
                    strings.filterOnSubscription,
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
            final fields = [
              subscription,
              protocol,
              status,
              if (desktopLocale.languageCode == 'en') ...[
                enabled,
                preferred,
              ] else
                toggles,
            ];
            final wide =
                viewport >= 1280 && constraints.maxWidth >= scale.scale(1080);
            if (wide) {
              const gap = 12.0;
              final unit =
                  (constraints.maxWidth - (fields.length + 1) * gap) /
                  (fields.length + 2);
              return Row(
                spacing: gap,
                children: [
                  SizedBox(width: unit * 2 + gap, child: widget.search),
                  for (final filter in fields) Expanded(child: filter),
                ],
              );
            }
            return AckwrapFormColumns(
              columns: 2,
              minViewportWidth: 768,
              minColumnWidth: 218,
              children: [widget.search, ...fields],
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
            ('', strings.all2((widget.facets!.total).toString())),
            for (final item in options)
              (item.value, '${_facetLabel(filter, item)} (${item.count})'),
          ])
            AckwrapChoice(
              label: label,
              selected: (widget.selected[filter] ?? '') == value,
              onPressed: widget.onChanged == null
                  ? null
                  : () => widget.onChanged!(filter, value),
            ),
        ],
      ),
    ],
  );

  String _facetLabel(SourceNodeFilter filter, LibraryNodeFacet item) =>
      filter == SourceNodeFilter.subscription
      ? nodeSubscriptionLabel(item.label, strings.unnamed)
      : sourceLabel(item.label, strings.unnamed);

  Widget _field(
    SourceNodeFilter filter,
    String label,
    Map<String, String> items,
  ) {
    final value = widget.selected[filter] ?? '';
    final choices = [
      for (final item in items.entries)
        DropdownMenuItem(
          value: item.key,
          child: Text(item.value, maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
      if (value.isNotEmpty && !items.containsKey(value))
        DropdownMenuItem(
          value: value,
          child: Text(
            strings.noStatisticsForOriginalFilters,
            overflow: TextOverflow.ellipsis,
          ),
        ),
    ];
    return LayoutBuilder(
      builder: (context, constraints) {
        final tight =
            constraints.maxWidth <
            MediaQuery.textScalerOf(context)
                .scale(desktopLocale.languageCode == 'en' ? 152 : 100);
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
          onChanged:
              widget.onChanged == null || (items.isEmpty && value.isEmpty)
              ? null
              : (next) {
                  if (next != null) widget.onChanged!(filter, next);
                },
        );
      },
    );
  }
}
