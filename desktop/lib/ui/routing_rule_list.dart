part of 'routing_page.dart';

class _RoutingSection extends StatelessWidget {
  const _RoutingSection({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Card(
    margin: EdgeInsets.zero,
    child: Padding(padding: const EdgeInsets.all(21), child: child),
  );
}

class _RoutingNote extends StatelessWidget {
  const _RoutingNote({this.onOpenConfiguration});

  final VoidCallback? onOpenConfiguration;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final style = Theme.of(
      context,
    ).textTheme.bodySmall?.copyWith(color: t.secondary, height: 5 / 3);
    return Text.rich(
      style: style,
      TextSpan(
        text: strings.proxyRouteRulesSelectStopOr,
        children: [
          if (onOpenConfiguration case final open?) ...[
            const TextSpan(text: '  '),
            WidgetSpan(
              alignment: PlaceholderAlignment.middle,
              child: TextButton(
                onPressed: open,
                style:
                    ackwrapButtonStyle(
                      context,
                      variant: AckwrapButtonVariant.ghost,
                    ).copyWith(
                      minimumSize: WidgetStatePropertyAll(
                        Size(0, t.controlHeight(20)),
                      ),
                      padding: const WidgetStatePropertyAll(EdgeInsets.zero),
                      foregroundColor: WidgetStatePropertyAll(t.accent),
                    ),
                child: Text(
                  strings.goToConfigurationGeneration,
                  style: style?.copyWith(
                    color: t.accent,
                    decoration: TextDecoration.underline,
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _RoutingActionBar extends StatefulWidget {
  const _RoutingActionBar({
    required this.title,
    required this.menuLabel,
    required this.compactWidth,
    required this.actions,
  });

  final Widget title;
  final String menuLabel;
  final double compactWidth;
  final List<(String, IconData, VoidCallback?)> actions;

  @override
  State<_RoutingActionBar> createState() => _RoutingActionBarState();
}

class _RoutingActionBarState extends State<_RoutingActionBar> {
  final _menuFocus = FocusNode(debugLabel: strings.ruleOperation);

  @override
  void dispose() {
    _menuFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final scale = MediaQuery.textScalerOf(context);
    final menuWidth = scale.scale(128).clamp(128.0, 280.0);
    final actions = widget.actions;
    return LayoutBuilder(
      builder: (context, constraints) => Row(
        spacing: 12,
        children: [
          Expanded(child: Semantics(header: true, child: widget.title)),
          if (constraints.maxWidth >= scale.scale(widget.compactWidth))
            for (final (label, icon, run) in actions)
              AckwrapActionButton(label: label, icon: icon, onPressed: run)
          else
            MenuAnchor(
              childFocusNode: _menuFocus,
              // MenuAnchor positions the menu from its leading edge. Match
              // WebUI's end-aligned overlay without overflowing the card.
              alignmentOffset: Offset(-menuWidth - 10, 8),
              style: MenuStyle(
                alignment: AlignmentDirectional.bottomEnd,
                fixedSize: WidgetStatePropertyAll(
                  Size(menuWidth, double.infinity),
                ),
                surfaceTintColor: const WidgetStatePropertyAll(
                  Colors.transparent,
                ),
                backgroundColor: WidgetStatePropertyAll(t.elevated),
                padding: const WidgetStatePropertyAll(EdgeInsets.all(8)),
                shape: WidgetStatePropertyAll(
                  RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(t.radiusLarge),
                    side: BorderSide(color: t.border),
                  ),
                ),
              ),
              menuChildren: [
                for (final (index, (label, icon, run)) in actions.indexed)
                  Padding(
                    padding: EdgeInsets.only(
                      bottom: index == actions.length - 1 ? 0 : 8,
                    ),
                    child: MenuItemButton(
                      style:
                          ackwrapButtonStyle(
                            context,
                            size: AckwrapButtonSize.action,
                          ).copyWith(
                            minimumSize: WidgetStatePropertyAll(
                              Size(0, t.controlHeight(32)),
                            ),
                            maximumSize: const WidgetStatePropertyAll(
                              Size.infinite,
                            ),
                          ),
                      onPressed: run == null
                          ? null
                          : () {
                              _menuFocus.requestFocus();
                              run();
                            },
                      leadingIcon: Icon(icon, size: 13),
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
              ],
              builder: (_, menu, _) => Semantics(
                expanded: menu.isOpen,
                child: AckwrapIconAction(
                  label: strings.menuAction(
                    menu.isOpen ? strings.closeIt : strings.expand,
                    widget.menuLabel,
                  ),
                  icon: menu.isOpen
                      ? Icons.keyboard_arrow_down
                      : Icons.more_horiz,
                  focusNode: _menuFocus,
                  onPressed: () {
                    _menuFocus.requestFocus();
                    if (menu.isOpen) {
                      menu.close();
                    } else {
                      menu.open();
                    }
                  },
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _RuleFilters extends StatelessWidget {
  const _RuleFilters({
    required this.search,
    required this.status,
    required this.type,
    required this.visibleCount,
    required this.totalCount,
    required this.onSearch,
    required this.onStatus,
    required this.onType,
    this.onClear,
  });

  final TextEditingController search;
  final _RuleStatus status;
  final String type;
  final int visibleCount;
  final int? totalCount;
  final ValueChanged<String> onSearch, onType;
  final ValueChanged<_RuleStatus> onStatus;
  final VoidCallback? onClear;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final scale = MediaQuery.textScalerOf(context);
    final searchField = AckwrapField(
      label: strings.searchRules,
      showLabel: false,
      child: TextField(
        key: const ValueKey('routing-search'),
        controller: search,
        onChanged: onSearch,
        autocorrect: false,
        enableSuggestions: false,
        enableIMEPersonalizedLearning: false,
        decoration: InputDecoration(
          hintText: strings.searchNameOrMatchingValue,
          prefixIcon: Icon(Icons.search, size: 16),
        ),
      ),
    );
    final statusField = AckwrapSelect<_RuleStatus>(
      fieldKey: const ValueKey('routing-status-filter'),
      label: strings.status,
      showLabel: false,
      value: status,
      items: [
        for (final value in _RuleStatus.values)
          DropdownMenuItem(value: value, child: Text(value.label)),
      ],
      onChanged: (value) {
        if (value != null) onStatus(value);
      },
    );
    final typeField = AckwrapSelect<String>(
      fieldKey: const ValueKey('routing-type-filter'),
      label: strings.matchType,
      showLabel: false,
      value: type,
      items: [
        DropdownMenuItem(value: '', child: Text(strings.allTypes)),
        for (final type in ManualRouteType.values)
          if (type.supportsStandaloneEditor)
            DropdownMenuItem(
              value: type.wireName,
              child: Text(_manualTypeLabel(type)),
            ),
        DropdownMenuItem(value: 'other', child: Text(strings.otherTypes)),
      ],
      onChanged: (value) {
        if (value != null) onType(value);
      },
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 8,
      children: [
        LayoutBuilder(
          builder: (context, constraints) =>
              constraints.maxWidth >= scale.scale(500)
              ? Row(
                  spacing: 8,
                  children: [
                    Expanded(child: searchField),
                    SizedBox(width: scale.scale(136), child: statusField),
                    SizedBox(width: scale.scale(136), child: typeField),
                  ],
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 8,
                  children: [
                    searchField,
                    AckwrapFormColumns(
                      columns: 2,
                      minViewportWidth: 0,
                      minColumnWidth: 98,
                      columnGap: 8,
                      rowGap: 8,
                      children: [statusField, typeField],
                    ),
                  ],
                ),
        ),
        if (totalCount case final count?)
          Row(
            children: [
              Expanded(
                child: Semantics(
                  liveRegion: true,
                  child: Text(
                    strings.showLabel(
                      visibleCount.toString(),
                      count.toString(),
                    ),
                    style: Theme.of(
                      context,
                    ).textTheme.bodySmall?.copyWith(color: t.secondary),
                  ),
                ),
              ),
              if (onClear != null)
                AckwrapActionButton(
                  label: strings.clearFilter,
                  size: AckwrapButtonSize.row,
                  onPressed: onClear,
                ),
            ],
          ),
      ],
    );
  }
}
