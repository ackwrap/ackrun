part of 'acktier_page.dart';

class _AckTierStartDialog extends StatefulWidget {
  const _AckTierStartDialog({
    required this.active,
    required this.files,
    required this.start,
    required this.initialUrl,
    required this.initialTrustPath,
  });

  final bool Function() active;
  final AckTierFiles files;
  final Future<AckTierStatus> Function(String, String, String, String?) start;
  final String initialUrl, initialTrustPath;

  @override
  State<_AckTierStartDialog> createState() => _AckTierStartDialogState();
}

class _AckTierStartDialogState extends State<_AckTierStartDialog> {
  late final _url = TextEditingController(text: widget.initialUrl);
  final _key = TextEditingController();
  late final _path = TextEditingController(text: widget.initialTrustPath);
  final _content = TextEditingController();
  bool _useContent = false;
  String? _pasteError;
  bool _pasting = false;
  bool _obscure = true;

  Future<void> _paste() async {
    setState(() => _pasting = true);
    try {
      final clipboard = await Clipboard.getData(Clipboard.kTextPlain);
      if (!mounted) return;
      final input = tier.parseSmartJoinInput(clipboard?.text ?? '');
      if (input.isEmpty) {
        _pasteError = strings.ackTierInvalidInvite;
        return;
      }
      if (input.trustJson case final trust?) {
        AckTierApiLocal.validateOwnerTrust(trust);
      }
      _pasteError = null;
      if (input.serverUrl case final server?) {
        if (server != _url.text.trim()) {
          _path.clear();
          _content.clear();
          _useContent = false;
        }
        _url.text = server;
      }
      if (input.serverUrl != null || input.authKey != null) {
        _key.text = input.authKey ?? '';
      }
      if (input.trustJson case final trust?) {
        _useContent = true;
        _content.text = trust;
      } else if (input.hasBundledTrust) {
        _content.clear();
        _path.clear();
        _useContent = false;
      }
    } on ApiException catch (error) {
      _pasteError = error.message;
    } on PlatformException {
      if (mounted) _pasteError = strings.clipboardUnavailable;
    } finally {
      if (mounted) setState(() => _pasting = false);
    }
  }

  @override
  void dispose() {
    _url.dispose();
    _key.dispose();
    _path.dispose();
    _content.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: _key,
    builder: (_, value, _) => AdvancedEditDialog<AckTierStatus>(
      title: strings.ackTierStart,
      label: value.text.trim().isEmpty
          ? strings.ackTierSubmitJoinRequest
          : strings.ackTierStart,
      active: widget.active,
      canSubmit: !_pasting,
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
          // The standalone enrollment widget promises automatic startup after
          // approval. Ackwrap requires an explicit retry, and supports a path
          // on a remote backend as well as the public trust document.
          cockpit.Material(
            type: cockpit.MaterialType.transparency,
            child: tier.CockpitField(
              label: strings.ackTierOptionalKey,
              controller: _key,
              enabled: !saving && !_pasting,
              obscureText: _obscure,
              autocorrect: false,
              enableSuggestions: false,
              errorText: _pasteError,
              suffixIcon: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: strings.paste,
                    onPressed: saving || _pasting ? null : _paste,
                    icon: const Icon(Icons.content_paste_rounded, size: 18),
                  ),
                  IconButton(
                    tooltip: _obscure
                        ? strings.showPassword
                        : strings.hidePassword,
                    onPressed: saving
                        ? null
                        : () => setState(() => _obscure = !_obscure),
                    icon: Icon(
                      _obscure
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
                      size: 18,
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (value.text.trim().isEmpty) Text(strings.ackTierKeylessTrustHint),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(strings.ackTierTrustContent),
            value: _useContent,
            onChanged: saving ? null : (v) => setState(() => _useContent = v),
          ),
          if (_useContent)
            _TrustInput(
              files: widget.files,
              controller: _content,
              saving: saving,
            )
          else ...[
            advancedTextField(
              strings.ackTierTrustFile,
              _path,
              enabled: !saving,
            ),
            Text(strings.ackTierBackendTrustPath),
          ],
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
        return widget.start(
          url,
          _key.text.trim(),
          _useContent ? '' : _path.text.trim(),
          _useContent ? _content.text : null,
        );
      },
    ),
  );
}

class _TrustInput extends StatefulWidget {
  const _TrustInput({
    required this.files,
    required this.controller,
    required this.saving,
  });

  final AckTierFiles files;
  final TextEditingController controller;
  final bool saving;

  @override
  State<_TrustInput> createState() => _TrustInputState();
}

class _TrustInputState extends State<_TrustInput> {
  Object? _error;

  Future<void> _pickFile() async {
    try {
      final text = await widget.files.readOwnerTrust();
      if (!mounted || widget.saving || text == null) return;
      widget.controller.text = AckTierApiLocal.validateOwnerTrust(text);
      setState(() => _error = null);
    } on ApiException catch (error) {
      if (mounted) setState(() => _error = error);
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    spacing: 10,
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      AckwrapActionButton(
        label: strings.ackTierImportTrust,
        icon: Icons.folder_open_rounded,
        onPressed: widget.saving ? null : _pickFile,
      ),
      if (_error != null) _ackTierError(_error),
      TextField(
        key: const ValueKey('acktier-trust-json-input'),
        controller: widget.controller,
        enabled: !widget.saving,
        minLines: 4,
        maxLines: 8,
        decoration: const InputDecoration(
          hintText: '{"publicKey":"...","minimumVersion":1}',
        ),
      ),
    ],
  );
}
