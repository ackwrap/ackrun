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
  DesktopSession get session => widget.session;
  String _query = '';

  Future<void> _choose(BuildContext context, ProxyGroup group) async {
    final owner = session.connectionIdentity;
    final member = await showDialog<String>(
      context: context,
      builder: (context) => _MemberDialog(group: group),
    );
    if (context.mounted && member != null) {
      session.selectProxy(owner, group, member);
    }
  }

  @override
  Widget build(BuildContext context) {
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
        icon: Icons.alt_route,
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
        icon: Icons.alt_route,
      );
    }
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final term = _query.trim().toLowerCase();
    final matching = groups
        .where(
          (group) =>
              term.isEmpty ||
              group.name.toLowerCase().contains(term) ||
              group.members.any((name) => name.toLowerCase().contains(term)),
        )
        .toList(growable: false);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 4, 18, 11),
          child: TextField(
            onChanged: (value) => setState(() => _query = value),
            decoration: InputDecoration(
              hintText: '搜索策略组或成员',
              prefixIcon: const Icon(Icons.search_rounded, size: 20),
              suffixIcon: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Center(
                  widthFactor: 1,
                  child: Text('${matching.length} / ${groups.length}'),
                ),
              ),
            ),
          ),
        ),
        if (session.pendingAction case final action?)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: LinearProgressIndicator(semanticsLabel: '正在$action'),
          ),
        Expanded(
          child: matching.isEmpty
              ? const PagePlaceholder(
                  message: '没有匹配的策略组，试试其他关键字。',
                  icon: Icons.manage_search_rounded,
                )
              : ListView.separated(
                  padding: const EdgeInsets.fromLTRB(18, 0, 18, 18),
                  itemCount: matching.length,
                  separatorBuilder: (context, index) =>
                      const SizedBox(height: 8),
                  itemBuilder: (context, index) {
                    final group = matching[index];
                    final canChoose =
                        group.isSelectable &&
                        group.members.isNotEmpty &&
                        session.canSelectProxy;
                    final selected = group.selected;
                    return Card(
                      margin: EdgeInsets.zero,
                      clipBehavior: Clip.antiAlias,
                      child: ListTile(
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 7,
                        ),
                        leading: DecoratedBox(
                          decoration: BoxDecoration(
                            color: group.isSelectable
                                ? colors.primaryContainer
                                : colors.surfaceContainerHigh,
                            borderRadius: BorderRadius.circular(11),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.all(8),
                            child: Icon(
                              group.isSelectable
                                  ? Icons.tune_rounded
                                  : Icons.route_outlined,
                              color: group.isSelectable
                                  ? colors.onPrimaryContainer
                                  : colors.onSurfaceVariant,
                              size: 20,
                            ),
                          ),
                        ),
                        title: Text(
                          group.name,
                          overflow: TextOverflow.ellipsis,
                          maxLines: 1,
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        subtitle: Text(
                          '${group.type} · ${group.members.length} 个成员'
                          '${selected == null || selected.isEmpty ? '' : ' · 当前 $selected'}',
                          overflow: TextOverflow.ellipsis,
                          maxLines: 2,
                        ),
                        trailing: canChoose
                            ? const Icon(Icons.chevron_right_rounded)
                            : const Icon(Icons.lock_outline_rounded, size: 18),
                        onTap: canChoose ? () => _choose(context, group) : null,
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }
}

class _MemberDialog extends StatefulWidget {
  const _MemberDialog({required this.group});

  final ProxyGroup group;

  @override
  State<_MemberDialog> createState() => _MemberDialogState();
}

class _MemberDialogState extends State<_MemberDialog> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final group = widget.group;
    final term = _query.trim().toLowerCase();
    final members = group.members
        .where((name) => term.isEmpty || name.toLowerCase().contains(term))
        .toList(growable: false);
    return AlertDialog(
      title: Text(group.name, overflow: TextOverflow.ellipsis, maxLines: 2),
      contentPadding: const EdgeInsets.fromLTRB(18, 12, 18, 0),
      content: SizedBox(
        width: 420,
        height: 300,
        child: Column(
          children: [
            TextField(
              onChanged: (value) => setState(() => _query = value),
              decoration: const InputDecoration(
                hintText: '搜索代理成员',
                prefixIcon: Icon(Icons.search_rounded),
              ),
            ),
            const SizedBox(height: 7),
            Expanded(
              child: members.isEmpty
                  ? const Center(child: Text('没有匹配的成员'))
                  : ListView.builder(
                      itemCount: members.length,
                      itemBuilder: (context, index) {
                        final member = members[index];
                        final selected = member == group.selected;
                        return ListTile(
                          selected: selected,
                          leading: Icon(
                            selected
                                ? Icons.check_circle
                                : Icons.circle_outlined,
                            size: 19,
                          ),
                          title: Text(
                            member,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          trailing: selected ? const Text('当前') : null,
                          onTap: () => Navigator.of(context).pop(member),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
      ],
    );
  }
}
