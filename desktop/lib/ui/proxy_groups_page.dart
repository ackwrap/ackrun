import 'dart:math' as math;

import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../ackwrap_api.dart';
import '../l10n/desktop_language.dart';
import 'desktop_session.dart';
import 'proxy_group_flag.dart';
import 'workspace_page_insets.dart';

enum _ProxyCategory { all, policy, nodeGroup }

enum _LatencyTier { good, mid, bad, none }

_LatencyTier _latencyTier(int? delayMs) {
  if (delayMs == null || delayMs <= 0) return _LatencyTier.none;
  if (delayMs <= 250) return _LatencyTier.good;
  if (delayMs <= 600) return _LatencyTier.mid;
  return _LatencyTier.bad;
}

(Color bg, Color fg) _latencyColors(AckwrapTokens t, _LatencyTier tier) =>
    switch (tier) {
      _LatencyTier.good => (t.latencyGoodBg, t.latencyGoodText),
      _LatencyTier.mid => (t.latencyMidBg, t.latencyMidText),
      _LatencyTier.bad => (t.latencyBadBg, t.latencyBadText),
      _LatencyTier.none => (t.inset, t.tertiary),
    };

class ProxyGroupsPage extends StatelessWidget {
  const ProxyGroupsPage({super.key, required this.session});

  final DesktopSession session;

  @override
  Widget build(BuildContext context) {
    final padding =
        WorkspacePageInsets.maybeOf(context) ??
        const EdgeInsets.fromLTRB(18, 7, 18, 18);
    return Padding(
      padding: padding,
      child: ProxyGroupsWorkbench(session: session),
    );
  }
}

Future<void> showDesktopProxyWorkbenchDialog(
  BuildContext context,
  DesktopSession session, {
  String? initialGroup,
}) async {
  session.enterGroupWorkbench();
  try {
    final t = AckwrapTokens.of(context);
    final glass = t.glass && !MediaQuery.highContrastOf(context);
    // Keep filters, expansion and scroll state when the dialog swaps its
    // glass wrapper for the high-contrast surface while open.
    final workbenchKey = GlobalKey();
    await showDialog<void>(
      context: context,
      useSafeArea: !t.mobile,
      barrierColor: glass
          ? Colors.black.withValues(alpha: t.dark ? .5 : .24)
          : null,
      builder: (dialogContext) {
        final tokens = AckwrapTokens.of(dialogContext);
        final title = Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 8,
          children: [
            Icon(Icons.layers_outlined, size: 18, color: tokens.accent),
            Flexible(
              child: Text(
                strings.proxyGroups,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (session.groups case final list?)
              AckwrapStatusPill(label: '${list.length}'),
          ],
        );
        final workbench = ListenableBuilder(
          listenable: session,
          builder: (context, _) => ProxyGroupsWorkbench(
            key: workbenchKey,
            session: session,
            initialExpandedGroup: initialGroup,
            inDialog: true,
          ),
        );
        if (tokens.mobile) {
          return Dialog.fullscreen(
            backgroundColor: tokens.elevated,
            child: SafeArea(
              minimum: const EdgeInsets.symmetric(horizontal: 10),
              child: Column(
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Semantics(
                          namesRoute: true,
                          header: true,
                          child: DefaultTextStyle(
                            style: Theme.of(dialogContext)
                                .textTheme
                                .titleMedium!,
                            child: title,
                          ),
                        ),
                      ),
                      const SizedBox.square(
                        dimension: 44,
                        child: CloseButton(),
                      ),
                    ],
                  ),
                  Expanded(child: workbench),
                ],
              ),
            ),
          );
        }
        final viewportHeight = MediaQuery.sizeOf(dialogContext).height;
        final contentHeight = math.max(
          340.0,
          math.min(680.0, viewportHeight * 0.72),
        );
        return AckwrapDialog(
          size: AckwrapDialogSize.wide,
          glassPanel: true,
          autoFocusInput: false,
          title: title,
          content: SizedBox(height: contentHeight, child: workbench),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: Text(strings.close),
            ),
          ],
        );
      },
    );
  } finally {
    session.exitGroupWorkbench();
  }
}

class ProxyGroupsWorkbench extends StatefulWidget {
  const ProxyGroupsWorkbench({
    super.key,
    required this.session,
    this.initialExpandedGroup,
    this.inDialog = false,
  });

  final DesktopSession session;
  final String? initialExpandedGroup;
  final bool inDialog;

  @override
  State<ProxyGroupsWorkbench> createState() => _ProxyGroupsWorkbenchState();
}

class _ProxyGroupsWorkbenchState extends State<ProxyGroupsWorkbench> {
  final _search = TextEditingController();
  final _groupKeys = <String, GlobalKey>{};
  _ProxyCategory _category = _ProxyCategory.all;
  bool _sortByDelay = false;
  late final Map<String, bool> _expanded = {
    if (widget.initialExpandedGroup != null) widget.initialExpandedGroup!: true,
  };
  bool _didScrollInitial = false;

  @override
  void didUpdateWidget(covariant ProxyGroupsWorkbench oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialExpandedGroup != widget.initialExpandedGroup &&
        widget.initialExpandedGroup != null) {
      _expanded[widget.initialExpandedGroup!] = true;
      _didScrollInitial = false;
    }
  }

  void _scheduleScrollToInitial() {
    final target = widget.initialExpandedGroup;
    if (target == null || _didScrollInitial) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _didScrollInitial || target != widget.initialExpandedGroup) {
        return;
      }
      final ctx = _groupKeys[target]?.currentContext;
      if (ctx != null) {
        _didScrollInitial = true;
        Scrollable.ensureVisible(
          ctx,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  bool _isExpanded(ProxyGroup group, String term) {
    final explicit = _expanded[group.name];
    if (explicit != null) return explicit;
    if (term.isNotEmpty && !group.name.toLowerCase().contains(term)) {
      return true;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final session = widget.session;
    final t = AckwrapTokens.of(context);
    if (!session.isOnline || session.runtime?.isRunning != true) {
      return AckwrapEmptyState(
        message: strings.startsCoreToViewAndSwitch,
        icon: Icons.layers_outlined,
        loading: session.status == ConnectionStatus.checking,
      );
    }
    if (session.groupsError case final error?) {
      return AckwrapEmptyState(message: error, icon: Icons.error_outline);
    }
    final groups = session.groups;
    if (groups == null) {
      return AckwrapEmptyState(
        message: strings.readingPolicyGroup,
        loading: true,
      );
    }

    final names = <String>{};
    var policyCount = 0;
    var nodeGroupCount = 0;
    for (final group in groups) {
      names.add(group.name);
      if (group.isPolicyGroup) {
        policyCount++;
      } else {
        nodeGroupCount++;
      }
    }

    _groupKeys.removeWhere((name, _) => !names.contains(name));
    _expanded.removeWhere((name, _) => !names.contains(name));

    final term = _search.text.trim().toLowerCase();
    bool matches(String text) => text.toLowerCase().contains(term);

    var filtered = groups
        .where((group) {
          return switch (_category) {
            _ProxyCategory.all => true,
            _ProxyCategory.policy => group.isPolicyGroup,
            _ProxyCategory.nodeGroup => !group.isPolicyGroup,
          };
        })
        .where((group) {
          if (term.isEmpty) return true;
          if (matches(group.name)) return true;
          return group.members.any((member) {
            if (matches(member)) return true;
            final resolved = group.memberDetails[member]?.resolvedName;
            return resolved != null && matches(resolved);
          });
        })
        .toList(growable: false);

    if (_sortByDelay) {
      filtered = [...filtered]
        ..sort((a, b) {
          final da = a.delayMs;
          final db = b.delayMs;
          if (da == null && db == null) return 0;
          if (da == null) return 1;
          if (db == null) return -1;
          return da.compareTo(db);
        });
    }

    final allExpanded =
        filtered.isNotEmpty &&
        filtered.every((group) => _isExpanded(group, term));
    final owner = session.connectionIdentity;

    final toolbar = _WorkbenchToolbar(
      category: _category,
      allCount: groups.length,
      policyCount: policyCount,
      nodeGroupCount: nodeGroupCount,
      search: _search,
      sortByDelay: _sortByDelay,
      allExpanded: allExpanded,
      hasVisibleGroups: filtered.isNotEmpty,
      testingAll: session.testingAllGroups,
      onCategoryChanged: (next) => setState(() => _category = next),
      onSearchChanged: () => setState(() {}),
      onToggleSort: () => setState(() => _sortByDelay = !_sortByDelay),
      onToggleExpandAll: () {
        final next = !allExpanded;
        setState(() {
          for (final group in filtered) {
            _expanded[group.name] = next;
          }
        });
      },
      onTestAll: () => session.testAllGroups(
        owner,
        filtered.map((g) => g.name).toList(growable: false),
      ),
    );

    final gap = t.mobile ? 6.0 : 10.0;
    final body = filtered.isEmpty
        ? AckwrapEmptyState(
            message: groups.isEmpty
                ? strings.thereNoProxyGroupForCurrent
                : strings.noProxyGroupMatches,
            icon: Icons.layers_outlined,
          )
        : LayoutBuilder(
            builder: (context, constraints) {
              final twoColumn = constraints.maxWidth >= 720;
              Widget buildCard(ProxyGroup group) {
                if (group.name == widget.initialExpandedGroup) {
                  _scheduleScrollToInitial();
                }
                final key = _groupKeys.putIfAbsent(group.name, GlobalKey.new);
                return _WorkbenchGroupCard(
                  key: key,
                  group: group,
                  expanded: _isExpanded(group, term),
                  searchTerm: term,
                  canSelect: session.canSelectProxy && group.isSelectable,
                  testingGroup: session.isTestingGroup(group.name),
                  isTestingMember: session.isTestingProxy,
                  onToggle: () => setState(() {
                    _expanded[group.name] = !_isExpanded(group, term);
                  }),
                  onSelectMember: (member) =>
                      session.selectProxy(owner, group, member),
                  onTestGroup: () => session.testGroupDelay(owner, group.name),
                  onTestMember: (member) =>
                      session.testProxyDelay(owner, member),
                );
              }

              Widget buildColumn(List<ProxyGroup> items) => Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: gap,
                children: [for (final group in items) buildCard(group)],
              );

              if (!twoColumn) {
                if (widget.initialExpandedGroup != null) {
                  // Build the target even when it starts outside the viewport.
                  return SingleChildScrollView(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: buildColumn(filtered),
                  );
                }
                return ListView.separated(
                  itemCount: filtered.length,
                  padding: const EdgeInsets.only(bottom: 12),
                  separatorBuilder: (_, _) => SizedBox(height: gap),
                  itemBuilder: (_, index) => buildCard(filtered[index]),
                );
              }

              final left = <ProxyGroup>[];
              final right = <ProxyGroup>[];
              for (var i = 0; i < filtered.length; i++) {
                if (i.isEven) {
                  left.add(filtered[i]);
                } else {
                  right.add(filtered[i]);
                }
              }

              return SingleChildScrollView(
                padding: const EdgeInsets.only(bottom: 12),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 10,
                  children: [
                    Expanded(child: buildColumn(left)),
                    Expanded(child: buildColumn(right)),
                  ],
                ),
              );
            },
          );

    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        toolbar,
        SizedBox(height: gap),
        Expanded(child: body),
      ],
    );

    if (t.mobile) {
      // Keep the search field mounted when a landscape keyboard leaves less
      // space than the toolbar needs. Normally only the list scrolls.
      return LayoutBuilder(
        builder: (context, constraints) => SingleChildScrollView(
          primary: false,
          child: SizedBox(
            height: math.max(200.0, constraints.maxHeight),
            child: content,
          ),
        ),
      );
    }
    if (widget.inDialog) {
      return content;
    }

    final padded = Padding(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 0),
      child: content,
    );
    if (t.glass && !MediaQuery.highContrastOf(context)) {
      return AckwrapCard(child: padded);
    }
    return Card(margin: EdgeInsets.zero, color: t.card, child: padded);
  }
}

class _WorkbenchToolbar extends StatelessWidget {
  const _WorkbenchToolbar({
    required this.category,
    required this.allCount,
    required this.policyCount,
    required this.nodeGroupCount,
    required this.search,
    required this.sortByDelay,
    required this.allExpanded,
    required this.hasVisibleGroups,
    required this.testingAll,
    required this.onCategoryChanged,
    required this.onSearchChanged,
    required this.onToggleSort,
    required this.onToggleExpandAll,
    required this.onTestAll,
  });

  final _ProxyCategory category;
  final int allCount;
  final int policyCount;
  final int nodeGroupCount;
  final TextEditingController search;
  final bool sortByDelay;
  final bool allExpanded;
  final bool hasVisibleGroups;
  final bool testingAll;
  final ValueChanged<_ProxyCategory> onCategoryChanged;
  final VoidCallback onSearchChanged;
  final VoidCallback onToggleSort;
  final VoidCallback onToggleExpandAll;
  final VoidCallback onTestAll;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final tabs = [
      (_ProxyCategory.all, strings.allGroups, allCount),
      (_ProxyCategory.policy, strings.policyGroupsTab, policyCount),
      (_ProxyCategory.nodeGroup, strings.nodeGroupsTab, nodeGroupCount),
    ];
    final chips = [
      for (final (id, label, count) in tabs)
        _CategoryChip(
          label: label,
          count: count,
          selected: category == id,
          onTap: () => onCategoryChanged(id),
        ),
    ];

    final categories = SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: t.glass
          ? AckwrapTabStrip(selected: category.index, children: chips)
          : Container(
              padding: const EdgeInsets.all(3),
              decoration: BoxDecoration(
                color: t.inset,
                borderRadius: BorderRadius.circular(t.radiusMedium),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 4,
                children: chips,
              ),
            ),
    );
    final field = TextField(
      controller: search,
      onChanged: (_) => onSearchChanged(),
      decoration: InputDecoration(
        hintText: strings.searchProxyGroupOrMember,
        fillColor: t.glass ? t.panelInset(context, strong: true) : null,
        prefixIcon: const Icon(Icons.search_rounded, size: 18),
        isDense: true,
      ),
    );
    final sortLabel = sortByDelay
        ? strings.sortByLatency
        : strings.defaultOrder;
    final expandLabel = allExpanded ? strings.collapseAll : strings.expandAll;
    final expandIcon = allExpanded
        ? Icons.unfold_less_rounded
        : Icons.unfold_more_rounded;
    final testIcon = testingAll
        ? SizedBox.square(
            dimension: 13,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: t.buttonText,
            ),
          )
        : Icon(Icons.bolt_rounded, size: t.mobile ? 18 : 15);
    final testLabel = testingAll ? strings.testingLatency : strings.testAll;
    final test = hasVisibleGroups && !testingAll ? onTestAll : null;
    if (t.mobile) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 4,
        children: [
          categories,
          Row(
            children: [
              Expanded(child: field),
              SizedBox.square(
                dimension: 44,
                child: IconButton(
                  tooltip: sortLabel,
                  onPressed: onToggleSort,
                  icon: Icon(
                    Icons.swap_vert_rounded,
                    size: 20,
                    color: sortByDelay ? t.accent : null,
                  ),
                ),
              ),
              SizedBox.square(
                dimension: 44,
                child: IconButton(
                  tooltip: expandLabel,
                  onPressed: hasVisibleGroups ? onToggleExpandAll : null,
                  icon: Icon(expandIcon, size: 20),
                ),
              ),
              Tooltip(
                message: testLabel,
                child: FilledButton(
                  style: FilledButton.styleFrom(
                    minimumSize: const Size.square(40),
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                  ),
                  onPressed: test,
                  child:
                      MediaQuery.sizeOf(context).width >= 360 &&
                          MediaQuery.textScalerOf(context).scale(14) <= 16
                      ? Row(
                          mainAxisSize: MainAxisSize.min,
                          spacing: 4,
                          children: [
                            SizedBox.square(
                              dimension: 18,
                              child: Center(child: testIcon),
                            ),
                            Text(strings.testAll),
                          ],
                        )
                      : testIcon,
                ),
              ),
            ],
          ),
        ],
      );
    }

    return Wrap(
      spacing: 8,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      alignment: WrapAlignment.spaceBetween,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            categories,
            SizedBox(width: 240, child: field),
          ],
        ),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            OutlinedButton.icon(
              onPressed: onToggleSort,
              icon: const Icon(Icons.swap_vert_rounded, size: 15),
              label: Text(sortLabel),
              style: ackwrapButtonStyle(
                context,
                variant: sortByDelay
                    ? AckwrapButtonVariant.primary
                    : AckwrapButtonVariant.secondary,
              ),
            ),
            OutlinedButton.icon(
              onPressed: hasVisibleGroups ? onToggleExpandAll : null,
              icon: Icon(expandIcon, size: 15),
              label: Text(expandLabel),
              style: ackwrapButtonStyle(
                context,
                variant: AckwrapButtonVariant.secondary,
              ),
            ),
            FilledButton.icon(
              onPressed: test,
              icon: testIcon,
              label: Text(testLabel),
            ),
          ],
        ),
      ],
    );
  }
}

class _CategoryChip extends StatelessWidget {
  const _CategoryChip({
    required this.label,
    required this.count,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final int count;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    return InkWell(
      borderRadius: BorderRadius.circular(t.radiusSmall),
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: selected && !t.glass ? t.card : Colors.transparent,
          borderRadius: BorderRadius.circular(t.radiusSmall),
          boxShadow: selected && !t.glass ? AckwrapTokens.thumbShadows : null,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          spacing: 6,
          children: [
            Text(
              label,
              style: Theme.of(context).textTheme.labelMedium?.copyWith(
                color: selected ? (t.glass ? t.accent : t.text) : t.secondary,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
              decoration: BoxDecoration(
                color: t.panelInset(context),
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                '$count',
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: t.tertiary,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _WorkbenchGroupCard extends StatelessWidget {
  const _WorkbenchGroupCard({
    super.key,
    required this.group,
    required this.expanded,
    required this.searchTerm,
    required this.canSelect,
    required this.testingGroup,
    required this.isTestingMember,
    required this.onToggle,
    required this.onSelectMember,
    required this.onTestGroup,
    required this.onTestMember,
  });

  final ProxyGroup group;
  final bool expanded;
  final String searchTerm;
  final bool canSelect;
  final bool testingGroup;
  final bool Function(String member) isTestingMember;
  final VoidCallback onToggle;
  final ValueChanged<String> onSelectMember;
  final VoidCallback onTestGroup;
  final ValueChanged<String> onTestMember;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final tier = _latencyTier(group.delayMs);
    final (badgeBg, badgeFg) = _latencyColors(t, tier);

    final visibleMembers =
        searchTerm.isEmpty || group.name.toLowerCase().contains(searchTerm)
        ? group.members
        : group.members
              .where((member) {
                if (member.toLowerCase().contains(searchTerm)) return true;
                final resolved = group.memberDetails[member]?.resolvedName;
                return resolved != null &&
                    resolved.toLowerCase().contains(searchTerm);
              })
              .toList(growable: false);

    final subtitle = switch ((group.selected, group.resolvedSelected)) {
      (final sel?, final res?) when res != sel => '$sel › $res',
      (final sel?, _) => sel,
      _ => strings.noNodeSelected,
    };

    final glass = t.glass && !MediaQuery.highContrastOf(context);

    return Container(
      decoration: BoxDecoration(
        color: glass ? t.panelInset(context) : t.card,
        borderRadius: BorderRadius.circular(t.radiusCard),
        border: Border.all(
          color: expanded
              ? t.accentBorder
              : glass
              ? Colors.white.withValues(alpha: t.dark ? .18 : .62)
              : t.cardBorder,
        ),
        boxShadow: glass ? null : t.cardShadows,
      ),
      child: Padding(
        padding: t.mobile
            ? const EdgeInsets.symmetric(horizontal: 10, vertical: 6)
            : const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: t.mobile
                  ? CrossAxisAlignment.center
                  : CrossAxisAlignment.start,
              spacing: t.mobile ? 4 : 10,
              children: [
                Expanded(
                  child: InkWell(
                    borderRadius: BorderRadius.circular(t.radiusSmall),
                    onTap: onToggle,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        spacing: t.mobile ? 7 : 10,
                        children: [
                          SizedBox(
                            width: 26,
                            height: 26,
                            child: Center(
                              child: ProxyGroupFlag(
                                name: group.name,
                                fallback: Icon(
                                  group.isSelectable
                                      ? Icons.alt_route_rounded
                                      : Icons.auto_mode_rounded,
                                  size: 18,
                                  color: colors.outline,
                                ),
                              ),
                            ),
                          ),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              spacing: t.mobile ? 1 : 3,
                              children: [
                                Wrap(
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  spacing: 8,
                                  runSpacing: 2,
                                  children: [
                                    AckwrapFlagText(
                                      group.name,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: theme.textTheme.titleSmall
                                          ?.copyWith(
                                            fontWeight: FontWeight.w600,
                                          ),
                                    ),
                                    Text(
                                      '${group.type} · ${group.availableCount}/${group.members.length}',
                                      style: theme.textTheme.labelSmall
                                          ?.copyWith(
                                            color: t.tertiary,
                                            fontFeatures: const [
                                              FontFeature.tabularFigures(),
                                            ],
                                          ),
                                    ),
                                  ],
                                ),
                                Row(
                                  spacing: 6,
                                  children: [
                                    Container(
                                      width: 6,
                                      height: 6,
                                      decoration: BoxDecoration(
                                        shape: BoxShape.circle,
                                        color: group.selected != null
                                            ? t.accent
                                            : t.disabled,
                                      ),
                                    ),
                                    Expanded(
                                      child: AckwrapFlagText(
                                        subtitle,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: theme.textTheme.bodySmall
                                            ?.copyWith(color: t.secondary),
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 4,
                  children: [
                    Tooltip(
                      message: strings.testCurrentGroup,
                      child: InkWell(
                        borderRadius: BorderRadius.circular(999),
                        onTap: testingGroup ? null : onTestGroup,
                        child: Container(
                          padding: EdgeInsets.symmetric(
                            horizontal: t.mobile ? 7 : 9,
                            vertical: t.mobile ? 7 : 4,
                          ),
                          decoration: BoxDecoration(
                            color: badgeBg,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            spacing: 4,
                            children: [
                              if (testingGroup)
                                SizedBox.square(
                                  dimension: 11,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 1.8,
                                    color: badgeFg,
                                  ),
                                )
                              else if (group.delayMs == null)
                                Icon(
                                  Icons.bolt_rounded,
                                  size: 12,
                                  color: badgeFg,
                                ),
                              Text(
                                group.delayMs != null
                                    ? strings.latencyMs(group.delayMs!)
                                    : strings.testLatency,
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: badgeFg,
                                  fontWeight: FontWeight.w600,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      padding: EdgeInsets.zero,
                      constraints: BoxConstraints.tightFor(
                        width: t.mobile ? 34 : 28,
                        height: t.mobile ? 40 : 28,
                      ),
                      icon: Icon(
                        expanded
                            ? Icons.keyboard_arrow_up_rounded
                            : Icons.keyboard_arrow_down_rounded,
                        size: 18,
                      ),
                      onPressed: onToggle,
                    ),
                  ],
                ),
              ],
            ),
            if (!expanded && group.members.isNotEmpty) ...[
              SizedBox(height: t.mobile ? 4 : 10),
              InkWell(
                borderRadius: BorderRadius.circular(6),
                onTap: onToggle,
                child: _HealthStrip(group: group),
              ),
            ],
            if (expanded) ...[
              SizedBox(height: t.mobile ? 5 : 10),
              Divider(height: 1, color: t.line),
              SizedBox(height: t.mobile ? 6 : 10),
              if (!group.isSelectable)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(
                    strings.autoSelectNodeHint,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: t.tertiary,
                    ),
                  ),
                ),
              if (visibleMembers.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  child: Center(
                    child: Text(
                      strings.noNodeMatched,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: t.tertiary,
                      ),
                    ),
                  ),
                )
              else
                LayoutBuilder(
                  builder: (context, constraints) {
                    final spacing = t.mobile ? 6.0 : 8.0;
                    final minWidth = t.mobile ? 144.0 : 160.0;
                    final columns = math.max(
                      1,
                      ((constraints.maxWidth + spacing) / (minWidth + spacing))
                          .floor(),
                    );
                    final tileWidth =
                        (constraints.maxWidth - spacing * (columns - 1)) /
                        columns;
                    // Filtering must not change the height of the remaining cards.
                    final reserveResolvedLine = group.memberDetails.values.any(
                      (detail) => detail.resolvedName != null,
                    );
                    return Wrap(
                      spacing: spacing,
                      runSpacing: spacing,
                      children: [
                        for (final member in visibleMembers)
                          SizedBox(
                            width: tileWidth,
                            child: _MemberTile(
                              key: ValueKey((group.name, member)),
                              groupName: group.name,
                              memberName: member,
                              detail: group.memberDetails[member],
                              reserveResolvedLine: reserveResolvedLine,
                              selected: group.selected == member,
                              selectable: canSelect && group.selected != member,
                              testing:
                                  testingGroup || isTestingMember(member),
                              onTap: canSelect && group.selected != member
                                  ? () => onSelectMember(member)
                                  : null,
                              onTest: () => onTestMember(member),
                            ),
                          ),
                      ],
                    );
                  },
                ),
            ],
          ],
        ),
      ),
    );
  }
}

class _HealthStrip extends StatelessWidget {
  const _HealthStrip({required this.group});

  final ProxyGroup group;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    if (group.members.length <= 36) {
      return Wrap(
        spacing: t.mobile ? 2 : 4,
        runSpacing: t.mobile ? 2 : 4,
        children: [
          for (final member in group.members)
            Builder(
              builder: (context) {
                final delay = group.memberDetails[member]?.delayMs;
                final tier = _latencyTier(delay);
                final selected = group.selected == member;
                final color = switch (tier) {
                  _LatencyTier.good => t.latencyGoodIndicator,
                  _LatencyTier.mid => t.latencyMidIndicator,
                  _LatencyTier.bad => t.latencyBadIndicator,
                  _LatencyTier.none => t.disabled.withValues(alpha: 0.45),
                };
                return Tooltip(
                  message: delay != null ? '$member: $delay ms' : member,
                  child: Container(
                    width: t.mobile ? 7 : 8,
                    height: t.mobile ? 7 : 8,
                    decoration: BoxDecoration(
                      color: color,
                      borderRadius: BorderRadius.circular(2.5),
                      border: selected
                          ? Border.all(color: t.accent, width: 1.5)
                          : null,
                    ),
                  ),
                );
              },
            ),
        ],
      );
    }

    var good = 0;
    var mid = 0;
    var bad = 0;
    var none = 0;
    for (final member in group.members) {
      switch (_latencyTier(group.memberDetails[member]?.delayMs)) {
        case _LatencyTier.good:
          good++;
        case _LatencyTier.mid:
          mid++;
        case _LatencyTier.bad:
          bad++;
        case _LatencyTier.none:
          none++;
      }
    }
    final segments = [
      (good, t.latencyGoodIndicator),
      (mid, t.latencyMidIndicator),
      (bad, t.latencyBadIndicator),
      (none, t.disabled.withValues(alpha: 0.35)),
    ];

    return ClipRRect(
      borderRadius: BorderRadius.circular(999),
      child: SizedBox(
        height: 6,
        child: Row(
          children: [
            for (final (count, color) in segments)
              if (count > 0)
                Expanded(
                  flex: count,
                  child: ColoredBox(color: color),
                ),
          ],
        ),
      ),
    );
  }
}

class _MemberTile extends StatelessWidget {
  const _MemberTile({
    super.key,
    required this.groupName,
    required this.memberName,
    required this.detail,
    required this.reserveResolvedLine,
    required this.selected,
    required this.selectable,
    required this.testing,
    required this.onTap,
    required this.onTest,
  });

  final String groupName;
  final String memberName;
  final ProxyMemberDetail? detail;
  final bool reserveResolvedLine;
  final bool selected;
  final bool selectable;
  final bool testing;
  final VoidCallback? onTap;
  final VoidCallback onTest;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final theme = Theme.of(context);
    final delay = detail?.delayMs;
    final tier = _latencyTier(delay);
    final (badgeBg, badgeFg) = _latencyColors(t, tier);
    final protocol =
        detail?.protocolLabel ??
        (memberName.toLowerCase() == 'direct' ? 'direct' : 'proxy');
    final isBuiltin =
        detail?.isBuiltin ??
        const {
          'direct',
          'block',
          'reject',
          'rejectdrop',
          'pass',
          'compatible',
        }.contains(memberName.trim().toLowerCase());
    final resolved = detail?.resolvedName;
    final scaler = MediaQuery.textScalerOf(context);
    final titleStyle = theme.textTheme.bodySmall!;
    final labelStyle = theme.textTheme.labelSmall!;
    double lineHeight(TextStyle style) =>
        (scaler.scale(style.fontSize!) * (style.height ?? 1.5)).ceilToDouble();
    final labelHeight = lineHeight(labelStyle);

    final tileBg = selected ? t.buttonPrimary : t.panelInset(context);
    final tileFg = selected ? t.buttonText : t.text;
    final subFg = selected ? t.buttonText.withValues(alpha: 0.78) : t.tertiary;

    return Material(
      color: tileBg,
      borderRadius: BorderRadius.circular(t.radiusMedium),
      child: InkWell(
        borderRadius: BorderRadius.circular(t.radiusMedium),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(t.radiusMedium),
            border: Border.all(color: selected ? t.accentBorder : t.line),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                height: lineHeight(titleStyle),
                child: Tooltip(
                  message: resolved != null
                      ? '$memberName › $resolved'
                      : memberName,
                  child: AckwrapFlagText(
                    memberName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: titleStyle.copyWith(
                      color: tileFg,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                    ),
                  ),
                ),
              ),
              if (reserveResolvedLine) ...[
                const SizedBox(height: 2),
                SizedBox(
                  height: labelHeight,
                  child: resolved == null
                      ? null
                      : AckwrapFlagText(
                          '› $resolved',
                          flagSize: 12,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: labelStyle.copyWith(
                            color: subFg,
                            fontSize: 10,
                          ),
                        ),
                ),
              ],
              SizedBox(height: reserveResolvedLine ? 4 : 8),
              SizedBox(
                height: math.max(labelHeight, 12.0) + 4,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  spacing: 6,
                  children: [
                    Expanded(
                      child: Text(
                        protocol,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: labelStyle.copyWith(color: subFg),
                      ),
                    ),
                    if (!isBuiltin)
                      InkWell(
                        borderRadius: BorderRadius.circular(999),
                        onTap: testing ? null : onTest,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: selected && tier == _LatencyTier.none
                                ? Colors.black.withValues(alpha: 0.14)
                                : badgeBg,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: testing
                              ? SizedBox.square(
                                  dimension: 11,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 1.6,
                                    color: selected && tier == _LatencyTier.none
                                        ? tileFg
                                        : badgeFg,
                                  ),
                                )
                              : delay != null
                              ? Text(
                                  '$delay',
                                  style: labelStyle.copyWith(
                                    color: badgeFg,
                                    fontWeight: FontWeight.w600,
                                    fontFeatures: const [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                )
                              : Icon(
                                  Icons.bolt_rounded,
                                  size: 12,
                                  color: selected ? tileFg : badgeFg,
                                ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class DesktopProxyGroupRow extends StatelessWidget {
  const DesktopProxyGroupRow({
    super.key,
    required this.group,
    required this.onTap,
    this.mascot,
  });

  final ProxyGroup group;
  final VoidCallback onTap;
  final CreamSticker? mascot;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final t = AckwrapTokens.of(context);
    final radius = BorderRadius.circular(mascot == null ? 7 : 9);
    final delay = group.delayMs;
    final (badgeBg, badgeFg) = _latencyColors(t, _latencyTier(delay));
    return Material(
      color: mascot == null ? Colors.transparent : t.inset,
      borderRadius: radius,
      child: InkWell(
        borderRadius: radius,
        hoverColor: t.dark ? null : t.rowHover,
        onTap: onTap,
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: 9,
            vertical: mascot == null ? 7 : 4,
          ),
          child: Row(
            children: [
              SizedBox(
                width: 24,
                child: Center(
                  child: ProxyGroupFlag(
                    name: group.name,
                    fallback: DecoratedBox(
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: mascot == null
                            ? null
                            : group.selected?.toLowerCase() == 'direct'
                            ? t.successWash
                            : t.rowHover,
                      ),
                      child: Padding(
                        padding: EdgeInsets.all(mascot == null ? 0 : 3),
                        child: Icon(
                          group.isSelectable
                              ? Icons.alt_route_rounded
                              : Icons.auto_mode_rounded,
                          color: colors.outline,
                          size: 18,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    AckwrapFlagText(
                      group.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall,
                    ),
                    AckwrapFlagText(
                      group.selected ?? strings.noNodeSelected,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.outline,
                      ),
                    ),
                  ],
                ),
              ),
              if (delay != null) ...[
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: badgeBg,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    strings.latencyMs(delay),
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: badgeFg,
                      fontWeight: FontWeight.w600,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ],
              if (mascot case final sticker?)
                AckwrapCreamSticker(sticker, width: 44, height: 43),
              Icon(
                Icons.chevron_right_rounded,
                size: 16,
                color: colors.outline,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

Future<void> showDesktopProxyMembers(
  BuildContext context,
  DesktopSession session,
  ProxyGroup group, {
  String initialQuery = '',
}) async {
  await showDesktopProxyWorkbenchDialog(
    context,
    session,
    initialGroup: group.name,
  );
  voidQueryNote(initialQuery);
}

void voidQueryNote(String _) {}
