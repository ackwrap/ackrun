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

  @override
  Widget build(BuildContext context) {
    final session = widget.session;
    if (!session.isOnline || session.runtime?.isRunning != true) {
      return PagePlaceholder(
        message: '启动核心后可查看和切换策略组。',
        icon: Icons.layers_outlined,
        loading: session.status == ConnectionStatus.checking,
      );
    }
    if (session.groupsError case final error?) {
      return PagePlaceholder(message: error, icon: Icons.error_outline);
    }
    final groups = session.groups;
    if (groups == null) {
      return const PagePlaceholder(message: '正在读取策略组…', loading: true);
    }
    final term = _query.trim().toLowerCase();
    bool matches(String name) => name.toLowerCase().contains(term);
    final results = groups
        .where((group) => matches(group.name) || group.members.any(matches))
        .toList(growable: false);
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 7, 18, 18),
      child: Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                onChanged: (value) => setState(() => _query = value),
                decoration: const InputDecoration(
                  hintText: '搜索策略组或成员',
                  prefixIcon: Icon(Icons.search_rounded, size: 19),
                ),
              ),
              const SizedBox(height: 9),
              if (session.pendingAction case final action?)
                LinearProgressIndicator(
                  minHeight: 2,
                  semanticsLabel: '正在$action',
                ),
              Expanded(
                child: results.isEmpty
                    ? PagePlaceholder(
                        message: groups.isEmpty ? '当前配置没有策略组。' : '没有匹配的策略组。',
                        icon: Icons.layers_outlined,
                      )
                    : ListView.separated(
                        itemCount: results.length,
                        padding: const EdgeInsets.only(bottom: 12),
                        separatorBuilder: (_, _) => const SizedBox(height: 7),
                        itemBuilder: (context, index) {
                          final group = results[index];
                          return DesktopProxyGroupRow(
                            group: group,
                            onTap: () => showDesktopProxyMembers(
                              context,
                              session,
                              group,
                              initialQuery: matches(group.name) ? '' : _query,
                            ),
                          );
                        },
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
  });

  final ProxyGroup group;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final radius = BorderRadius.circular(12);
    return Material(
      color: colors.surfaceContainer,
      borderRadius: radius,
      child: InkWell(
        borderRadius: radius,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
          child: Row(
            children: [
              Container(
                width: 28,
                height: 28,
                decoration: BoxDecoration(
                  color: colors.primaryContainer,
                  borderRadius: BorderRadius.circular(8),
                ),
                alignment: Alignment.center,
                child: Icon(
                  group.isSelectable
                      ? Icons.alt_route_rounded
                      : Icons.auto_mode_rounded,
                  color: colors.onPrimaryContainer,
                  size: 16,
                ),
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      group.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      group.selected ?? '尚未选择节点',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(
                Icons.chevron_right_rounded,
                size: 18,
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
  final owner = session.connectionIdentity;
  final member = await showDialog<String>(
    context: context,
    builder: (_) => _MemberDialog(
      group: group,
      initialQuery: initialQuery,
      canSelect: session.canSelectProxy && group.isSelectable,
    ),
  );
  if (context.mounted && member != null) {
    session.selectProxy(owner, group, member);
  }
}

class _MemberDialog extends StatefulWidget {
  const _MemberDialog({
    required this.group,
    required this.initialQuery,
    required this.canSelect,
  });

  final ProxyGroup group;
  final String initialQuery;
  final bool canSelect;

  @override
  State<_MemberDialog> createState() => _MemberDialogState();
}

class _MemberDialogState extends State<_MemberDialog> {
  late final _search = TextEditingController(text: widget.initialQuery);

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final group = widget.group;
    final colors = Theme.of(context).colorScheme;
    final term = _search.text.trim().toLowerCase();
    final members = group.members
        .where((name) => name.toLowerCase().contains(term))
        .toList(growable: false);
    return AlertDialog(
      title: Text(group.name, maxLines: 2, overflow: TextOverflow.ellipsis),
      content: SizedBox(
        width: 390,
        height: 255,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '${group.type} · ${group.members.length} 个成员 · ${group.isSelectable ? '手动选择' : '由核心自动选择'}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _search,
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(
                hintText: '搜索节点',
                prefixIcon: Icon(Icons.search_rounded, size: 19),
              ),
            ),
            const SizedBox(height: 7),
            Expanded(
              child: members.isEmpty
                  ? const Center(child: Text('没有匹配的节点'))
                  : ListView.builder(
                      itemCount: members.length,
                      itemBuilder: (context, index) {
                        final name = members[index];
                        final selected = name == group.selected;
                        return ListTile(
                          key: ValueKey((group.name, name)),
                          dense: true,
                          selected: selected,
                          selectedTileColor: colors.primaryContainer,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(9),
                          ),
                          leading: Icon(
                            selected
                                ? Icons.check_circle_outline
                                : Icons.circle_outlined,
                            size: 16,
                          ),
                          title: Text(
                            name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          trailing: selected ? const Text('当前') : null,
                          onTap: widget.canSelect && !selected
                              ? () => Navigator.pop(context, name)
                              : null,
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}
