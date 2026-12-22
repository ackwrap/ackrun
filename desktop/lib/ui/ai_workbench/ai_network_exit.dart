part of 'ai_workbench_page.dart';

bool _localProviderAddress(String value) {
  final host = Uri.tryParse(value.trim())?.host.toLowerCase() ?? '';
  if (host == 'localhost') return true;
  final ip = InternetAddress.tryParse(host);
  if (ip == null) return false;
  if (ip.isLoopback) return true;
  final b = ip.rawAddress;
  return b.length == 16 &&
      b.take(10).every((v) => v == 0) &&
      b[10] == 255 &&
      b[11] == 255 &&
      b[12] == 127;
}

bool _exitChanged(RealtimeEvent event) =>
    event.runtimeStatus != null ||
    event.type == 'local.realtime.connected' ||
    event.type == 'local.proxy.changed' ||
    event.type == 'config.reconcile';

String? _networkError(Object? code) => switch (code) {
  'AI_EXIT_UNAVAILABLE' => strings.aiExitUnavailable,
  'AI_EXIT_LOCAL' => strings.aiExitLocal,
  'AI_NETWORK_TIMEOUT' ||
  'AI_MODELS_TIMEOUT' ||
  'AI_QUOTA_TIMEOUT' => strings.aiExitTimeout,
  'AI_NETWORK_CERTIFICATE' => strings.aiExitCertificate,
  'AI_NETWORK_TLS' => strings.aiExitTLS,
  'AI_NETWORK_DNS' => strings.aiExitDNS,
  'AI_NETWORK_CLOSED' => strings.aiExitClosed,
  'AI_NETWORK_CONNECT' => strings.aiExitConnect,
  'AI_NETWORK_CANCELLED' => strings.aiExitCancelled,
  'AI_NETWORK_FAILED' => strings.aiExitFailed,
  _ => null,
};

String _actualExit(Map trace) => [
  if (trace['actual_group'] case final String group) group,
  switch (trace['actual']) {
    'local' => strings.aiPresetLocal,
    'direct' => strings.direct,
    'node' => trace['node'] as String? ?? strings.aiExitUnknown,
    _ => strings.aiExitUnknown,
  },
].join(' → ');

String _connectionLabel(Map trace) => [
  if (trace['reused'] == true) strings.aiExitReused,
  "${trace['connect_ms']} ms",
].join(' · ');

String _exitSummary(Map trace) => [
  strings.aiExitActual,
  _actualExit(trace),
  if (trace['connect_ms'] != null) _connectionLabel(trace),
].join(' · ');

String _exitLabel(_Row? value, {bool inherit = false}) {
  final mode = value?['mode'] ?? (inherit ? 'inherit' : 'direct');
  return switch (mode) {
    'inherit' => strings.aiExitInherit,
    'direct' => strings.direct,
    'mixed' => strings.aiExitMixed,
    'node' => '${strings.aiExitNode} · ${value?['name'] ?? '—'}',
    'group' =>
      value?['group'] == 'proxy'
          ? strings.aiExitPrimary
          : '${strings.aiExitGroup} · ${value?['group'] ?? '—'}',
    _ => strings.aiExitUnavailable,
  };
}

extension _AiNetworkSettings on _AiWorkbenchPageState {
  _Row? get _defaultExit => workspaceSettings['network_exit'] as _Row?;

  void _invalidateExitTests() {
    _exitRevision++;
    _providerTests.clear();
  }

  void _setWorkbenchStatus(_Row next) {
    _status = next;
    // Compare the values, not map identities. Realtime refreshes also carry
    // usage data which should not discard a completed directory test.
    final signature = jsonEncode([
      _defaultExit,
      for (final p in providers)
        [p['id'], p['protocol'], p['base_url'], p['network_exit']],
    ]);
    if (_networkSignature != signature) _invalidateExitTests();
    _networkSignature = signature;
    if (available) Timer.run(_syncModelDirectories);
  }

  Widget _probeExit([_Row? provider]) {
    final id = provider?['id'] as String?;
    final call = widget.call;
    final mode =
        provider?['network_exit']?['mode'] ?? _defaultExit?['mode'] ?? 'direct';
    if (mode != 'direct' &&
        (_coreStatus == 'stopped' || _coreStatus == 'error')) {
      return Text(strings.aiExitUnavailable);
    }
    return _AiExitProbe(
      key: ValueKey('exit-$_exitRevision-$id'),
      id: id,
      run: _busy || call == null
          ? null
          : () async => _Row.from(
              await call(
                ManagementRoute.postAiPreview,
                body: {'action': 'network_probe', 'id': ?id},
              ) as Map,
            ),
    );
  }

  Widget _networkSettings() => AdvancedToolSection(
    title: strings.aiExitTitle,
    description: strings.aiExitHint,
    actions: const [],
    child: Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 10,
      runSpacing: 8,
      children: [
        Text('${strings.aiExitGlobal} · ${_exitLabel(_defaultExit)}'),
        _aiAction(
          key: const ValueKey('ai-network-exit'),
          label: strings.aiExitChange,
          icon: Icons.alt_route_outlined,
          onPressed: _busy || widget.call == null ? null : () => _changeExit(),
        ),
        if (_defaultExit?['mode'] == 'mixed') Text(strings.aiExitMixedHint),
        _probeExit(),
      ],
    ),
  );

  Widget _providerExit(_Row item) {
    final local = _localProviderAddress(item['base_url'] as String? ?? '');
    final value = item['network_exit'] as _Row?;
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 8,
      runSpacing: 6,
      children: [
        Text(
          local
              ? strings.aiExitLocal
              : [
                  strings.aiExitTitle,
                  _exitLabel(value, inherit: true),
                  if (value == null) _exitLabel(_defaultExit),
                ].join(' · '),
        ),
        if (!local)
          _aiAction(
            key: ValueKey('ai-provider-exit-${item['id']}'),
            label: strings.aiExitChange,
            icon: Icons.alt_route_outlined,
            onPressed: _busy || widget.call == null
                ? null
                : () => _changeExit(item),
          ),
        if (!local) _probeExit(item),
      ],
    );
  }

  Future<void> _changeExit([_Row? item]) async {
    final id = item?['id'] as String?;
    final result = await _pickExit(
      item == null ? _defaultExit : item['network_exit'],
      provider: item != null,
      save: (exit) async {
        await _edit({
          'action': 'network_exit',
          'id': ?id,
          'network_exit': exit,
        });
      },
    );
    if (mounted && result != null) {
      AckwrapToastHost.show(context, strings.aiExitSaved);
    }
  }

  Future<_Row?> _pickExit(
    _Row? value, {
    required bool provider,
    Future<void> Function(_Row)? save,
  }) async {
    final call = widget.call;
    if (call == null || !mounted) return null;
    return _showAiDialog<_Row>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _AiExitDialog(
        value: value,
        provider: provider,
        defaultExit: _defaultExit,
        events: widget.realtimeEvents,
        active: () => mounted && widget.call == call,
        load: () async => _Row.from(
          await call(
            ManagementRoute.postAiPreview,
            body: {'action': 'network_options'},
          ) as Map,
        ),
        save: save,
      ),
    );
  }
}

// Keep the IP in this widget only. An exit, core or page change disposes it
// and a late response from an earlier generation cannot overwrite a new one.
class _AiExitProbe extends StatefulWidget {
  const _AiExitProbe({super.key, required this.id, required this.run});
  final String? id;
  final Future<_Row> Function()? run;
  @override
  State<_AiExitProbe> createState() => _AiExitProbeState();
}

class _AiExitProbeState extends State<_AiExitProbe> {
  bool _loading = false;
  _Row? _result;
  String? _error;

  Future<void> _check() async {
    final run = widget.run;
    if (run == null || _loading) return;
    setState(() {
      _loading = true;
      _result = null;
      _error = null;
    });
    try {
      final result = await run();
      if (!mounted) return;
      if (result['ok'] == true && result['ip'] is String) {
        _result = result;
      } else {
        _error = _networkError(result['code']) ?? strings.aiExitFailed;
      }
    } catch (e) {
      if (mounted) _error = _accountError(e) ?? strings.aiExitFailed;
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme.bodySmall;
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 10,
      runSpacing: 6,
      children: [
        Tooltip(
          message: strings.aiExitProbeHint,
          child: _aiAction(
            key: ValueKey("ai-probe-${widget.id ?? 'default'}"),
            label: _loading ? strings.aiTesting : strings.aiExitProbe,
            icon: Icons.public,
            onPressed: _loading || widget.run == null ? null : _check,
          ),
        ),
        if (_error != null)
          Text(
            _error!,
            style: text?.copyWith(color: AckwrapTokens.of(context).error),
          ),
        if (_result case final result?) ...[
          SelectableText(
            "${strings.aiExitIP} · ${result['ip']} · ${result['latency_ms']} ms",
          ),
          if (result['network'] case final Map trace)
            Text(_exitSummary(trace), style: text),
          Text(strings.aiExitProbeHint, style: text),
        ],
      ],
    );
  }
}

class _AiExitDialog extends StatefulWidget {
  const _AiExitDialog({
    required this.value,
    required this.defaultExit,
    required this.provider,
    required this.events,
    required this.active,
    required this.load,
    this.save,
    this.onSelection,
  });
  final ValueChanged<_Row>? onSelection;
  final _Row? value, defaultExit;
  final bool provider;
  final bool Function() active;
  final Future<_Row> Function() load;
  final Future<void> Function(_Row)? save;
  final Stream<RealtimeEvent>? events;

  @override
  State<_AiExitDialog> createState() => _AiExitDialogState();
}

class _AiExitDialogState extends State<_AiExitDialog> {
  late _Row _choice =
      widget.value ?? {'mode': widget.provider ? 'inherit' : 'direct'};
  _Row _options = {};
  String _query = '';
  String? _error;
  bool _loading = false, _saving = false;
  StreamSubscription<RealtimeEvent>? _sub;
  int _ticket = 0;
  final _filter = TextEditingController();

  @override
  void initState() {
    super.initState();
    _sub = widget.events?.listen((event) {
      if (!_saving && _exitChanged(event)) {
        unawaited(_reload());
      }
    });
    unawaited(_reload());
  }

  @override
  void dispose() {
    _sub?.cancel();
    _filter.dispose();
    super.dispose();
  }

  Future<void> _reload() async {
    final ticket = ++_ticket;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      if (!widget.active()) throw ApiException(strings.aiUnavailable);
      final data = await widget.load();
      if (mounted && ticket == _ticket) _options = data;
    } catch (_) {
      if (mounted && ticket == _ticket) {
        _options = {};
        _error = strings.aiExitUnavailable;
      }
    } finally {
      if (mounted && ticket == _ticket) setState(() => _loading = false);
    }
  }

  Future<void> _submit() async {
    if (_loading || _saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      if (!widget.active()) throw ApiException(strings.aiUnavailable);
      await widget.save?.call(_choice);
      if (mounted) Navigator.pop(context, _choice);
    } catch (e) {
      if (!mounted) return;
      final message = _accountError(e) ?? advancedToolError(e);
      await _reload();
      if (mounted) setState(() => _error = message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _choose(_Row next) {
    setState(() {
      _choice = next;
      widget.onSelection?.call(next);
      _error = null;
      _query = '';
      _filter.clear();
    });
  }

  @override
  Widget build(BuildContext context) {
    final mode = _choice['mode'];
    final mixed = _options['mixed'] == true;
    final nodes = _rows(_options['nodes']);
    final groups = List<String>.from(_options['groups'] as List? ?? const []);
    final group = mode == 'group';
    final busy = _loading || _saving;
    final valid = switch (mode) {
      'mixed' => mixed,
      'node' => nodes.any((n) => n['uid'] == _choice['node_uid']),
      'group' => groups.contains(_choice['group']),
      'direct' => true,
      'inherit' => widget.provider,
      _ => false,
    };
    Widget option(String key, String label, bool enabled) => AckwrapChoice(
      key: ValueKey('ai-exit-$key'),
      label: label,
      selected: mode == key,
      onPressed: !enabled || busy ? null : () => _choose({'mode': key}),
    );
    final targets =
        <_Row>[
              if (group)
                for (final tag in groups)
                  {
                    'mode': 'group',
                    'group': tag,
                    'name': tag == 'proxy' ? strings.aiExitPrimary : tag,
                  }
              else if (mode == 'node')
                for (final n in nodes)
                  {
                    'mode': 'node',
                    'node_uid': n['uid'],
                    'name': n['name'],
                    'type': n['type'],
                  },
            ]
            .where(
              (n) => '${n['name']} ${n['type'] ?? n['group'] ?? ''}'
                  .toLowerCase()
                  .contains(_query),
            )
            .toList();
    final inline = widget.onSelection != null;
    final fields = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 10,
      children: [
        if (widget.provider)
          Text('${strings.aiExitGlobal} · ${_exitLabel(widget.defaultExit)}'),
        if (!inline) Text(strings.aiExitHint),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            if (widget.provider) option('inherit', strings.aiExitInherit, true),
            option('direct', strings.direct, true),
            option('mixed', strings.aiExitMixed, mixed),
            option('node', strings.aiExitNode, nodes.isNotEmpty),
            option('group', strings.aiExitGroup, groups.isNotEmpty),
          ],
        ),
        if (_loading)
          const LinearProgressIndicator()
        else if (_error == null && _options['running'] != true)
          Text(
            strings.aiExitStopped,
            style: Theme.of(context).textTheme.bodySmall,
          )
        else if (_error == null && !mixed)
          Text(
            strings.aiExitMixedRequired,
            style: Theme.of(context).textTheme.bodySmall,
          )
        else if (mode == 'mixed')
          Text(strings.aiExitMixedHint),
        if (mode == 'node' || group) ...[
          Text(group ? strings.aiExitGroupHint : strings.aiExitNodeHint),
          if (!valid &&
              !busy &&
              (_choice['node_uid'] != null || _choice['group'] != null))
            Text('${_exitLabel(_choice)} · ${strings.aiExitUnavailable}'),
          TextField(
            key: const ValueKey('ai-exit-search'),
            controller: _filter,
            enabled: !busy,
            decoration: InputDecoration(
              labelText: strings.aiExitSearch,
              prefixIcon: const Icon(Icons.search),
            ),
            onChanged: (v) => setState(() => _query = v.trim().toLowerCase()),
          ),
          if (targets.isEmpty)
            Text(strings.aiExitEmpty)
          else
            SizedBox(
              height: (targets.length * 54.0).clamp(54, 216).toDouble(),
              child: ListView.builder(
                itemCount: targets.length,
                itemBuilder: (_, index) {
                  final row = targets[index];
                  final field = group ? 'group' : 'node_uid';
                  final selected = row[field] == _choice[field];
                  return ListTile(
                    dense: true,
                    key: ValueKey('ai-exit-target-${row[field]}'),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 6),
                    selected: selected,
                    leading: Icon(
                      selected
                          ? Icons.check_circle
                          : Icons.radio_button_unchecked,
                    ),
                    title: Text(
                      [row['name'], if (!group) row['type']].join(' · '),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    onTap: busy
                        ? null
                        : () => setState(() {
                            _choice = {
                              'mode': mode,
                              field: row[field],
                              'name': row['name'],
                            };
                            widget.onSelection?.call(_choice);
                            _error = null;
                          }),
                  );
                },
              ),
            ),
        ],
        if (_error != null) AckwrapNotice(message: _error!, isError: true),
      ],
    );
    if (inline) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 6,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  strings.aiExitProvider,
                  style: Theme.of(context).textTheme.titleSmall,
                ),
              ),
              AckwrapIconAction(
                key: const ValueKey('ai-exit-refresh'),
                icon: Icons.refresh,
                label: strings.refresh,
                onPressed: busy ? null : _reload,
              ),
            ],
          ),
          fields,
        ],
      );
    }
    return PopScope(
      canPop: !_saving,
      child: AlertDialog(
        title: Text(
          widget.provider ? strings.aiExitProvider : strings.aiExitGlobal,
          style: Theme.of(context).textTheme.titleMedium,
        ),
        content: SizedBox(
          width: 530,
          child: SingleChildScrollView(child: fields),
        ),
        actions: [
          TextButton(
            key: const ValueKey('ai-exit-refresh'),
            onPressed: busy ? null : _reload,
            child: Text(strings.refresh),
          ),
          TextButton(
            onPressed: _saving ? null : () => Navigator.pop(context),
            child: Text(strings.cancel),
          ),
          FilledButton(
            key: const ValueKey('ai-exit-save'),
            onPressed: busy || !valid ? null : _submit,
            child: Text(strings.save),
          ),
        ],
      ),
    );
  }
}
