part of 'acktier_page.dart';

class _AckTierPublicationPanel extends StatefulWidget {
  const _AckTierPublicationPanel({
    required this.api,
    required this.files,
    required this.onPublished,
  });

  final AckTierPolicyApi api;
  final AckTierFiles files;
  final VoidCallback onPublished;

  @override
  State<_AckTierPublicationPanel> createState() =>
      _AckTierPublicationPanelState();
}

class _AckTierPublicationPanelState extends State<_AckTierPublicationPanel> {
  final _dialogs = SourceDialogScope();
  late Future<AckTierAuthorization?> _current = widget.api
      .currentAuthorization();
  late Future<List<AckTierPublication>> _history = widget.api.history();
  Object? _error;
  bool _busy = false;

  @override
  void dispose() {
    _dialogs.dispose();
    super.dispose();
  }

  void _refresh() => setState(() {
    _current = widget.api.currentAuthorization();
    _history = widget.api.history();
    _error = null;
  });

  Future<void> _run(Future<void> Function() operation) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await operation();
    } catch (error) {
      if (mounted) setState(() => _error = error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _reviewFile() => _run(() async {
    final source = await widget.files.readAuthorization();
    if (!mounted || source == null) return;
    final file = AckTierSignedAuthorization.fromSource(source);
    final preview = await widget.api.preview(file);
    if (!mounted) return;
    final authorization = preview.authorization;
    if (!preview.valid || authorization == null) {
      throw ApiException(
        _ackTierName(preview.reason, strings.ackTierPreviewRejected),
      );
    }
    final result = await _dialogs.show<({String version, bool idempotent})>(
      context,
      (_) => AdvancedEditDialog(
        title: strings.ackTierConfirmPublication,
        label: strings.ackTierPublish,
        size: AckwrapDialogSize.large,
        active: () => mounted,
        submit: () => widget.api.publish(file),
        content: (_) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 8,
          children: [
            Text(_ackTierAuthorizationLabel(context, authorization)),
            AckwrapNotice(
              message: preview.idempotent
                  ? strings.ackTierAlreadyCurrent(authorization.version)
                  : strings.ackTierPublicationEffect,
            ),
            _AckTierReview(review: preview.review, expandDiff: true),
          ],
        ),
      ),
    );
    if (!mounted || result == null) return;
    _ackTierSuccess(
      context,
      result.idempotent
          ? strings.ackTierAlreadyCurrent(result.version)
          : strings.ackTierPublished(result.version),
    );
    _refresh();
    widget.onPublished();
  });

  Future<void> _inspect(String version) => _run(() async {
    final review = await widget.api.version(version);
    if (!mounted) return;
    await _dialogs.show<void>(
      context,
      (dialogContext) => AckwrapDialog(
        size: AckwrapDialogSize.large,
        title: Text('${strings.ackTierPublicationDetails} · v$version'),
        content: _AckTierReview(review: review),
        actions: [
          AckwrapActionButton(
            label: strings.close,
            onPressed: () => Navigator.of(dialogContext).pop(),
          ),
        ],
      ),
    );
  });

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: 8,
    children: [
      FutureBuilder<AckTierAuthorization?>(
        future: _current,
        builder: (context, snapshot) => _AckTierItem(
          title: strings.ackTierCurrentAuthorization,
          lines: [
            if (snapshot.connectionState != ConnectionState.done)
              strings.checking
            else if (!snapshot.hasError)
              _ackTierAuthorizationLabel(context, snapshot.data),
          ],
          actions: [if (snapshot.hasError) _ackTierError(snapshot.error)],
        ),
      ),
      Text(strings.ackTierPublicationHint),
      Wrap(
        spacing: 8,
        runSpacing: 6,
        children: [
          AckwrapActionButton(
            label: strings.ackTierSelectAuthorization,
            icon: Icons.folder_open_rounded,
            variant: AckwrapButtonVariant.primary,
            onPressed: _busy ? null : _reviewFile,
          ),
          AckwrapActionButton(
            label: strings.refresh,
            icon: Icons.refresh_rounded,
            onPressed: _busy ? null : _refresh,
          ),
        ],
      ),
      if (_busy) const LinearProgressIndicator(),
      if (_error case final error?) _ackTierError(error),
      const Divider(height: 1),
      Text(
        strings.ackTierHistory,
        style: Theme.of(context).textTheme.titleSmall,
      ),
      FutureBuilder<List<AckTierPublication>>(
        future: _history,
        builder: (context, snapshot) {
          final loading = snapshot.connectionState != ConnectionState.done;
          if (loading) return const LinearProgressIndicator();
          if (snapshot.hasError) return _ackTierError(snapshot.error);
          final versions = snapshot.data ?? const <AckTierPublication>[];
          if (versions.isEmpty) return Text(strings.ackTierNoHistory);
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final item in versions)
                _AckTierItem(
                  title: _ackTierAuthorizationLabel(
                    context,
                    item.authorization,
                  ),
                  badge: item.active
                      ? AckwrapStatusPill(
                          label: strings.ackTierCurrent,
                          highlight: true,
                        )
                      : null,
                  lines: [
                    '${strings.ackTierPublishedAt}: ${_ackTierTime(context, item.publishedAt)}',
                    '${strings.ackTierDraftMembers}: ${item.members} · ${strings.ackTierCompiledRules}: ${item.rules}',
                  ],
                  actions: [
                    AckwrapActionButton(
                      label: strings.details,
                      onPressed: _busy
                          ? null
                          : () => _inspect(item.authorization.version),
                    ),
                  ],
                ),
            ],
          );
        },
      ),
    ],
  );
}
