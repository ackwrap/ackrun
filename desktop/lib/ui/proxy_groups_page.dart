import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/material.dart';

import '../ackwrap_api.dart';
import 'desktop_session.dart';
import 'proxy_group_flag.dart';
import 'workspace_page_insets.dart';
import '../l10n/desktop_language.dart';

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
    final term = _query.trim().toLowerCase();
    bool matches(String name) => name.toLowerCase().contains(term);
    final results = groups
        .where((group) => matches(group.name) || group.members.any(matches))
        .toList(growable: false);
    return Padding(
      padding:
          WorkspacePageInsets.maybeOf(context) ??
          const EdgeInsets.fromLTRB(18, 7, 18, 18),
      child: Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                onChanged: (value) => setState(() => _query = value),
                decoration: InputDecoration(
                  hintText: strings.searchProxyGroupOrMember,
                  prefixIcon: Icon(Icons.search_rounded, size: 19),
                ),
              ),
              const SizedBox(height: 9),
              if (session.pendingAction case final action?)
                LinearProgressIndicator(
                  minHeight: 2,
                  semanticsLabel: strings.inProgress(action.toString()),
                ),
              Expanded(
                child: results.isEmpty
                    ? AckwrapEmptyState(
                        message: groups.isEmpty
                            ? strings.thereNoProxyGroupForCurrent
                            : strings.noProxyGroupMatches,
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
    return AckwrapDialog(
      size: AckwrapDialogSize.large,
      title: AckwrapFlagText(
        group.name,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      content: SizedBox(
        width: 390,
        height: 255,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              strings.members(
                group.type.toString(),
                group.members.length.toString(),
                (group.isSelectable
                        ? strings.manualSelection
                        : strings.automaticallySelectByCore)
                    .toString(),
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _search,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                hintText: strings.searchNodes,
                prefixIcon: Icon(Icons.search_rounded, size: 19),
              ),
            ),
            const SizedBox(height: 7),
            Expanded(
              child: members.isEmpty
                  ? Center(child: Text(strings.noNodeMatched))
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
                          title: AckwrapFlagText(
                            name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          trailing: selected ? Text(strings.current2) : null,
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
          child: Text(strings.close),
        ),
      ],
    );
  }
}
