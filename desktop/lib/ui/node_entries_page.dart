import 'dart:io' show InternetAddress;

import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../ackwrap_api.dart' show ApiException;
import '../library_options_api.dart';
import '../management_api.dart' show DesktopNodePage;
import '../node_entries_api.dart';
import 'advanced_tool_widgets.dart';
import 'source_widgets.dart';
import 'workspace_page_insets.dart';
import '../l10n/desktop_language.dart';
import '../l10n/desktop_ui_labels.dart';

part 'node_entry_editor.dart';

class NodeEntriesPage extends StatefulWidget {
  const NodeEntriesPage({
    super.key,
    required this.api,
    required this.library,
    required this.refreshRevision,
  });

  final NodeEntriesApi api;
  final LibraryOptionsApi library;
  final int refreshRevision;

  @override
  State<NodeEntriesPage> createState() => _NodeEntriesPageState();
}

class _NodeEntriesPageState extends State<NodeEntriesPage> {
  final _dialogs = SourceDialogScope();
  late Future<List<NodeEntry>> _entries = widget.api.list();
  bool _copying = false;
  bool _active() => mounted;

  @override
  void didUpdateWidget(NodeEntriesPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.refreshRevision != widget.refreshRevision) {
      _entries = widget.api.list();
    }
  }

  @override
  void dispose() {
    _dialogs.dispose();
    super.dispose();
  }

  void _reload() {
    final pending = widget.api.list();
    setState(() {
      _entries = pending;
    });
  }

  void _changed(String message) {
    _reload();
    AckwrapToastHost.show(context, message, kind: AckwrapToastKind.success);
  }

  Future<void> _edit([NodeEntry? entry]) async {
    final result = await _dialogs.show<NodeEntry>(
      context,
      (_) => _NodeEntryEditor(
        api: widget.api,
        library: widget.library,
        dialogs: _dialogs,
        active: _active,
        entry: entry,
      ),
    );
    if (mounted && result != null) {
      _changed(
        entry == null
            ? strings.nodeEntranceCreated
            : strings.nodeEntranceUpdated,
      );
    }
  }

  Future<void> _delete(NodeEntry entry) async {
    final confirmed = await _dialogs.show<bool>(
      context,
      (_) => AdvancedEditDialog<bool>(
        title: strings.deleteNodeEntrances,
        label: strings.delete,
        variant: AckwrapButtonVariant.danger,
        size: AckwrapDialogSize.small,
        active: _active,
        content: (_) => Text(
          strings.whenDeletedCorrespondingProxyPortWill(entry.name.toString()),
        ),
        submit: () async {
          await widget.api.remove(entry.id);
          return true;
        },
      ),
    );
    if (mounted && confirmed == true) _changed(strings.nodeEntranceDeleted);
  }

  Future<void> _copy(NodeEntry entry) async {
    if (_copying) return;
    setState(() => _copying = true);
    try {
      final link = await widget.api.share(entry.id);
      if (!mounted) return;
      await Clipboard.setData(ClipboardData(text: link));
      if (mounted) {
        AckwrapToastHost.show(
          context,
          strings.proxyLinkCopied,
          kind: AckwrapToastKind.success,
        );
      }
    } catch (error) {
      if (mounted) {
        AckwrapToastHost.show(
          context,
          strings.failedToCopy((advancedToolError(error)).toString()),
          kind: AckwrapToastKind.error,
        );
      }
    } finally {
      if (mounted) setState(() => _copying = false);
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _entries,
    builder: (context, snapshot) {
      final items = snapshot.data ?? const <NodeEntry>[];
      final loading = snapshot.connectionState != ConnectionState.done;
      return AdvancedToolScroll(
        key: const ValueKey('node-entries-page'),
        children: [
          AdvancedToolSection(
            title: strings.entryList,
            description: strings.eachMixedPortConnectedToNode,
            actions: [
              AckwrapActionButton(
                label: strings.refreshList,
                icon: Icons.refresh_rounded,
                onPressed: loading ? null : _reload,
              ),
              AckwrapActionButton(
                label: strings.addEntry,
                icon: Icons.add_rounded,
                variant: AckwrapButtonVariant.primary,
                onPressed: loading || snapshot.hasError ? null : _edit,
              ),
            ],
            child: snapshot.hasError
                ? AckwrapNotice(
                    message: strings.readingNodeEntranceFailed(
                      (advancedToolError(snapshot.error)).toString(),
                    ),
                    isError: true,
                  )
                : items.isEmpty
                ? AckwrapEmptyState(
                    icon: Icons.settings_input_antenna_rounded,
                    message: loading
                        ? strings.readingNodeEntrances
                        : strings.noNodeEntryAvailableAndTarget,
                    loading: loading,
                  )
                : (AckwrapTokens.of(context).mobile ||
                      SystemVpnScope.maybeOf(context) != null ||
                      MediaQuery.sizeOf(context).width < 640)
                ? _mobileTable(context, items, loading)
                : AckwrapTable(
                    columns: [
                      (strings.nameStatus, 2),
                      (strings.targetNode, 3),
                      (strings.proxyEntrance, 2),
                      (strings.authentication, 1),
                      (strings.operation, 2),
                    ],
                    rowCount: items.length,
                    minimumWidth: 710,
                    shrinkWrap: true,
                    cells: (_, index) {
                      final item = items[index];
                      return [
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            AckwrapTableText(item.name, strong: true),
                            _entryStatus(item),
                          ],
                        ),
                        _targetLabel(item),
                        AckwrapTableText(
                          '${item.inboundType.toUpperCase()} · ${item.address}',
                        ),
                        AckwrapTableText(
                          item.hasPassword
                              ? strings.configured
                              : strings.noAuthentication,
                        ),
                        Wrap(
                          alignment: WrapAlignment.end,
                          spacing: 4,
                          runSpacing: 4,
                          children: _actions(item, loading),
                        ),
                      ];
                    },
                    compactRow: (_, index) {
                      final item = items[index];
                      return AckwrapTableCard(
                        title: item.name,
                        trailing: _entryStatus(item),
                        fields: [
                          AckwrapTableField(
                            strings.targetNode,
                            _targetLabel(item),
                          ),
                          AckwrapTableField(
                            strings.proxyEntrance,
                            Text(
                              '${item.inboundType.toUpperCase()} · ${item.address}',
                            ),
                          ),
                          AckwrapTableField(
                            strings.authentication,
                            Text(
                              item.hasPassword
                                  ? strings.configured
                                  : strings.noAuthentication,
                            ),
                          ),
                        ],
                        actions: _actions(item, loading),
                      );
                    },
                  ),
          ),
        ],
      );
    },
  );

  Widget _mobileTable(
    BuildContext context,
    List<NodeEntry> items,
    bool loading,
  ) {
    final t = AckwrapTokens.of(context);
    return AckwrapMobileTable(
      rowCount: items.length,
      rowKey: (index) => ValueKey(items[index].id),
      columns: [
        AckwrapMobileColumn(strings.nameStatus, horizontalPadding: 8),
        AckwrapMobileColumn(
          strings.operation,
          width: 84,
          align: TextAlign.center,
          cellAlignment: Alignment.center,
          horizontalPadding: 2,
        ),
      ],
      cells: (_, index, _) {
        final item = items[index];
        final statusLabel = !item.targetAvailable
            ? strings.targetFailed
            : item.enabled
            ? strings.enabled
            : strings.disabled;
        return [
          AckwrapMobileTitleCell(
            title: item.name,
            dimmed: !item.enabled,
            badge: AckwrapMobilePill(
              statusLabel,
              highlight: item.targetAvailable && item.enabled,
              color: !item.targetAvailable ? t.error : null,
            ),
            subtitle:
                '${item.inboundType.toUpperCase()} · ${item.address} → ${item.target.name}',
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              AckwrapMobileIconBtn(
                icon: Icons.content_copy_rounded,
                label: strings.copyLinks,
                width: 26,
                onPressed: loading || _copying ? null : () => _copy(item),
              ),
              AckwrapMobileIconBtn(
                icon: Icons.edit_outlined,
                label: strings.editEntry,
                width: 26,
                onPressed: loading ? null : () => _edit(item),
              ),
              AckwrapMobileIconBtn(
                icon: Icons.delete_outline_rounded,
                label: strings.removeEntrance,
                width: 26,
                destructive: true,
                onPressed: loading ? null : () => _delete(item),
              ),
            ],
          ),
        ];
      },
      expandedBuilder: (_, index) {
        final item = items[index];
        return AckwrapMobileDetailDrawer(
          items: [
            AckwrapMobileDetailItem(
              strings.targetNode,
              _targetLabel(item),
              fullWidth: true,
            ),
            AckwrapMobileDetailItem(
              strings.proxyEntrance,
              Text('${item.inboundType.toUpperCase()} · ${item.address}'),
            ),
            AckwrapMobileDetailItem(
              strings.authentication,
              Text(
                item.hasPassword
                    ? strings.configured
                    : strings.noAuthentication,
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _entryStatus(NodeEntry item) => AckwrapStatusPill(
    label: !item.targetAvailable
        ? strings.targetFailed
        : item.enabled
        ? strings.enabled
        : strings.disabled,
    highlight: item.targetAvailable && item.enabled,
    isError: !item.targetAvailable,
  );

  Widget _targetLabel(NodeEntry item) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      AckwrapTableText(item.target.name),
      AckwrapTableText(
        [
          if (item.target.protocol.isNotEmpty) item.target.protocol,
          item.target.source,
        ].join(' · '),
      ),
    ],
  );

  List<Widget> _actions(NodeEntry item, bool loading) => [
    AckwrapIconAction(
      label: strings.copyLinks,
      icon: Icons.content_copy_rounded,
      size: AckwrapButtonSize.row,
      onPressed: loading || _copying ? null : () => _copy(item),
    ),
    AckwrapIconAction(
      label: strings.editEntry,
      icon: Icons.edit_outlined,
      size: AckwrapButtonSize.row,
      onPressed: loading ? null : () => _edit(item),
    ),
    AckwrapIconAction(
      label: strings.removeEntrance,
      icon: Icons.delete_outline,
      size: AckwrapButtonSize.row,
      variant: AckwrapButtonVariant.danger,
      onPressed: loading ? null : () => _delete(item),
    ),
  ];
}
