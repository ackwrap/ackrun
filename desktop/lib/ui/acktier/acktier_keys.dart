part of 'acktier_page.dart';

class _AckTierKeysPanel extends StatefulWidget {
  const _AckTierKeysPanel(this.api);

  final AckTierApi api;

  @override
  State<_AckTierKeysPanel> createState() => _AckTierKeysPanelState();
}

class _AckTierKeysPanelState extends State<_AckTierKeysPanel> {
  final _dialogs = SourceDialogScope();
  late Future<List<AckTierKey>> _keys = widget.api.keys();
  AckTierGeneratedKey? _createdKey;
  bool _keyVisible = false;

  @override
  void dispose() {
    _dialogs.dispose();
    super.dispose();
  }

  void _refresh() => setState(() {
    _keys = widget.api.keys();
  });

  Future<void> _create() async {
    final created = await _dialogs.show<AckTierGeneratedKey>(
      context,
      (_) => _AckTierCreateKeyDialog(api: widget.api, active: () => mounted),
    );
    if (!mounted || created == null) return;
    setState(() {
      _createdKey = created;
      _keyVisible = false;
      _keys = widget.api.keys();
    });
  }

  Future<void> _revoke(AckTierKey key) async {
    final revoked = await _dialogs.show<bool>(
      context,
      (_) => AdvancedEditDialog<bool>(
        title: strings.ackTierRevokeKey,
        label: strings.ackTierRevokeKey,
        active: () => mounted,
        variant: AckwrapButtonVariant.danger,
        content: (_) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 8,
          children: [Text(key.label), Text(strings.ackTierRevokeKeyHint)],
        ),
        submit: () async {
          await widget.api.revokeKey(key.id);
          return true;
        },
      ),
    );
    if (!mounted || revoked != true) return;
    setState(() {
      if (_createdKey?.id == key.id) _createdKey = null;
      _keys = widget.api.keys();
    });
    _ackTierSuccess(context, strings.ackTierKeyRevoked);
  }

  Future<void> _copy(String key) async {
    try {
      await Clipboard.setData(ClipboardData(text: key));
      if (mounted) _ackTierSuccess(context, strings.ackTierKeyCopied);
    } catch (_) {
      if (mounted) {
        AckwrapToastHost.show(
          context,
          strings.ackTierCopyFailed,
          kind: AckwrapToastKind.error,
        );
      }
    }
  }

  String _keyStatusLabel(AckTierKey key, DateTime now) {
    final expired = key.expiresAt?.isAfter(now) == false;
    final spent = !key.reusable && key.usedCount > 0;
    return switch ((key.revoked, expired, spent)) {
      (true, _, _) => strings.ackTierRevoked,
      (_, true, _) => strings.ackTierExpired,
      (_, _, true) => strings.ackTierKeyUsed,
      _ => strings.ackTierKeyValid,
    };
  }

  bool _keyIsActive(AckTierKey key, DateTime now) {
    final expired = key.expiresAt?.isAfter(now) == false;
    final spent = !key.reusable && key.usedCount > 0;
    return !key.revoked && !expired && !spent;
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<List<AckTierKey>>(
    future: _keys,
    builder: (context, snapshot) {
      final loading = snapshot.connectionState != ConnectionState.done;
      final now = DateTime.now();
      final items = snapshot.data ?? const <AckTierKey>[];
      final compact = _ackTierCompact(context);
      final t = AckwrapTokens.of(context);
      return Column(
        spacing: 8,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(strings.ackTierRequestHint),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              AckwrapActionButton(
                label: strings.ackTierCreateKey,
                variant: AckwrapButtonVariant.primary,
                size: compact
                    ? AckwrapButtonSize.toolbar
                    : AckwrapButtonSize.action,
                onPressed: loading ? null : _create,
              ),
              AckwrapActionButton(
                label: strings.refresh,
                icon: Icons.refresh_rounded,
                size: compact
                    ? AckwrapButtonSize.toolbar
                    : AckwrapButtonSize.action,
                onPressed: loading ? null : _refresh,
              ),
            ],
          ),
          if (_createdKey case final key?)
            _AckTierItem(
              title: strings.ackTierKeyCreated,
              lines: [strings.ackTierKeyOnce, if (_keyVisible) key.value],
              actions: [
                AckwrapActionButton(
                  label: strings.copy,
                  icon: Icons.content_copy_rounded,
                  onPressed: () => _copy(key.value),
                ),
                AckwrapActionButton(
                  label: _keyVisible
                      ? strings.ackTierHideKey
                      : strings.ackTierShowKey,
                  onPressed: () => setState(() => _keyVisible = !_keyVisible),
                ),
                AckwrapActionButton(
                  label: strings.close,
                  onPressed: () => setState(() => _createdKey = null),
                ),
              ],
            ),
          if (loading) const LinearProgressIndicator(),
          if (snapshot.hasError) _ackTierError(snapshot.error),
          if (!loading && items.isEmpty) Text(strings.ackTierNoKeys),
          if (items.isNotEmpty && compact)
            AckwrapMobileTable(
              key: const ValueKey('acktier-keys-mobile-table'),
              rowCount: items.length,
              rowIdentity: (row) => items[row].id,
              columns: [
                AckwrapMobileColumn(strings.ackTierKeys),
                AckwrapMobileColumn(
                  strings.actions,
                  width: 96,
                  align: TextAlign.center,
                  cellAlignment: Alignment.center,
                ),
                const AckwrapMobileColumn(
                  '',
                  width: 28,
                  cellAlignment: Alignment.center,
                  scaleWidth: false,
                  horizontalPadding: 0,
                ),
              ],
              cells: (context, row, scope) {
                final key = items[row];
                final statusLabel = _keyStatusLabel(key, now);
                final active = _keyIsActive(key, now);
                return [
                  AckwrapMobileTitleCell(
                    title: _ackTierName(key.label, key.id),
                    badge: AckwrapMobilePill(
                      statusLabel,
                      highlight: active,
                      color: key.revoked ? t.error : null,
                    ),
                    subtitle:
                        '${key.reusable ? strings.ackTierReusable : strings.ackTierSingleUse} · ${strings.ackTierUses}: ${key.usedCount}',
                  ),
                  if (!key.revoked)
                    AckwrapActionButton(
                      label: strings.ackTierRevokeKey,
                      size: AckwrapButtonSize.row,
                      onPressed: loading ? null : () => _revoke(key),
                    )
                  else
                    const Text('—', style: TextStyle(fontSize: 11)),
                  AckwrapMobileChevron(
                    expanded: scope.expanded,
                    onTap: scope.toggleExpanded,
                    label: strings.details,
                  ),
                ];
              },
              expandedBuilder: (context, row) {
                final key = items[row];
                return AckwrapMobileDetailDrawer(
                  items: [
                    AckwrapMobileDetailItem(
                      'ID',
                      SelectableText(
                        key.id,
                        style: const TextStyle(fontFamily: 'Consolas'),
                      ),
                    ),
                    AckwrapMobileDetailItem(
                      strings.ackTierUses,
                      Text('${key.usedCount}'),
                    ),
                    if (key.expiresAt != null)
                      AckwrapMobileDetailItem(
                        strings.ackTierExpires,
                        Text(_ackTierTime(context, key.expiresAt)),
                        fullWidth: true,
                      ),
                  ],
                  actions: [
                    if (!key.revoked)
                      AckwrapActionButton(
                        label: strings.ackTierRevokeKey,
                        size: AckwrapButtonSize.row,
                        variant: AckwrapButtonVariant.danger,
                        onPressed: loading ? null : () => _revoke(key),
                      ),
                  ],
                );
              },
            )
          else
            for (final key in items) _keyRow(context, key, now, loading),
        ],
      );
    },
  );

  Widget _keyRow(
    BuildContext context,
    AckTierKey key,
    DateTime now,
    bool loading,
  ) {
    final statusLabel = _keyStatusLabel(key, now);
    final active = _keyIsActive(key, now);
    return _AckTierItem(
      title: _ackTierName(key.label, key.id),
      badge: AckwrapStatusPill(
        label: statusLabel,
        isError: key.revoked,
        highlight: active,
      ),
      lines: [
        key.reusable ? strings.ackTierReusable : strings.ackTierSingleUse,
        '${strings.ackTierUses}: ${key.usedCount}',
        if (key.expiresAt != null)
          '${strings.ackTierExpires}: ${_ackTierTime(context, key.expiresAt)}',
      ],
      actions: [
        if (!key.revoked)
          AckwrapActionButton(
            label: strings.ackTierRevokeKey,
            onPressed: loading ? null : () => _revoke(key),
          ),
      ],
    );
  }
}

class _AckTierCreateKeyDialog extends StatefulWidget {
  const _AckTierCreateKeyDialog({required this.api, required this.active});

  final AckTierApi api;
  final bool Function() active;

  @override
  State<_AckTierCreateKeyDialog> createState() =>
      _AckTierCreateKeyDialogState();
}

class _AckTierCreateKeyDialogState extends State<_AckTierCreateKeyDialog> {
  final _label = TextEditingController();
  final _hours = TextEditingController(text: '24');
  bool _reusable = false;

  @override
  void dispose() {
    _label.dispose();
    _hours.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AdvancedEditDialog<AckTierGeneratedKey>(
    title: strings.ackTierCreateKey,
    label: strings.ackTierCreateKey,
    active: widget.active,
    content: (saving) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 10,
      children: [
        advancedTextField(strings.name, _label, enabled: !saving),
        advancedTextField(
          strings.ackTierKeyLifetime,
          _hours,
          enabled: !saving,
          keyboardType: TextInputType.number,
        ),
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          value: _reusable,
          title: Text(strings.ackTierReusable),
          onChanged: saving
              ? null
              : (value) => setState(() => _reusable = value == true),
        ),
      ],
    ),
    submit: () {
      final label = _label.text.trim();
      final hours = int.tryParse(_hours.text.trim());
      if (label.isEmpty ||
          label.runes.length > 64 ||
          hours == null ||
          hours < 1 ||
          hours > 720) {
        throw ApiException(strings.ackTierKeyValidation);
      }
      return widget.api.createKey(
        label: label,
        hours: hours,
        reusable: _reusable,
      );
    },
  );
}
