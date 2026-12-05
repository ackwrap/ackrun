part of 'acktier_page.dart';

class _AckTierPolicyEditor extends StatefulWidget {
  const _AckTierPolicyEditor({
    required this.api,
    required this.files,
    required this.active,
    required this.fromActive,
    this.original,
  });

  final AckTierPolicyApi api;
  final AckTierFiles files;
  final bool Function() active;
  final bool fromActive;
  final AckTierDraft? original;

  @override
  State<_AckTierPolicyEditor> createState() => _AckTierPolicyEditorState();
}

class _AckTierPolicyEditorState extends State<_AckTierPolicyEditor> {
  late final _name = TextEditingController(text: widget.original?.info.name);
  late final _note = TextEditingController(text: widget.original?.info.note);
  late final _source = TextEditingController(text: widget.original?.source);
  bool _import = false;
  bool _rebase = false;
  bool _busy = false;
  Object? _error;
  AckTierPolicyAnalysis? _analysis;

  @override
  void dispose() {
    _name.dispose();
    _note.dispose();
    _source.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() operation) async {
    if (_busy || !widget.active()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await operation();
    } catch (error) {
      if (mounted && widget.active()) setState(() => _error = error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pick() => _run(() async {
    final source = await widget.files.readPolicy();
    if (!mounted || !widget.active() || source == null) return;
    setState(() {
      _source.text = source;
      _analysis = null;
    });
  });

  Future<void> _validate() => _run(() async {
    setState(() => _analysis = null);
    final result = await widget.api.validate(_source.text);
    if (mounted && widget.active()) setState(() => _analysis = result);
  });

  Future<AckTierDraft> _submit() {
    final name = _name.text.trim();
    final note = _note.text.trim();
    if (name.runes.length > 64 || note.runes.length > 240) {
      throw ApiException(strings.ackTierDraftMetadataLimit);
    }
    final original = widget.original;
    return original == null
        ? widget.api.create(
            name: name,
            note: note,
            fromActive: widget.fromActive,
            source: _import ? _source.text : null,
          )
        : widget.api.update(
            original.info,
            name: name,
            note: note,
            rebase: _rebase,
            source: _source.text,
          );
  }

  @override
  Widget build(BuildContext context) {
    final creating = widget.original == null;
    return AdvancedEditDialog<AckTierDraft>(
      title: creating ? strings.ackTierNewDraft : strings.ackTierEditPolicy,
      size: AckwrapDialogSize.large,
      active: widget.active,
      canSubmit: !_busy,
      submit: _submit,
      content: (saving) {
        final enabled = !_busy && !saving;
        return Column(
          spacing: 10,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            advancedTextField(
              strings.name,
              _name,
              enabled: enabled,
              hint: strings.ackTierDefaultDraftName,
            ),
            advancedTextField(
              strings.remarks,
              _note,
              enabled: enabled,
              lines: 2,
            ),
            if (creating)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: _import,
                title: Text(strings.ackTierImportPolicy),
                onChanged: enabled
                    ? (value) => setState(() => _import = value == true)
                    : null,
              ),
            if (creating && !_import)
              Text(
                widget.fromActive
                    ? strings.ackTierFromActive
                    : strings.ackTierFromInitial,
              ),
            if (!creating || _import) ...[
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: AckwrapActionButton(
                  label: strings.ackTierReadPolicy,
                  icon: Icons.folder_open_rounded,
                  onPressed: enabled ? _pick : null,
                ),
              ),
              AckwrapField(
                label: 'policy.json',
                child: TextField(
                  key: const ValueKey('acktier-policy-source'),
                  controller: _source,
                  enabled: enabled,
                  minLines: 6,
                  maxLines: 12,
                  style: const TextStyle(fontFamily: 'monospace'),
                  autocorrect: false,
                  enableSuggestions: false,
                  onChanged: (_) => setState(() => _analysis = null),
                ),
              ),
              if (widget.original?.analysis.baseStale == true)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: _rebase,
                  title: Text(strings.ackTierRebase),
                  onChanged: enabled
                      ? (value) => setState(() => _rebase = value == true)
                      : null,
                ),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: AckwrapActionButton(
                  label: strings.ackTierValidatePolicy,
                  onPressed: enabled && _source.text.trim().isNotEmpty
                      ? _validate
                      : null,
                ),
              ),
            ],
            if (_busy) const LinearProgressIndicator(),
            if (_error case final error?) _ackTierError(error),
            if ((!creating || _import) && _analysis != null)
              _AckTierAnalysisView(analysis: _analysis!),
          ],
        );
      },
    );
  }
}
