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

class _RoutingHeading extends StatelessWidget {
  const _RoutingHeading({required this.narrow});

  final bool narrow;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final t = AckwrapTokens.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 4,
      children: [
        Semantics(
          header: true,
          child: Text(
            '规则管理',
            style: type.headlineSmall?.copyWith(fontSize: narrow ? 23 : 26),
          ),
        ),
        Text(
          '修改仅保存为草稿，不改变当前流量和防泄漏范围。在「配置生成」中生成并保存后，到控制面板点击「重载配置」才会应用。',
          style: type.bodySmall?.copyWith(color: t.secondary, height: 4 / 3),
        ),
      ],
    );
  }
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
        text:
            '代理路由规则为核心收到的流量选择出站或阻断；设备规则按 MAC 或 IP/CIDR 绑定固定节点。'
            '两者都不替代 OpenWrt 系统防火墙。',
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
                  '前往配置生成',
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

class _RuleActionBar extends StatefulWidget {
  const _RuleActionBar({
    required this.filtersOpen,
    required this.filtered,
    required this.onFilters,
    this.onCreate,
    this.onRefresh,
  });

  final bool filtersOpen, filtered;
  final VoidCallback onFilters;
  final VoidCallback? onCreate, onRefresh;

  @override
  State<_RuleActionBar> createState() => _RuleActionBarState();
}

class _RuleActionBarState extends State<_RuleActionBar> {
  final _menuFocus = FocusNode(debugLabel: '规则操作');

  @override
  void dispose() {
    _menuFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final type = Theme.of(context).textTheme;
    final scale = MediaQuery.textScalerOf(context);
    final menuWidth = scale.scale(128).clamp(128.0, 280.0);
    final actions = [
      (
        widget.filtersOpen
            ? '收起筛选'
            : widget.filtered
            ? '筛选（已启用）'
            : '筛选',
        Icons.filter_alt_outlined,
        widget.onFilters,
      ),
      ('自定义规则', Icons.add, widget.onCreate),
      ('刷新', Icons.refresh, widget.onRefresh),
    ];
    return LayoutBuilder(
      builder: (context, constraints) => Row(
        spacing: 12,
        children: [
          Expanded(
            child: Semantics(
              header: true,
              child: Text('代理路由与设备规则', style: type.titleSmall),
            ),
          ),
          // The deployed bar is already in its menu at a 718 px content width.
          if (constraints.maxWidth >= scale.scale(780))
            for (final (label, icon, run) in actions)
              AckwrapActionButton(label: label, icon: icon, onPressed: run)
          else
            MenuAnchor(
              childFocusNode: _menuFocus,
              // MenuAnchor positions the menu from its leading edge. Match
              // WebUI's end-aligned overlay without overflowing the card.
              alignmentOffset: Offset(-menuWidth, 8),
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
                  label: widget.filtered ? '展开规则操作（筛选中）' : '展开规则操作',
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
      label: '搜索规则',
      showLabel: false,
      child: TextField(
        key: const ValueKey('routing-search'),
        controller: search,
        onChanged: onSearch,
        autocorrect: false,
        enableSuggestions: false,
        enableIMEPersonalizedLearning: false,
        decoration: const InputDecoration(
          hintText: '搜索名称或匹配值',
          prefixIcon: Icon(Icons.search, size: 16),
        ),
      ),
    );
    final statusField = AckwrapSelect<_RuleStatus>(
      fieldKey: const ValueKey('routing-status-filter'),
      label: '状态',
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
      label: '匹配类型',
      showLabel: false,
      value: type,
      items: [
        const DropdownMenuItem(value: '', child: Text('全部类型')),
        for (final type in ManualRouteType.values)
          DropdownMenuItem(
            value: type.wireName,
            child: Text(_manualTypeLabel(type)),
          ),
        const DropdownMenuItem(value: 'other', child: Text('其他类型')),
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
                    '显示 $visibleCount / $count 条',
                    style: Theme.of(
                      context,
                    ).textTheme.bodySmall?.copyWith(color: t.secondary),
                  ),
                ),
              ),
              if (onClear != null)
                AckwrapActionButton(
                  label: '清空筛选',
                  size: AckwrapButtonSize.row,
                  onPressed: onClear,
                ),
            ],
          ),
      ],
    );
  }
}
