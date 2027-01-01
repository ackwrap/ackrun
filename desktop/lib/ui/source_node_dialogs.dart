part of 'source_nodes.dart';

ButtonStyle _nodeDialogButton(BuildContext context, {double width = 52}) =>
    ackwrapButtonStyle(context, size: AckwrapButtonSize.action).copyWith(
      minimumSize: WidgetStatePropertyAll(
        Size(width, AckwrapTokens.of(context).controlHeight(32)),
      ),
      padding: const WidgetStatePropertyAll(
        EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      ),
    );

class _NodeDetailsDialog extends StatefulWidget {
  const _NodeDetailsDialog({
    required this.node,
    required this.api,
    required this.onPreferred,
  });

  final DesktopNode node;
  final NodeInspectionsApi? api;
  final VoidCallback? onPreferred;

  @override
  State<_NodeDetailsDialog> createState() => _NodeDetailsDialogState();
}

class _NodeDetailsDialogState extends State<_NodeDetailsDialog> {
  bool _copying = false;

  Future<void> _copy(NodeInspectionsApi api, int id) async {
    if (_copying || ModalRoute.of(context)?.isCurrent != true) return;
    setState(() => _copying = true);
    try {
      final link = await api.share(id);
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      await Clipboard.setData(ClipboardData(text: link));
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      AckwrapToastHost.show(
        context,
        strings.sharedLinkHasBeenCopiedSend,
        kind: AckwrapToastKind.success,
      );
    } catch (_) {
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        AckwrapToastHost.show(
          context,
          strings.canNotCopyThisMessageNode,
          kind: AckwrapToastKind.error,
        );
      }
    } finally {
      if (mounted) setState(() => _copying = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final node = widget.node;
    final api = widget.api;
    final id = node is LibraryNode ? node.id : null;
    final canShare = id != null && api != null;
    final theme = Theme.of(context);
    final t = AckwrapTokens.of(context);
    return AckwrapDialog(
      panelKey: const ValueKey('node-detail-dialog'),
      size: AckwrapDialogSize.large,
      focusClose: !canShare,
      title: Text(strings.nodeDetails),
      headerActions: [
        if (!t.mobile)
          AckwrapIconAction(
            label: node.preferred ? strings.undoPriority : strings.setPriority,
            icon: node.preferred
                ? Icons.star_rounded
                : Icons.star_border_rounded,
            onPressed: _copying || widget.onPreferred == null
                ? null
                : () {
                    Navigator.of(context).pop();
                    widget.onPreferred!();
                  },
          ),
        Tooltip(
          message: strings.copySharedLinkWithLinkSend,
          child: OutlinedButton(
            style: _nodeDialogButton(context, width: 97),
            autofocus: canShare,
            onPressed: canShare && !_copying ? () => _copy(api, id) : null,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 6,
              children: [
                Icon(Icons.share_outlined, size: 13),
                Text(strings.shareLinks),
              ],
            ),
          ),
        ),
      ],
      reserveScrollbarSpace: true,
      content: DefaultTextStyle.merge(
        style: theme.textTheme.bodyMedium,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AckwrapFlagText(strings.name2((_nodeName(node)).toString())),
            const SizedBox(height: 12),
            AckwrapFormColumns(
              columns: 2,
              minViewportWidth: 768,
              children: [
                Text(
                  strings.nodeUid(
                    LibraryNodeActions.supportsUid(node.uid)
                        ? node.uid
                        : strings.hidden,
                  ),
                ),
                Text(strings.fieldValue(strings.address, _nodeAddress(node))),
                Text(strings.agreement2((_nodeProtocol(node)).toString())),
                Text(strings.subscriptions6((_nodeSource(node)).toString())),
              ],
            ),
            const SizedBox(height: 16),
            DecoratedBox(
              decoration: BoxDecoration(
                color: t.base,
                borderRadius: BorderRadius.circular(t.radiusMedium),
              ),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: DefaultTextStyle.merge(
                  style: theme.textTheme.bodySmall?.copyWith(height: 4 / 3),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(strings.configureSummary),
                      Text(
                        strings.status2(
                          t.mobile
                              ? switch (_nodeStatus(node)) {
                                  'available' => strings.available2,
                                  'unavailable' => strings.notAvailable5,
                                  _ => strings.notTested,
                                }
                              : _nodeStatus(node),
                        ),
                      ),
                      Text(
                        strings.enabledPreferred(
                          node.enabled ? strings.yes : strings.no,
                          node.preferred ? strings.yes : strings.no,
                        ),
                      ),
                      Text(strings.update2((_nodeUpdated(node)).toString())),
                      Text(
                        strings
                            .fullConfigurationContainsConnectionInformationAnd,
                        style: TextStyle(color: t.secondary),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

typedef _RenameDraft = ({NodeRenameMode mode, String text, String replacement});

class _NodeRenameDialog extends StatefulWidget {
  const _NodeRenameDialog({required this.names});

  final List<String> names;

  @override
  State<_NodeRenameDialog> createState() => _NodeRenameDialogState();
}

class _NodeRenameDialogState extends State<_NodeRenameDialog> {
  final _form = GlobalKey<FormState>();
  final _text = TextEditingController();
  final _replacement = TextEditingController();
  var _mode = NodeRenameMode.prefix;

  @override
  void dispose() {
    _text.dispose();
    _replacement.dispose();
    super.dispose();
  }

  void _save() {
    if (!_form.currentState!.validate()) return;
    Navigator.of(context).pop<_RenameDraft>((
      mode: _mode,
      text: _text.text,
      replacement: _replacement.text,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final byLine = _mode == NodeRenameMode.lines;
    final replacement = _mode == NodeRenameMode.replace;
    final text = TextFormField(
      key: const ValueKey('node-rename-text'),
      controller: _text,
      minLines: byLine ? 8 : 1,
      maxLines: byLine ? 8 : 1,
      autocorrect: false,
      enableIMEPersonalizedLearning: false,
      decoration: InputDecoration(
        hintText: replacement ? strings.findText : _mode.label,
      ),
      validator: (value) {
        final input = value?.trim() ?? '';
        if (input.isEmpty) return strings.enterChanges;
        if (byLine) {
          final names = input.split(RegExp(r'\r?\n'));
          if (names.length != widget.names.length ||
              names.any((name) => name.trim().isEmpty)) {
            return strings.enterLineNameForEachSelected;
          }
        }
        return null;
      },
    );
    return AckwrapDialog(
      panelKey: const ValueKey('node-rename-dialog'),
      title: Text(strings.batchNameChanges(widget.names.length.toString())),
      focusClose: true,
      reserveScrollbarSpace: true,
      content: Form(
        key: _form,
        child: Column(
          spacing: 12,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AckwrapSelect<NodeRenameMode>(
              fieldKey: const ValueKey('node-rename-mode'),
              label: strings.renameMethod,
              showLabel: false,
              value: _mode,
              items: [
                for (final mode in NodeRenameMode.values)
                  DropdownMenuItem(value: mode, child: Text(mode.label)),
              ],
              onChanged: (mode) {
                if (mode == null || mode == _mode) return;
                setState(() {
                  _mode = mode;
                  _text.text = mode == NodeRenameMode.lines
                      ? widget.names.join('\n')
                      : '';
                  _replacement.clear();
                });
              },
            ),
            if (replacement)
              AckwrapFormColumns(
                columns: 2,
                minViewportWidth: 768,
                children: [
                  text,
                  TextFormField(
                    controller: _replacement,
                    autocorrect: false,
                    enableIMEPersonalizedLearning: false,
                    decoration: InputDecoration(hintText: strings.replaceWith),
                  ),
                ],
              )
            else
              text,
          ],
        ),
      ),
      actions: [
        OutlinedButton(
          style: _nodeDialogButton(context),
          onPressed: () => Navigator.of(context).pop(),
          child: Text(strings.cancel),
        ),
        OutlinedButton(
          style: _nodeDialogButton(context),
          onPressed: _save,
          child: Text(strings.save),
        ),
      ],
    );
  }
}

class _NodeDeleteDialog extends StatelessWidget {
  const _NodeDeleteDialog({required this.count, this.singleName});
  final int count;
  final String? singleName;

  @override
  Widget build(BuildContext context) => AckwrapDialog(
    size: AckwrapDialogSize.small,
    closable: false,
    title: Text(
      singleName == null ? strings.batchRemoveNode : strings.confirmDelete,
    ),
    content: Text(
      singleName == null
          ? strings.determinesToDeleteSelectedNodesAll(count.toString())
          : strings.confirmDeleteNamedItem(singleName!),
    ),
    actions: [
      OutlinedButton(
        autofocus: true,
        style: _nodeDialogButton(context),
        onPressed: () => Navigator.of(context).pop(),
        child: Text(strings.cancel),
      ),
      FilledButton(
        style: ackwrapButtonStyle(
          context,
          variant: AckwrapButtonVariant.danger,
        ),
        onPressed: () => Navigator.of(context).pop(true),
        child: Text(strings.delete),
      ),
    ],
  );
}
