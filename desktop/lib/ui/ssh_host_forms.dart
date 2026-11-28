part of 'ssh_hosts_page.dart';

class _SshHostEditor extends StatefulWidget {
  const _SshHostEditor({
    required this.api,
    required this.entries,
    required this.credentials,
    required this.active,
    required this.host,
  });

  final SshHostsApi api;
  final NodeEntriesApi entries;
  final List<SshCredential> credentials;
  final bool Function() active;
  final SshHost? host;

  @override
  State<_SshHostEditor> createState() => _SshHostEditorState();
}

class _SshHostEditorState extends State<_SshHostEditor> {
  late final _name = TextEditingController(text: widget.host?.name);
  late final _group = TextEditingController(text: widget.host?.group);
  late final _address = TextEditingController(
    text: _addressHidden ? '' : widget.host?.host,
  );
  late final _port = TextEditingController(text: '${widget.host?.port ?? 22}');
  late final _username = TextEditingController(text: widget.host?.username);
  late final _terminal = TextEditingController(
    text: widget.host?.terminalType ?? 'xterm-256color',
  );
  late final _tags = TextEditingController(text: widget.host?.tags.join(', '));
  late final _notes = TextEditingController(text: widget.host?.notes);
  late int? _credential =
      widget.host?.credentialId ?? widget.credentials.firstOrNull?.id;
  late int? _entry = widget.host?.entryId;
  late bool _viaEntry = widget.host?.viaEntry ?? false;
  late bool _enabled = widget.host?.enabled ?? true;
  Future<List<NodeEntry>>? _entries;

  bool get _addressHidden => widget.host?.addressHidden == true;

  void _loadEntries() {
    final pending = widget.entries.list();
    setState(() {
      _entries = pending;
    });
  }

  @override
  void initState() {
    super.initState();
    if (_viaEntry) _entries = widget.entries.list();
  }

  @override
  void dispose() {
    for (final controller in [
      _name,
      _group,
      _address,
      _port,
      _username,
      _terminal,
      _tags,
      _notes,
    ]) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<SshHost> _save() async {
    final name = _name.text.trim();
    final address = _address.text.trim();
    final username = _username.text.trim();
    final credential = _credential;
    if (name.isEmpty ||
        username.isEmpty ||
        credential == null ||
        (!_addressHidden && address.isEmpty)) {
      throw ApiException(strings.fillInNameHostAddressUser);
    }
    final port = int.tryParse(_port.text.trim());
    if (port == null || port < 1 || port > 65535) {
      throw ApiException(strings.sshPortMustBeBetween1);
    }
    if (_viaEntry && _entry == null) {
      throw ApiException(strings.selectNodeEntranceOrSwitchTo);
    }
    final existingTags = widget.host?.tags;
    final tags = existingTags != null && _tags.text == existingTags.join(', ')
        ? existingTags
        : _tags.text
              .split(RegExp('[,，]'))
              .map((tag) => tag.trim())
              .where((tag) => tag.isNotEmpty)
              .toSet()
              .toList();
    return widget.api.saveHost(
      id: widget.host?.id,
      body: {
        'name': name,
        'group_name': _group.text.trim(),
        'host': address,
        if (_addressHidden) 'keep_host_address': true,
        'port': port,
        'username': username,
        'credential_id': credential,
        'connection_mode': _viaEntry ? 'node_exposure' : 'direct',
        if (_viaEntry) 'node_exposure_id': _entry,
        'terminal_type': _terminal.text.trim(),
        'enabled': _enabled,
        'tags': tags,
        'notes': _notes.text.trim(),
      },
    );
  }

  @override
  Widget build(BuildContext context) => AdvancedEditDialog<SshHost>(
    title: widget.host == null ? strings.addSshHost : strings.editSshHost,
    active: widget.active,
    submit: _save,
    content: (saving) => Column(
      spacing: 12,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        advancedTextField(strings.hostName, _name, enabled: !saving),
        advancedTextField(
          strings.group,
          _group,
          enabled: !saving,
          hint: strings.optional,
        ),
        advancedTextField(
          strings.hostAddress,
          _address,
          enabled: !saving && !_addressHidden,
          hint: _addressHidden
              ? strings.keepOriginalAddressChangedAfterClosing
              : strings.domainNameOrIp,
        ),
        advancedTextField(
          strings.sshPort,
          _port,
          enabled: !saving,
          keyboardType: TextInputType.number,
        ),
        advancedTextField(strings.sshUsername, _username, enabled: !saving),
        AckwrapSelect<int>(
          label: strings.credentials,
          value: widget.credentials.any((item) => item.id == _credential)
              ? _credential
              : null,
          items: [
            for (final item in widget.credentials)
              DropdownMenuItem(
                value: item.id,
                child: Text(
                  '${item.name} · ${item.authType.label}',
                  overflow: TextOverflow.ellipsis,
                ),
              ),
          ],
          onChanged: saving
              ? null
              : (value) => setState(() => _credential = value),
        ),
        AckwrapSelect<bool>(
          label: strings.connectionPath,
          value: _viaEntry,
          items: [
            DropdownMenuItem(value: false, child: Text(strings.direct)),
            DropdownMenuItem(
              value: true,
              child: Text(strings.throughNodeEntrance),
            ),
          ],
          onChanged: saving
              ? null
              : (value) => setState(() {
                  _viaEntry = value ?? false;
                  if (_viaEntry) _entries ??= widget.entries.list();
                }),
        ),
        if (_viaEntry) _entrySelect(saving),
        advancedTextField(strings.terminalType, _terminal, enabled: !saving),
        advancedTextField(
          strings.dnsTag2,
          _tags,
          enabled: !saving,
          hint: strings.separateWithComma,
        ),
        advancedTextField(strings.remarks, _notes, enabled: !saving, lines: 2),
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(strings.enableThisSshHost),
          value: _enabled,
          onChanged: saving
              ? null
              : (value) => setState(() => _enabled = value!),
        ),
      ],
    ),
  );

  Widget _entrySelect(bool saving) => FutureBuilder(
    future: _entries,
    builder: (context, snapshot) {
      final items =
          snapshot.data
              ?.where((item) => item.enabled && item.targetAvailable)
              .toList() ??
          const <NodeEntry>[];
      final original = widget.host?.entryId;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 8,
        children: [
          AckwrapSelect<int>(
            label: strings.nodeEntries,
            fieldKey: ValueKey(_entry),
            value: _entry,
            items: [
              if (original != null && !items.any((item) => item.id == original))
                DropdownMenuItem(
                  value: original,
                  child: Text(
                    widget.host!.entryName.isEmpty
                        ? strings.keepOriginalEntry
                        : strings.formerEntrance(
                            (widget.host!.entryName).toString(),
                          ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              for (final item in items)
                DropdownMenuItem(
                  value: item.id,
                  child: Text(item.name, overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged: saving
                ? null
                : (value) => setState(() => _entry = value),
            helperText: snapshot.connectionState != ConnectionState.done
                ? strings.readingAvailablePortals
                : items.isEmpty
                ? strings.noEntryAvailableButItCan
                : null,
          ),
          if (snapshot.hasError)
            AckwrapNotice(
              message: strings.readingNodeEntranceFailed(
                (advancedToolError(snapshot.error)).toString(),
              ),
              isError: true,
              actionLabel: strings.tryAgain,
              onAction: saving ? null : _loadEntries,
            ),
        ],
      );
    },
  );
}

class _SshCredentialEditor extends StatefulWidget {
  const _SshCredentialEditor({
    required this.api,
    required this.active,
    required this.credential,
  });

  final SshHostsApi api;
  final bool Function() active;
  final SshCredential? credential;

  @override
  State<_SshCredentialEditor> createState() => _SshCredentialEditorState();
}

class _SshCredentialEditorState extends State<_SshCredentialEditor> {
  late final _name = TextEditingController(text: widget.credential?.name);
  final _password = TextEditingController();
  final _passphrase = TextEditingController();
  late SshAuthType _auth = widget.credential?.authType ?? SshAuthType.password;
  String _privateKey = '';
  String? _pasteError;
  bool _pasting = false;

  bool get _canKeep =>
      widget.credential?.authType == _auth &&
      widget.credential?.hasSecret == true;

  @override
  void dispose() {
    _privateKey = '';
    _password.dispose();
    _passphrase.dispose();
    _name.dispose();
    super.dispose();
  }

  Future<void> _pasteKey() async {
    if (_pasting) return;
    setState(() {
      _pasting = true;
      _pasteError = null;
    });
    try {
      final key =
          (await Clipboard.getData(Clipboard.kTextPlain))?.text?.trim() ?? '';
      if (!mounted || !widget.active()) return;
      setState(() {
        if (key.isEmpty || key.length > 500 * 1024) {
          _pasteError = strings.clipboardDoesNotHavePrivateKey;
        } else {
          _privateKey = key;
        }
      });
    } catch (_) {
      if (mounted) setState(() => _pasteError = strings.readClipboardFailed);
    } finally {
      if (mounted) setState(() => _pasting = false);
    }
  }

  Future<SshCredential> _save() async {
    final name = _name.text.trim();
    if (name.isEmpty || name.runes.length > 128) {
      throw ApiException(strings.enterNameOfCertificateThatDoes);
    }
    if (_pasting) throw ApiException(strings.readingClipboardSaveItLater);
    final secret = _auth == SshAuthType.password ? _password.text : _privateKey;
    if (secret.isEmpty && !_canKeep) {
      throw ApiException(strings.fillInPasswordOrPastePrivate);
    }
    return widget.api.saveCredential(
      id: widget.credential?.id,
      name: name,
      authType: _auth,
      secret: secret,
      passphrase: secret.isEmpty ? '' : _passphrase.text,
    );
  }

  @override
  Widget build(BuildContext context) => AdvancedEditDialog<SshCredential>(
    title: widget.credential == null
        ? strings.newSshDocument
        : strings.editSshDocuments,
    active: widget.active,
    submit: _save,
    content: (saving) => Column(
      spacing: 12,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        advancedTextField(strings.nameOfCertificate, _name, enabled: !saving),
        AckwrapSelect<SshAuthType>(
          label: strings.authenticationType,
          value: _auth,
          items: [
            for (final item in SshAuthType.values)
              DropdownMenuItem(value: item, child: Text(item.label)),
          ],
          onChanged: saving || _pasting
              ? null
              : (value) {
                  if (value == null || value == _auth) return;
                  setState(() {
                    _auth = value;
                    _password.clear();
                    _passphrase.clear();
                    _privateKey = '';
                    _pasteError = null;
                  });
                },
        ),
        if (_auth == SshAuthType.password)
          advancedTextField(
            strings.sshPassword,
            _password,
            enabled: !saving,
            secret: true,
            hint: _canKeep ? strings.saveEmptyOriginalPassword : null,
          )
        else ...[
          Text(
            _privateKey.isNotEmpty
                ? strings.pastePrivateKeys
                : _canKeep
                ? strings.noNewPrivateKeyPastedKeep
                : strings.pastePrivateKeysFromClipboard,
          ),
          if (_pasteError case final error?)
            AckwrapNotice(message: error, isError: true),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              AckwrapActionButton(
                label: strings.pastePrivateKeys2,
                icon: Icons.content_paste_rounded,
                onPressed: saving || _pasting ? null : _pasteKey,
              ),
              if (_privateKey.isNotEmpty)
                AckwrapActionButton(
                  label: strings.clearThisInput,
                  onPressed: saving || _pasting
                      ? null
                      : () => setState(() {
                          _privateKey = '';
                          _passphrase.clear();
                          _pasteError = null;
                        }),
                ),
            ],
          ),
          advancedTextField(
            strings.privateKeyPassword,
            _passphrase,
            enabled: !saving && _privateKey.isNotEmpty,
            secret: true,
            hint: strings.optional,
          ),
        ],
      ],
    ),
  );
}

class _SshCredentialPasswordDialog extends StatefulWidget {
  const _SshCredentialPasswordDialog({
    required this.api,
    required this.credential,
  });

  final SshHostsApi api;
  final SshCredential credential;

  @override
  State<_SshCredentialPasswordDialog> createState() =>
      _SshCredentialPasswordDialogState();
}

class _SshCredentialPasswordDialogState
    extends State<_SshCredentialPasswordDialog> {
  late Future<String>? _password = widget.api.revealCredentialPassword(
    widget.credential.id,
  );

  @override
  Widget build(BuildContext context) => PopScope<void>(
    onPopInvokedWithResult: (didPop, _) {
      if (didPop) setState(() => _password = null);
    },
    child: AckwrapDialog(
      title: Text(strings.viewPassword),
      size: AckwrapDialogSize.small,
      focusClose: true,
      content: _password == null
          ? const SizedBox.shrink()
          : FutureBuilder<String>(
              future: _password,
              builder: (context, snapshot) => Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 12,
                children: [
                  Text(widget.credential.name),
                  if (snapshot.data case final password?)
                    AckwrapField(
                      label: strings.sshPassword,
                      child: SelectableText(password),
                    )
                  else if (snapshot.hasError)
                    AckwrapNotice(
                      message: strings.sshPasswordReadFailed,
                      isError: true,
                    )
                  else
                    Text(strings.loading),
                ],
              ),
            ),
      actions: [
        AckwrapActionButton(
          label: strings.close,
          onPressed: () => Navigator.of(context).pop(),
        ),
      ],
    ),
  );
}
