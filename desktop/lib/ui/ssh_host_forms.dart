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
      throw const ApiException('请填写名称、主机地址、用户名，并选择凭据。');
    }
    final port = int.tryParse(_port.text.trim());
    if (port == null || port < 1 || port > 65535) {
      throw const ApiException('SSH 端口须介于 1 和 65535 之间。');
    }
    if (_viaEntry && _entry == null) {
      throw const ApiException('请选择节点入口，或改用直连。');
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
    title: widget.host == null ? '新增 SSH 主机' : '编辑 SSH 主机',
    active: widget.active,
    submit: _save,
    content: (saving) => Column(
      spacing: 12,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        advancedTextField('主机名称', _name, enabled: !saving),
        advancedTextField('分组', _group, enabled: !saving, hint: '可选'),
        advancedTextField(
          '主机地址',
          _address,
          enabled: !saving && !_addressHidden,
          hint: _addressHidden ? '保留原地址；关闭隐藏后可修改' : '域名或 IP',
        ),
        advancedTextField(
          'SSH 端口',
          _port,
          enabled: !saving,
          keyboardType: TextInputType.number,
        ),
        advancedTextField('SSH 用户名', _username, enabled: !saving),
        AckwrapSelect<int>(
          label: '凭据',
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
          label: '连接路径',
          value: _viaEntry,
          items: const [
            DropdownMenuItem(value: false, child: Text('直连')),
            DropdownMenuItem(value: true, child: Text('通过节点入口')),
          ],
          onChanged: saving
              ? null
              : (value) => setState(() {
                  _viaEntry = value ?? false;
                  if (_viaEntry) _entries ??= widget.entries.list();
                }),
        ),
        if (_viaEntry) _entrySelect(saving),
        advancedTextField('终端类型', _terminal, enabled: !saving),
        advancedTextField('标签', _tags, enabled: !saving, hint: '用逗号分隔'),
        advancedTextField('备注', _notes, enabled: !saving, lines: 2),
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('启用此 SSH 主机'),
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
            label: '节点入口',
            fieldKey: ValueKey(_entry),
            value: _entry,
            items: [
              if (original != null && !items.any((item) => item.id == original))
                DropdownMenuItem(
                  value: original,
                  child: Text(
                    widget.host!.entryName.isEmpty
                        ? '保留原入口'
                        : '${widget.host!.entryName}（原入口）',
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
                ? '正在读取可用入口…'
                : items.isEmpty
                ? '暂无可用入口，可在「节点入口」中添加。'
                : null,
          ),
          if (snapshot.hasError)
            AckwrapNotice(
              message: '读取节点入口失败：${advancedToolError(snapshot.error)}',
              isError: true,
              actionLabel: '重试',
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
          _pasteError = '剪贴板没有可用的私钥文本，或文本过大。';
        } else {
          _privateKey = key;
        }
      });
    } catch (_) {
      if (mounted) setState(() => _pasteError = '无法读取剪贴板。');
    } finally {
      if (mounted) setState(() => _pasting = false);
    }
  }

  Future<SshCredential> _save() async {
    final name = _name.text.trim();
    if (name.isEmpty || name.runes.length > 128) {
      throw const ApiException('请输入不超过 128 字的凭据名称。');
    }
    if (_pasting) throw const ApiException('正在读取剪贴板，请稍后再保存。');
    final secret = _auth == SshAuthType.password ? _password.text : _privateKey;
    if (secret.isEmpty && !_canKeep) {
      throw const ApiException('请填写密码或粘贴私钥。');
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
    title: widget.credential == null ? '新建 SSH 凭据' : '编辑 SSH 凭据',
    active: widget.active,
    submit: _save,
    content: (saving) => Column(
      spacing: 12,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        advancedTextField('凭据名称', _name, enabled: !saving),
        AckwrapSelect<SshAuthType>(
          label: '认证类型',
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
            'SSH 密码',
            _password,
            enabled: !saving,
            secret: true,
            hint: _canKeep ? '留空保留原密码' : null,
          )
        else ...[
          Text(
            _privateKey.isNotEmpty
                ? '已粘贴私钥'
                : _canKeep
                ? '未粘贴新私钥，保留原值'
                : '请从剪贴板粘贴私钥',
          ),
          if (_pasteError case final error?)
            AckwrapNotice(message: error, isError: true),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              AckwrapActionButton(
                label: '粘贴私钥',
                icon: Icons.content_paste_rounded,
                onPressed: saving || _pasting ? null : _pasteKey,
              ),
              if (_privateKey.isNotEmpty)
                AckwrapActionButton(
                  label: '清除本次输入',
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
            '私钥口令',
            _passphrase,
            enabled: !saving && _privateKey.isNotEmpty,
            secret: true,
            hint: '可选',
          ),
        ],
      ],
    ),
  );
}
