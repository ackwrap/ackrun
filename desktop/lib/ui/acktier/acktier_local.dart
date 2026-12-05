part of 'acktier_page.dart';

class _AckTierLocalPanel extends StatefulWidget {
  const _AckTierLocalPanel(this.api, this.files);

  final AckTierApi api;
  final AckTierFiles files;

  @override
  State<_AckTierLocalPanel> createState() => _AckTierLocalPanelState();
}

class _AckTierLocalPanelState extends State<_AckTierLocalPanel> {
  final _dialogs = SourceDialogScope();
  AckTierStatus? _status;
  Object? _error;
  bool _busy = false;
  String _lastUrl = '';
  String _lastTrustPath = '';
  _AckTierLocalTab _tab = _AckTierLocalTab.peers;

  @override
  void initState() {
    super.initState();
    unawaited(_run(widget.api.status));
  }

  @override
  void dispose() {
    _dialogs.dispose();
    super.dispose();
  }

  Future<void> _run(
    Future<AckTierStatus> Function() operation, {
    bool readBack = false,
  }) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final status = await operation();
      if (mounted) setState(() => _status = status);
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = error);
      if (readBack) await _readBack();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<AckTierStatus?> _readBack() async {
    try {
      final status = await widget.api.status();
      if (mounted) setState(() => _status = status);
      return status;
    } on ApiException {
      // Keep the original operation error visible.
      return null;
    }
  }

  Future<void> _start() async {
    if (_lastUrl.isEmpty) {
      try {
        final preferences = await widget.api.preferences();
        _lastUrl = preferences.serverUrl;
      } on ApiException {
        // The form can still be opened with a manually entered address.
      }
      if (!mounted) return;
    }
    final status = await _dialogs.show<AckTierStatus>(
      context,
      (_) => _AckTierStartDialog(
        active: () => mounted,
        initialUrl: _lastUrl,
        initialTrustPath: _lastTrustPath,
        start: (url, key, path) async {
          _lastUrl = url;
          _lastTrustPath = path;
          try {
            return await widget.api.start(
              serverUrl: url,
              authKey: key,
              trustPath: path,
            );
          } catch (error) {
            final confirmed = mounted ? await _readBack() : null;
            if (error is ApiException &&
                error.statusCode == 409 &&
                confirmed?.awaitingAuthorization == true) {
              return confirmed!;
            }
            rethrow;
          }
        },
      ),
    );
    if (mounted && status != null) {
      setState(() {
        _status = status;
        _error = null;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final status = _status;
    final state = status?.state;
    final label = switch (state) {
      AckTierState.running => strings.running,
      AckTierState.stopped => strings.stopped,
      AckTierState.reconnecting => strings.ackTierReconnecting,
      AckTierState.error => strings.error,
      AckTierState.unsupported => strings.ackTierUnsupportedStatus,
      _ => _busy ? strings.checking : strings.unknown,
    };
    final mode = switch (status?.mode) {
      'standalone' => strings.ackTierStandalone,
      'shared' => strings.ackTierSharedTun,
      _ => '',
    };
    final canStart =
        state == AckTierState.stopped || state == AckTierState.error;
    final canStop =
        state == AckTierState.running ||
        state == AckTierState.reconnecting ||
        state == AckTierState.error;
    final canRestart =
        state == AckTierState.running || state == AckTierState.reconnecting;
    final supported =
        state != null && state != AckTierState.unsupported;
    return AdvancedToolSection(
      title: strings.ackTierLocal,
      description: strings.ackTierLocalDescription,
      actions: [
        AckwrapActionButton(
          label: strings.refresh,
          icon: Icons.refresh_rounded,
          onPressed: _busy ? null : () => _run(widget.api.status),
        ),
        if (canRestart)
          AckwrapActionButton(
            label: strings.ackTierRestart,
            icon: Icons.restart_alt_rounded,
            onPressed: _busy
                ? null
                : () => _run(widget.api.restart, readBack: true),
          ),
        if (canStop)
          AckwrapActionButton(
            label: strings.ackTierStop,
            icon: Icons.stop_rounded,
            onPressed: _busy
                ? null
                : () => _run(widget.api.stop, readBack: true),
          ),
        if (canStart)
          AckwrapActionButton(
            label: strings.ackTierStart,
            icon: Icons.play_arrow_rounded,
            variant: AckwrapButtonVariant.primary,
            onPressed: _busy ? null : _start,
          ),
      ],
      child: Column(
        spacing: 12,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_busy) const LinearProgressIndicator(),
          Wrap(
            spacing: 10,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              AckwrapStatusPill(
                label: status?.awaitingAuthorization == true
                    ? strings.ackTierAwaitingApproval
                    : label,
                highlight: state == AckTierState.running,
                isError: state == AckTierState.error,
              ),
              if (mode.isNotEmpty) Text(mode),
              if (status != null && status.interfaceName.isNotEmpty)
                SelectableText(status.interfaceName),
              if (supported)
                for (final tab in _AckTierLocalTab.values)
                  ChoiceChip(
                    label: Text(tab.label),
                    selected: _tab == tab,
                    onSelected: (_) => setState(() => _tab = tab),
                  ),
            ],
          ),
          if (_error case final error?)
            _ackTierError(error)
          else if (status?.awaitingAuthorization == true)
            AckwrapNotice(message: strings.ackTierAwaitingOwner)
          else if (state == AckTierState.error)
            AckwrapNotice(message: strings.ackTierRuntimeError, isError: true)
          else if (state == AckTierState.unsupported)
            Text(strings.ackTierUnsupported),
          if (supported) ...[
            const Divider(height: 1),
            _AckTierLocalWorkbench(
              api: widget.api,
              files: widget.files,
              tab: _tab,
              onTabChanged: (next) => setState(() => _tab = next),
              busy: _busy,
              onStatusUpdated: (next) => setState(() {
                _status = next;
                _error = null;
              }),
            ),
          ],
        ],
      ),
    );
  }
}

class _AckTierStartDialog extends StatefulWidget {
  const _AckTierStartDialog({
    required this.active,
    required this.start,
    required this.initialUrl,
    required this.initialTrustPath,
  });

  final bool Function() active;
  final Future<AckTierStatus> Function(String url, String key, String path)
  start;
  final String initialUrl, initialTrustPath;

  @override
  State<_AckTierStartDialog> createState() => _AckTierStartDialogState();
}

class _AckTierStartDialogState extends State<_AckTierStartDialog> {
  late final _url = TextEditingController(text: widget.initialUrl);
  final _key = TextEditingController();
  late final _trust = TextEditingController(text: widget.initialTrustPath);

  @override
  void initState() {
    super.initState();
    _key.addListener(_keyChanged);
  }

  void _keyChanged() => setState(() {});

  @override
  void dispose() {
    _url.dispose();
    _key.dispose();
    _trust.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AdvancedEditDialog<AckTierStatus>(
    title: strings.ackTierStart,
    label: _key.text.trim().isEmpty
        ? strings.ackTierSubmitJoinRequest
        : strings.ackTierStart,
    active: widget.active,
    content: (saving) => Column(
      spacing: 12,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        advancedTextField(
          strings.ackTierServerUrl,
          _url,
          enabled: !saving,
          hint: 'https://mesh.example.com',
        ),
        advancedTextField(
          strings.ackTierOptionalKey,
          _key,
          enabled: !saving,
          secret: true,
        ),
        advancedTextField(strings.ackTierTrustFile, _trust, enabled: !saving),
        if (_key.text.trim().isEmpty) Text(strings.ackTierKeylessTrustHint),
        Text(strings.ackTierBackendTrustPath),
      ],
    ),
    submit: () {
      final url = _url.text.trim();
      final parsed = Uri.tryParse(url);
      if (parsed == null ||
          !const {'http', 'https'}.contains(parsed.scheme) ||
          parsed.host.isEmpty ||
          parsed.userInfo.isNotEmpty ||
          parsed.hasQuery ||
          parsed.hasFragment) {
        throw ApiException(strings.ackTierInvalidUrl);
      }
      return widget.start(url, _key.text.trim(), _trust.text.trim());
    },
  );
}
