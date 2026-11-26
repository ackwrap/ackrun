import 'package:flutter/material.dart';

import '../ackwrap_api.dart';
import 'desktop_session.dart';
import 'shared.dart';

class ProxyGroupsPage extends StatelessWidget {
  const ProxyGroupsPage({super.key, required this.session});

  final DesktopSession session;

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
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
          child: Text(
            '仅 Selector 可手动切换。切换立即作用于运行中的核心，不修改配置文件。',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        if (session.pendingAction case final action?)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: LinearProgressIndicator(semanticsLabel: '正在$action'),
          ),
        Expanded(
          child: ListView.separated(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
            itemCount: groups.length,
            separatorBuilder: (context, index) => const SizedBox(height: 8),
            itemBuilder: (context, index) {
              final group = groups[index];
              final canChoose =
                  group.isSelectable &&
                  group.members.isNotEmpty &&
                  session.canSelectProxy;
              final selected = group.selected;
              return Card.filled(
                margin: EdgeInsets.zero,
                color: theme.colorScheme.surfaceContainerLow,
                child: ListTile(
                  leading: Icon(
                    group.isSelectable ? Icons.tune : Icons.route_outlined,
                  ),
                  title: Text(
                    group.name,
                    overflow: TextOverflow.ellipsis,
                    maxLines: 1,
                  ),
                  subtitle: Text(
                    '${group.type} · ${group.members.length} 个成员'
                    '${selected == null || selected.isEmpty ? '' : ' · 当前 $selected'}',
                    overflow: TextOverflow.ellipsis,
                    maxLines: 2,
                  ),
                  trailing: canChoose ? const Icon(Icons.chevron_right) : null,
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

class _MemberDialog extends StatelessWidget {
  const _MemberDialog({required this.group});

  final ProxyGroup group;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(group.name, overflow: TextOverflow.ellipsis, maxLines: 2),
      contentPadding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
      content: SizedBox(
        width: 420,
        height: 320,
        child: ListView.builder(
          itemCount: group.members.length,
          itemBuilder: (context, index) {
            final member = group.members[index];
            final selected = member == group.selected;
            return ListTile(
              selected: selected,
              leading: Icon(
                selected ? Icons.check_circle : Icons.circle_outlined,
              ),
              title: Text(member, maxLines: 2, overflow: TextOverflow.ellipsis),
              trailing: selected ? const Text('当前') : null,
              onTap: () => Navigator.of(context).pop(member),
            );
          },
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
