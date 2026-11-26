import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../ackwrap_api.dart';
import 'desktop_session.dart';
import 'shared.dart';

class ProxyGroupsPage extends StatefulWidget {
  const ProxyGroupsPage({super.key, required this.session});

  final DesktopSession session;

  @override
  State<ProxyGroupsPage> createState() => _ProxyGroupsPageState();
}

class _ProxyGroupsPageState extends State<ProxyGroupsPage> {
  String _query = '';
  String? _groupName;

  @override
  Widget build(BuildContext context) {
    final session = widget.session;
    if (!session.isOnline) {
      return PagePlaceholder(
        message: '连接本机服务后可读取策略组。',
        icon: Icons.link_off,
        loading: session.status == ConnectionStatus.checking,
      );
    }
    if (session.runtime?.isRunning != true) {
      return const PagePlaceholder(
        message: '核心启动后可查看和切换策略组。',
        icon: Icons.language_rounded,
      );
    }
    if (session.groupsError case final error?) {
      return PagePlaceholder(message: error, icon: Icons.error_outline);
    }
    final groups = session.groups;
    if (groups == null) {
      return const PagePlaceholder(message: '正在读取策略组…', loading: true);
    }
    if (groups.isEmpty) {
      return const PagePlaceholder(
        message: '运行中的核心未提供策略组。',
        icon: Icons.language_rounded,
      );
    }

    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final scale = MediaQuery.textScalerOf(context);
    final term = _query.trim().toLowerCase();
    bool matches(String value) => value.toLowerCase().contains(term);
    final matching = groups
        .where((group) => matches(group.name) || group.members.any(matches))
        .toList(growable: false);
    final group =
        matching.where((group) => group.name == _groupName).firstOrNull ??
        matching.firstOrNull;
    final members = group == null
        ? const <String>[]
        : matches(group.name)
        ? group.members
        : group.members.where(matches).toList(growable: false);
    final owner = session.connectionIdentity;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 7, 18, 8),
          child: Align(
            alignment: Alignment.centerLeft,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: TextField(
                onChanged: (value) => setState(() => _query = value),
                decoration: const InputDecoration(
                  hintText: '搜索策略组或成员',
                  prefixIcon: Icon(Icons.search_rounded, size: 20),
                ),
              ),
            ),
          ),
        ),
        if (matching.isNotEmpty)
          SizedBox(
            height: math.max(44, scale.scale(18) + 25),
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 18),
              itemCount: matching.length,
              separatorBuilder: (_, _) => const SizedBox(width: 7),
              itemBuilder: (context, index) {
                final candidate = matching[index];
                final selected = group?.name == candidate.name;
                return Center(
                  child: ChoiceChip(
                    tooltip: candidate.name,
                    key: ValueKey(('group', candidate.name)),
                    selected: selected,
                    onSelected: (_) =>
                        setState(() => _groupName = candidate.name),
                    selectedColor: colors.primary,
                    backgroundColor: colors.surface,
                    showCheckmark: false,
                    side: BorderSide.none,
                    shape: const StadiumBorder(),
                    labelStyle: TextStyle(
                      color: selected ? colors.onPrimary : colors.onSurface,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                    ),
                    label: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 210),
                      child: Text(
                        candidate.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        if (session.pendingAction case final action?)
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 5, 18, 0),
            child: LinearProgressIndicator(
              minHeight: 2,
              semanticsLabel: '正在$action',
            ),
          ),
        Expanded(
          child: group == null
              ? const PagePlaceholder(
                  message: '没有匹配的策略组，试试其他关键字。',
                  icon: Icons.manage_search_rounded,
                )
              : CustomScrollView(
                  key: ValueKey((group.name, term)),
                  slivers: [
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(18, 9, 18, 12),
                        child: _GroupSummary(group: group),
                      ),
                    ),
                    if (members.isEmpty)
                      const SliverToBoxAdapter(
                        child: Padding(
                          padding: EdgeInsets.all(18),
                          child: Text('此组没有可显示的成员。'),
                        ),
                      )
                    else
                      SliverPadding(
                        padding: const EdgeInsets.fromLTRB(18, 0, 18, 20),
                        sliver: SliverGrid.builder(
                          gridDelegate:
                              SliverGridDelegateWithMaxCrossAxisExtent(
                                maxCrossAxisExtent:
                                    213 * math.min(1.35, scale.scale(14) / 14),
                                mainAxisExtent: 47 + scale.scale(52),
                                crossAxisSpacing: 9,
                                mainAxisSpacing: 9,
                              ),
                          itemCount: members.length,
                          itemBuilder: (context, index) {
                            final member = members[index];
                            final selected = member == group.selected;
                            return _MemberCard(
                              key: ValueKey((group.name, member)),
                              label: member,
                              selected: selected,
                              selectable: group.isSelectable,
                              onTap:
                                  !selected &&
                                      group.isSelectable &&
                                      session.canSelectProxy
                                  ? () => session.selectProxy(
                                      owner,
                                      group,
                                      member,
                                    )
                                  : null,
                            );
                          },
                        ),
                      ),
                  ],
                ),
        ),
      ],
    );
  }
}

class _GroupSummary extends StatelessWidget {
  const _GroupSummary({required this.group});

  final ProxyGroup group;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(15, 12, 15, 12),
        child: Row(
          children: [
            DecoratedBox(
              decoration: BoxDecoration(
                color: colors.primaryContainer,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Padding(
                padding: const EdgeInsets.all(10),
                child: Icon(
                  group.isSelectable
                      ? Icons.tune_rounded
                      : Icons.alt_route_rounded,
                  color: colors.onPrimaryContainer,
                  size: 20,
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    group.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Text(
                    '${group.type} · ${group.members.length} 个成员'
                    '${group.isSelectable ? ' · 手动选择' : ' · 由核心决定'}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            if (!group.isSelectable)
              Icon(
                Icons.lock_outline_rounded,
                size: 18,
                color: colors.onSurfaceVariant,
              ),
          ],
        ),
      ),
    );
  }
}

class _MemberCard extends StatelessWidget {
  const _MemberCard({
    super.key,
    required this.label,
    required this.selected,
    required this.selectable,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final bool selectable;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final foreground = selected ? colors.onPrimaryContainer : colors.onSurface;
    final muted = selected
        ? colors.onPrimaryContainer
        : colors.onSurfaceVariant;
    return Semantics(
      button: selectable,
      selected: selected,
      child: Card(
        color: selected ? colors.primaryContainer : colors.surface,
        margin: EdgeInsets.zero,
        elevation: selected ? 0 : 1,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(19),
          side: selected
              ? BorderSide(color: colors.primary.withValues(alpha: .65))
              : BorderSide.none,
        ),
        child: Tooltip(
          message: label,
          excludeFromSemantics: true,
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.all(11),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          label,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleSmall?.copyWith(
                            color: foreground,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      if (selected) ...[
                        const SizedBox(width: 4),
                        Icon(
                          Icons.check_circle_rounded,
                          size: 18,
                          color: colors.primary,
                        ),
                      ],
                    ],
                  ),
                  const Spacer(),
                  Text(
                    selected
                        ? '当前使用'
                        : selectable
                        ? '可选成员'
                        : '由核心选择',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelMedium?.copyWith(color: muted),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
