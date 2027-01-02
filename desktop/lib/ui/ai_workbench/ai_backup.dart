part of 'ai_workbench_page.dart';

class AiBackupFiles {
  const AiBackupFiles();
  Future<File?> choose() async {
    final selected = await FilePicker.pickFile(
      dialogTitle: strings.aiBackupImport,
      type: FileType.custom,
      allowedExtensions: ['json'],
      windowsOptions: const WindowsOptions(lockParentWindow: true),
    );
    if (selected == null) return null;
    if (selected.uri.scheme != 'file') throw const FormatException();
    return File.fromUri(selected.uri);
  }

  Future<Uint8List> read(File file) async {
    if (await FileSystemEntity.type(file.path, followLinks: false) !=
            FileSystemEntityType.file ||
        await file.length() > 8 << 20) {
      throw const FormatException();
    }
    final bytes = await file
        .openRead(0, (8 << 20) + 1)
        .fold(BytesBuilder(copy: false), (b, chunk) => b..add(chunk));
    if (bytes.length > 8 << 20) throw const FormatException();
    return bytes.takeBytes();
  }

  Future<bool> save(Uint8List bytes) async {
    return await FilePicker.saveFile(
          dialogTitle: strings.aiBackupExport,
          fileName: 'ackwrap-ai-${DateTime.now().millisecondsSinceEpoch}.json',
          mimeType: 'application/json',
          bytes: bytes,
          windowsOptions: const WindowsOptions(lockParentWindow: true),
        ) !=
        null;
  }
}

extension _AiBackups on _AiWorkbenchPageState {
  Widget _backupSettings() {
    Widget button(String mode, String label, IconData icon) => _aiAction(
      key: ValueKey('ai-backup-$mode'),
      label: label,
      icon: icon,
      onPressed: _busy || widget.call == null
          ? null
          : () => _backupDialog(mode),
    );
    return AdvancedToolSection(
      title: strings.aiBackupTitle,
      description: strings.aiBackupDescription,
      actions: const [],
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          button(
            'export',
            strings.aiBackupExport,
            Icons.file_download_outlined,
          ),
          button('import', strings.aiBackupImport, Icons.file_upload_outlined),
          if (_status['can_undo'] == true)
            button('undo', strings.aiBackupUndo, Icons.undo),
        ],
      ),
    );
  }

  Future<void> _backupDialog(String mode) async {
    final call = widget.call;
    if (call == null) return;
    File? file;
    if (mode == 'import') {
      try {
        file = await widget.backupFiles.choose();
      } catch (_) {
        if (mounted) _updateState(() => _error = strings.aiBackupInvalid);
        return;
      }
      if (!mounted || file == null || widget.call == null) return;
    }
    if (!mounted) return;
    final done = await _showAiDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _AiBackupDialog(
        mode: mode,
        file: file,
        files: widget.backupFiles,
        active: () => mounted && widget.call != null,
        call: call,
      ),
    );
    if (!mounted || done != true) return;
    if (mode != 'export') {
      await _send(ManagementRoute.getAiStatus);
      if (!mounted) return;
    }
    AckwrapToastHost.show(context, switch (mode) {
      'export' => strings.aiBackupSaved,
      'undo' => strings.aiBackupUndone,
      _ => strings.aiBackupDone,
    });
  }
}

class _AiBackupDialog extends StatefulWidget {
  const _AiBackupDialog({
    required this.mode,
    required this.file,
    required this.files,
    required this.active,
    required this.call,
  });
  final String mode;
  final File? file;
  final AiBackupFiles files;
  final bool Function() active;
  final AiCall call;
  @override
  State<_AiBackupDialog> createState() => _AiBackupDialogState();
}

class _AiBackupDialogState extends State<_AiBackupDialog> {
  final _pass = TextEditingController(), _check = TextEditingController();
  final _choices = <String, String>{};
  final _parts = <String>{};
  _Row? _manifest;
  List<_Row> _pending = [];
  bool _private = false, _busy = false, _tried = false;
  String? _error;
  _Row? _preview;
  bool get _import => widget.mode == 'import';
  bool get _export => widget.mode == 'export';
  @override
  void initState() {
    super.initState();
    if (_import) unawaited(_submit('preview'));
    if (_export) unawaited(_submit('manifest'));
  }

  @override
  void dispose() {
    _pass.dispose();
    _check.dispose();
    super.dispose();
  }

  String _failure(Object err) => switch (err) {
    FormatException() ||
    ApiException(code: 'AI_ARCHIVE') => strings.aiBackupInvalid,
    ApiException(code: 'AI_PLAN_CHANGED') => strings.aiBackupChanged,
    ApiException(code: 'AI_NEW_KEY') => strings.aiBackupKeyConflict,
    ApiException(code: 'AI_IN_USE') => strings.aiBackupInUse,
    ApiException(code: 'AI_RESOURCE_ASSIGNED') => strings.aiBackupAssigned,
    ApiException(code: 'AI_ROUTE_CYCLE' || 'AI_ROUTE' || 'AI_REFERENCED') =>
      strings.aiBackupReferences,
    _ => strings.aiBackupFailed,
  };
  Future<void> _submit(String action) async {
    if (_busy || !mounted) return;
    if (action == 'export' &&
        _private &&
        (_pass.text.trim().isEmpty || _check.text != _pass.text)) {
      setState(() => _error = strings.aiBackupMismatch);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      Uint8List? raw;
      if (_import) {
        raw = await widget.files.read(widget.file!);
        if (!mounted) return;
        if (action == 'preview') {
          final envelope = jsonDecode(utf8.decode(raw));
          if (envelope is! Map) throw const FormatException();
          _private = envelope['sealed'] != null;
          if (_private && _pass.text.isEmpty) {
            _tried = true;
            return;
          }
        }
      }
      if (!mounted || !widget.active()) throw const ApiException('');
      final res = _Row.from(
        await widget.call(
          ManagementRoute.postAiBackup,
          body: {
            'action': action,
            if (action == 'export') ...{
              'private': _private,
              'plan': _manifest!['plan'],
              'parts': _parts.toList(),
            },
            if (action != 'manifest' && _private) 'password': _pass.text,
            if (raw != null) 'archive': base64Encode(raw),
            if (_import) 'choices': Map.of(_choices),
            if (action == 'apply') 'plan': _preview!['plan'],
          },
        ) as Map,
      );
      if (!mounted) return;
      if (action == 'manifest') {
        _manifest = res;
        final counts = _Row.from(res['counts'] as Map);
        final before = _parts.toList();
        _parts.clear();
        for (final k in before.isEmpty ? counts.keys : before) {
          if ((counts[k] ?? 0) > 0) _selectPart(k, true);
        }
        return;
      }
      if (action == 'preview') {
        _preview = res;
        _tried = true;
        return;
      }
      if (action == 'export') {
        if (!widget.active()) throw const ApiException('');
        if (!await widget.files.save(base64Decode(res['archive'] as String))) {
          return;
        }
      }
      if (action == 'apply') {
        _pending = _rows(res['items'])
            .where((r) => r['pending'] == true)
            .toList();
        if (_pending.isNotEmpty) return;
      }
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        _tried = true;
        _error = _failure(e);
        if (_export && e is ApiException && e.code == 'AI_PLAN_CHANGED') {
          _manifest = null;
        }
        if (action == 'apply' ||
            action == 'preview' &&
                e is ApiException &&
                e.code == 'AI_PLAN_CHANGED') {
          _preview = null;
          _choices.clear();
        }
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _kind(String kind) => switch (kind) {
    'provider' => strings.aiBackupProvider,
    'profile' => strings.aiBackupProfile,
    'project' => strings.aiBackupProject,
    'resource' => strings.aiBackupResource,
    'budget' => strings.aiBackupBudget,
    _ => strings.aiBackupRoute,
  };
  void _selectPart(String key, bool selected) {
    final required = _Row.from(_manifest?['requires'] as Map? ?? {});
    if (selected) {
      if (!_parts.add(key)) return;
      for (final dep in required[key] as List? ?? []) {
        _selectPart(dep as String, true);
      }
    } else if (_parts.remove(key)) {
      for (final e in required.entries) {
        if ((e.value as List).contains(key)) _selectPart(e.key, false);
      }
    }
  }

  Widget _exportParts() {
    final counts = _Row.from(_manifest!['counts'] as Map);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 6,
      children: [
        Wrap(
          spacing: 6,
          children: [
            for (final key in [
              'provider',
              'route',
              'profile',
              'project',
              'budget',
              'resource',
            ])
              AckwrapChoice(
                key: ValueKey('ai-export-$key'),
                label: '${_kind(key)} · ${counts[key] ?? 0}',
                selected: _parts.contains(key),
                onPressed: _busy || (counts[key] ?? 0) == 0
                    ? null
                    : () => setState(
                        () => _selectPart(key, !_parts.contains(key)),
                      ),
              ),
          ],
        ),
        if ((_manifest!['requires'] as Map?)?.isNotEmpty == true)
          Text(strings.aiBackupDependency),
        Text(strings.aiBackupExclusions),
      ],
    );
  }

  String _field(String key) => switch (key) {
    'name' => strings.aiName,
    'models' => strings.aiModels,
    'endpoint' => strings.aiBackupEndpoint,
    'pricing' => strings.aiBackupPrices,
    'timeout' => strings.aiBackupTimeout,
    'targets' => strings.aiTarget,
    'strategy' => strings.aiBackupStrategy,
    'clients' => strings.aiClients,
    'description' => strings.aiResourceDescription,
    'path' => strings.aiBackupLocation,
    'favorite' => strings.aiPickerFavorites,
    'definition' => strings.aiResourceBody,
    'daily' => strings.aiBackupDaily,
    'monthly' => strings.aiBackupMonthly,
    _ => strings.aiBackupConflict,
  };

  Widget _item(_Row item) {
    final kind = _kind(item['kind'] as String);
    final fields = List<String>.from(item['differences'] as List? ?? []);
    final state = switch (item['state']) {
      'new' => strings.aiBackupNew,
      'same' => strings.aiBackupSame,
      'index' => strings.aiBackupIndex,
      'missing' => strings.aiBackupReferences,
      _ => strings.aiBackupConflict,
    };
    final key = item['key'] as String;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            [
              kind,
              if ((item['name'] ?? '') != '') item['name'],
              state,
              if (item['pending'] == true) strings.aiBackupPending,
            ].join(' · '),
          ),
          if (fields.isNotEmpty)
            Text(
              '${strings.aiBackupChangedFields} · ${fields.map(_field).join(' / ')}',
            ),
          if (item['copy_name'] != null)
            Text('${strings.aiBackupCopiedAs} · ${item['copy_name']}'),
          if (item['state'] == 'conflict')
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                for (final option in {
                  'skip': strings.aiBackupSkip,
                  if (item['can_copy'] == true) 'copy': strings.aiBackupCopy,
                  'replace': strings.aiBackupReplace,
                }.entries)
                  AckwrapChoice(
                    key: ValueKey('ai-choice-$key-${option.key}'),
                    label: option.value,
                    selected: (_choices[key] ?? item['choice']) == option.key,
                    onPressed: _busy
                        ? null
                        : () {
                            if (option.key == 'skip') {
                              _choices.remove(key);
                            } else {
                              _choices[key] = option.key;
                            }
                            unawaited(_submit('preview'));
                          },
                  ),
              ],
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final items = _rows(_preview?['items']);
    final changes = _preview?['changes'] as int? ?? 0;
    if (_pending.isNotEmpty) {
      return PopScope(
        canPop: false,
        child: AlertDialog(
          title: Text(strings.aiBackupDone),
          content: SizedBox(
            width: 540,
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 8,
                children: [
                  Text(strings.aiBackupOpenItems),
                  for (final item in _pending)
                    Text(
                      [
                        _kind(item['kind'] as String),
                        item['copy_name'] ?? item['name'],
                        item['state'] == 'index'
                            ? strings.aiBackupIndex
                            : item['state'] == 'missing'
                            ? strings.aiBackupReferences
                            : strings.aiBackupPending,
                      ].join(' · '),
                    ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              key: const ValueKey('ai-backup-done'),
              onPressed: () => Navigator.pop(context, true),
              child: Text(strings.close),
            ),
          ],
        ),
      );
    }
    final action = _import
        ? (_preview == null || _error != null ? 'preview' : 'apply')
        : _export && _manifest == null
        ? 'manifest'
        : widget.mode;
    final title = _export
        ? strings.aiBackupExport
        : _import
        ? strings.aiBackupReview
        : strings.aiBackupUndo;
    final label = switch (action) {
      'apply' => strings.aiBackupApply,
      'manifest' => strings.aiBackupRetry,
      'preview' => _tried ? strings.aiBackupRetry : strings.aiBackupReview,
      _ => title,
    };
    return PopScope(
      canPop: !_busy,
      child: AlertDialog(
        title: Stack(
          clipBehavior: Clip.none,
          children: [
            Text(title),
            if (_busy)
              const Positioned(
                left: 0,
                right: 0,
                bottom: -8,
                child: LinearProgressIndicator(minHeight: 2),
              ),
          ],
        ),
        content: SizedBox(
          width: 540,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 10,
              children: [
                if (_export) ...[
                  Text(strings.aiBackupDescription),
                  if (_manifest != null) _exportParts(),
                  ackwrapSwitch(
                    context,
                    key: const ValueKey('ai-backup-private'),
                    title: Text(strings.aiBackupPrivate),
                    value: _private,
                    onChanged: _busy
                        ? null
                        : (v) => setState(() {
                            _private = v;
                            _error = null;
                            _pass.clear();
                            _check.clear();
                          }),
                  ),
                ],
                if (_private && (_export || _preview == null)) ...[
                  Text(
                    _export
                        ? strings.aiBackupPrivateHint
                        : strings.aiBackupPrivateOpen,
                  ),
                  advancedTextField(
                    strings.aiBackupPass,
                    _pass,
                    secret: true,
                    enabled: !_busy,
                    key: const ValueKey('ai-backup-pass'),
                  ),
                  if (_export)
                    advancedTextField(
                      strings.aiBackupCheck,
                      _check,
                      secret: true,
                      enabled: !_busy,
                      key: const ValueKey('ai-backup-check'),
                    ),
                ],
                if (widget.mode == 'undo') Text(strings.aiBackupUndoHint),
                if (_import && _preview != null) ...[
                  Text(strings.aiBackupHint),
                  Text(
                    changes == 0
                        ? strings.aiBackupNoChange
                        : '${strings.aiBackupCount} · $changes',
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  for (final item in items) _item(item),
                ],
                if (_error != null)
                  AckwrapNotice(message: _error!, isError: true),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: _busy ? null : () => Navigator.pop(context, false),
            child: Text(strings.cancel),
          ),
          FilledButton(
            key: const ValueKey('ai-backup-confirm'),
            onPressed:
                _busy ||
                    action == 'apply' && changes == 0 ||
                    action == 'export' && _parts.isEmpty
                ? null
                : () => _submit(action),
            child: Text(label),
          ),
        ],
      ),
    );
  }
}
