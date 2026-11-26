part of 'dns_page.dart';

class _ServerEditor extends StatefulWidget {
  const _ServerEditor({
    required this.existing,
    required this.protectedBy,
    required this.commit,
    this.preset,
  });

  final DnsServer? existing;
  final String? protectedBy;
  final _DnsCommit commit;
  final _DnsPreset? preset;

  @override
  State<_ServerEditor> createState() => _ServerEditorState();
}

class _ServerEditorState extends State<_ServerEditor> {
  final _form = GlobalKey<FormState>();
  late String _type = widget.existing?.type ?? widget.preset?.$3 ?? 'https';
  late bool _enabled = widget.existing?.enabled ?? true;
  String _tag = '';
  String? _replacement;
  late String _detour = widget.existing?.detour ?? widget.preset?.$5 ?? '';
  static const _customDetour = '\n';
  late String _detourChoice = const {'', 'direct', 'proxy'}.contains(_detour)
      ? _detour
      : _customDetour;

  Future<void> _save() => widget.commit(
    (api) => api.saveServer(
      existing: widget.existing,
      tag: _tag,
      type: _type,
      enabled: _enabled,
      detour: _detourChoice == _customDetour ? _detour : _detourChoice,
      replacementAddress: _type == 'local' ? null : _replacement,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final existing = widget.existing;
    final protectedBy = widget.protectedBy;
    final canChangeEnabled = existing?.enabled != true || protectedBy == null;
    final initialDetour = dnsSafeLabel(
      existing?.detour ?? widget.preset?.$5 ?? '',
    );
    final types = ['udp', 'tcp', 'https', 'tls', 'quic', 'h3', 'local'];
    return _DnsChangeDialog(
      panelKey: const ValueKey('dns-server-panel'),
      title: existing == null ? '新增 DNS 服务器' : '编辑 DNS 服务器',
      form: _form,
      onSubmit: _save,
      content: _fields([
        AckwrapFormColumns(
          columns: 3,
          minViewportWidth: 768,
          minColumnWidth: 130,
          children: [
            if (existing != null)
              _dnsReadOnly('Tag', _label(existing.tag), focusable: true)
            else
              AckwrapField(
                label: 'Tag',
                child: TextFormField(
                  key: const ValueKey('dns-server-tag'),
                  initialValue: widget.preset?.$2,
                  decoration: const InputDecoration(errorMaxLines: 2),
                  validator: (value) {
                    final tag = value!.trim();
                    return tag.isEmpty ||
                            tag.toLowerCase() == 'fakeip' ||
                            dnsSafeLabel(tag) == null
                        ? '请输入有效的 Tag，不能使用保留的 fakeip。'
                        : null;
                  },
                  onSaved: (value) => _tag = value!.trim(),
                ),
              ),
            _dropdown<String>(
              key: const ValueKey('dns-server-type'),
              label: '类型',
              value: _type,
              choices: {for (final type in types) type: type},
              onChanged: existing == null
                  ? (value) => setState(() => _type = value)
                  : null,
            ),
            if (_type == 'local')
              _dnsReadOnly('地址', '系统解析器')
            else
              AckwrapField(
                label: '地址',
                child: TextFormField(
                  key: const ValueKey('dns-server-address'),
                  initialValue: widget.preset?.$4,
                  obscureText: true,
                  enableSuggestions: false,
                  enableIMEPersonalizedLearning: false,
                  autocorrect: false,
                  decoration: InputDecoration(
                    hintText: existing == null
                        ? _type == 'https' || _type == 'h3'
                              ? 'resolver.example'
                              : '192.0.2.53'
                        : '留空保留原地址',
                    helperText: existing == null
                        ? null
                        : '当前：${existing.addressLabel}',
                    helperMaxLines: 2,
                    errorMaxLines: 2,
                  ),
                  validator: (value) {
                    final address = value!.trim();
                    return address.isEmpty && existing != null
                        ? null
                        : dnsServerAddressError(address, _type);
                  },
                  onSaved: (value) {
                    final address = value!.trim();
                    _replacement = address.isEmpty ? null : address;
                  },
                ),
              ),
            _dnsReadOnly(
              'Address Resolver',
              _label(existing?.addressResolver ?? '', empty: ''),
            ),
            _dnsReadOnly(
              'Address Strategy',
              _label(existing?.addressStrategy ?? '', empty: '留空'),
            ),
            _dnsReadOnly(
              'Strategy',
              _label(existing?.strategy ?? '', empty: '留空'),
            ),
            _dropdown(
              key: const ValueKey('dns-server-detour-choice'),
              label: 'Detour',
              value: _detourChoice,
              choices: const {
                '': '默认出站',
                'direct': 'direct',
                'proxy': 'proxy',
                _customDetour: '自定义出站…',
              },
              onChanged: (value) => setState(() => _detourChoice = value),
            ),
            _dnsReadOnly('Client Subnet', existing?.clientSubnetLabel ?? ''),
            Padding(
              padding: EdgeInsets.only(
                top: MediaQuery.sizeOf(context).width >= 768 ? 6 : 0,
              ),
              child: AckwrapCheckbox(
                label: '启用',
                inline: true,
                value: _enabled,
                onChanged: canChangeEnabled
                    ? (value) => setState(() => _enabled = value)
                    : null,
              ),
            ),
          ],
        ),
        if (!canChangeEnabled) _DnsHint('$protectedBy，当前不能停用。'),
        if (_detourChoice == _customDetour)
          AckwrapField(
            label: '自定义出站',
            child: TextFormField(
              key: const ValueKey('dns-server-detour'),
              initialValue: initialDetour,
              decoration: InputDecoration(
                helperText: initialDetour == null ? '原值已隐藏；留空保留。' : null,
                helperMaxLines: 2,
                errorMaxLines: 2,
              ),
              validator: (value) {
                final detour = value!.trim();
                return dnsSafeLabel(detour) == null ||
                        detour == 'block' ||
                        detour == 'reject'
                    ? '请填写有效的出站标签，不支持 block 或 reject。'
                    : null;
              },
              onSaved: (value) {
                final detour = value!.trim();
                _detour = detour.isEmpty && initialDetour == null
                    ? existing!.detour
                    : detour;
              },
            ),
          ),
      ]),
    );
  }
}

class _HostEditor extends StatefulWidget {
  const _HostEditor({required this.existing, required this.commit});

  final DnsHost? existing;
  final _DnsCommit commit;

  @override
  State<_HostEditor> createState() => _HostEditorState();
}

class _HostEditorState extends State<_HostEditor> {
  final _form = GlobalKey<FormState>();
  late bool _enabled = widget.existing?.enabled ?? true;
  String _domain = '', _comment = '';
  List<String> _addresses = const [];

  Future<void> _save() => widget.commit(
    (api) => api.saveHost(
      existing: widget.existing,
      domain: _domain,
      addresses: _addresses,
      enabled: _enabled,
      comment: _comment,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final existing = widget.existing;
    final initialComment = dnsSafeLabel(existing?.comment ?? '');
    return _DnsChangeDialog(
      panelKey: const ValueKey('dns-host-panel'),
      title: existing == null ? '新增 Hosts 映射' : '编辑 Hosts 映射',
      form: _form,
      onSubmit: _save,
      content: _fields([
        _DnsFormField(
          '精确域名',
          help: '不支持通配符；国际化域名请填写 punycode。',
          child: TextFormField(
            key: const ValueKey('dns-host-domain'),
            initialValue: existing?.domain,
            decoration: const InputDecoration(
              hintText: '例如 api.example.com',
              errorMaxLines: 2,
            ),
            validator: (value) => dnsHostDomainError(value!),
            onSaved: (value) => _domain = value!.trim(),
          ),
        ),
        _DnsFormField(
          '返回地址',
          help: '每行一个 IPv4 或 IPv6，最多 16 个；也可用逗号分隔。',
          child: _DnsTextArea(
            fieldKey: const ValueKey('dns-host-addresses'),
            value: existing?.addresses.join('\n'),
            hint: '192.0.2.10\n2001:db8::10',
            height: 104,
            validator: (value) =>
                dnsHostAddressError(splitDnsHostAddresses(value!)),
            onSaved: (value) => _addresses = splitDnsHostAddresses(value!),
          ),
        ),
        AckwrapField(
          label: '备注',
          child: TextFormField(
            key: const ValueKey('dns-host-comment'),
            initialValue: initialComment,
            decoration: InputDecoration(
              hintText: '可选',
              helperText: initialComment == null ? '原备注已隐藏；留空保留。' : null,
              errorMaxLines: 2,
            ),
            validator: (value) =>
                value!.trim().runes.length > 200 ? '备注不能超过 200 个字符。' : null,
            onSaved: (value) {
              final comment = value!.trim();
              _comment = comment.isEmpty && initialComment == null
                  ? existing!.comment
                  : comment;
            },
          ),
        ),
        AckwrapCheckbox(
          label: '保存后启用此映射',
          inline: true,
          value: _enabled,
          onChanged: (value) => setState(() => _enabled = value),
        ),
      ], spacing: 16),
    );
  }
}

class _DomainRuleEditor extends StatefulWidget {
  const _DomainRuleEditor({
    required this.existing,
    required this.availableServers,
    required this.newPriority,
    required this.commit,
  });

  final DnsRule? existing;
  final List<DnsServer> availableServers;
  final int newPriority;
  final _DnsCommit commit;

  @override
  State<_DomainRuleEditor> createState() => _DomainRuleEditorState();
}

class _DomainRuleEditorState extends State<_DomainRuleEditor> {
  final _form = GlobalKey<FormState>();
  late final _original = widget.existing?.domainMatch;
  late String _condition = _original?.condition ?? 'domain_suffix';
  late String _server =
      widget.availableServers
          .where((server) => server.tag == widget.existing?.server)
          .firstOrNull
          ?.tag ??
      '';
  late bool _enabled = widget.existing?.enabled ?? true;
  late bool _disableCache = widget.existing?.disableCache ?? false;
  List<String> _values = const [];
  int _ttl = 0;
  String? _clientSubnet;

  List<String> _splitValues(String value) => value
      .split('\n')
      .map((line) => line.trim())
      .where((line) => line.isNotEmpty)
      .toList(growable: false);

  Future<void> _save() => widget.commit(
    (api) => api.saveRule(
      existing: widget.existing,
      newPriority: widget.newPriority,
      server: widget.availableServers.firstWhere(
        (server) => server.tag == _server,
      ),
      condition: _condition,
      values: _values,
      enabled: _enabled,
      disableCache: _disableCache,
      rewriteTtl: _ttl,
      clientSubnet: _clientSubnet,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final existing = widget.existing;
    final subnet = existing?.clientSubnetLabel ?? '';
    final hiddenSubnet = subnet.startsWith('无效');
    final t = AckwrapTokens.of(context);
    final choices = {
      '': '请选择 Server',
      for (final server in widget.availableServers)
        if (server.tag.isNotEmpty) server.tag: _label(server.tag),
    };
    return _DnsChangeDialog(
      panelKey: const ValueKey('dns-rule-panel'),
      title: existing == null ? '新增 DNS 规则' : '编辑 DNS 规则',
      form: _form,
      saveVariant: AckwrapButtonVariant.primary,
      onSubmit: _save,
      content: _fields([
        AckwrapFormColumns(
          columns: 2,
          minViewportWidth: 768,
          columnGap: 16,
          rowGap: 16,
          children: [
            _dropdown<String>(
              key: const ValueKey('dns-rule-condition'),
              label: '匹配条件',
              value: _condition,
              choices: {
                for (final item in dnsDomainConditions.keys) item: item,
              },
              onChanged: (value) => setState(() => _condition = value),
            ),
            _dropdown<String>(
              key: const ValueKey('dns-rule-server'),
              label: 'DNS Server',
              value: _server,
              choices: choices,
              onChanged: (value) => setState(() => _server = value),
              validator: (value) => value == '' ? '请选择已启用的服务器。' : null,
            ),
          ],
        ),
        _DnsFormField(
          '匹配值',
          help: '每行一个值。',
          child: _DnsTextArea(
            fieldKey: const ValueKey('dns-rule-values'),
            value: _original?.values.join('\n'),
            hint: 'baidu.com\nqq.com',
            height: 121,
            validator: (value) =>
                dnsRuleValuesError(_condition, _splitValues(value!)),
            onSaved: (value) => _values = _splitValues(value!),
          ),
        ),
        AckwrapFormColumns(
          columns: 2,
          minViewportWidth: 768,
          columnGap: 16,
          rowGap: 16,
          children: [
            AckwrapField(
              label: 'Rewrite TTL',
              child: TextFormField(
                key: const ValueKey('dns-rule-ttl'),
                initialValue: '${existing?.rewriteTtl ?? 0}',
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  hintText: '0 表示不改写',
                  errorMaxLines: 2,
                ),
                validator: (text) {
                  final number = _ttlValue(text);
                  return number == null || number < 0 || number > 0xffffffff
                      ? '请输入 0–4294967295 的整数。'
                      : null;
                },
                onSaved: (text) => _ttl = _ttlValue(text)!,
              ),
            ),
            AckwrapField(
              label: 'Client Subnet',
              child: TextFormField(
                key: const ValueKey('dns-rule-subnet'),
                initialValue: hiddenSubnet ? '' : subnet,
                decoration: InputDecoration(
                  hintText: '例如 203.0.113.0/24，可留空',
                  helperText: hiddenSubnet ? '原值已隐藏；留空保留。' : null,
                  errorMaxLines: 2,
                ),
                validator: (value) => dnsClientSubnetError(value ?? ''),
                onSaved: (value) {
                  final text = (value ?? '').trim();
                  _clientSubnet = hiddenSubnet && text.isEmpty ? null : text;
                },
              ),
            ),
          ],
        ),
        DecoratedBox(
          decoration: BoxDecoration(
            color: t.card,
            border: Border.all(color: t.line),
            borderRadius: BorderRadius.circular(t.radiusLarge),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            child: Wrap(
              spacing: 24,
              runSpacing: 12,
              children: [
                AckwrapCheckbox(
                  label: '启用规则',
                  inline: true,
                  value: _enabled,
                  onChanged: (value) => setState(() => _enabled = value),
                ),
                AckwrapCheckbox(
                  label: '禁用此规则的 DNS 缓存',
                  inline: true,
                  value: _disableCache,
                  onChanged: (value) => setState(() => _disableCache = value),
                ),
              ],
            ),
          ),
        ),
      ], spacing: 16),
    );
  }

  int? _ttlValue(String? value) {
    final text = value?.trim() ?? '';
    return text.isEmpty ? 0 : int.tryParse(text, radix: 10);
  }
}

class _DnsFormField extends StatelessWidget {
  const _DnsFormField(this.label, {required this.child, required this.help});
  final String label, help;
  final Widget child;
  @override
  Widget build(BuildContext context) => AckwrapField(
    label: label,
    child: _fields([child, _DnsHint(help)], spacing: 4),
  );
}

class _DnsTextArea extends StatelessWidget {
  const _DnsTextArea({
    required this.fieldKey,
    required this.value,
    required this.height,
    required this.hint,
    required this.validator,
    required this.onSaved,
  });
  final Key fieldKey;
  final String? value;
  final String hint;
  final double height;
  final FormFieldValidator<String> validator;
  final FormFieldSetter<String> onSaved;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    return SizedBox(
      height: height,
      child: TextFormField(
        key: fieldKey,
        initialValue: value,
        expands: true,
        maxLines: null,
        textAlignVertical: TextAlignVertical.top,
        autocorrect: false,
        enableSuggestions: false,
        enableIMEPersonalizedLearning: false,
        decoration: InputDecoration(
          hintText: hint,
          errorMaxLines: 2,
          enabledBorder: t.dark
              ? t.fieldBorder.copyWith(borderSide: BorderSide.none)
              : null,
        ),
        validator: validator,
        onSaved: onSaved,
      ),
    );
  }
}

class _DnsDeleteDialog extends StatelessWidget {
  const _DnsDeleteDialog({
    required this.title,
    required this.target,
    required this.onConfirm,
  });

  final String title, target;
  final Future<void> Function() onConfirm;

  @override
  Widget build(BuildContext context) => _DnsChangeDialog(
    title: title,
    destructive: true,
    onSubmit: onConfirm,
    content: Text('确定删除「$target」？此操作无法撤销。'),
  );
}

class _DnsChangeDialog extends StatefulWidget {
  const _DnsChangeDialog({
    required this.title,
    required this.content,
    required this.onSubmit,
    this.form,
    this.destructive = false,
    this.panelKey,
    this.saveVariant = AckwrapButtonVariant.successAction,
  });

  final String title;
  final Widget content;
  final Future<void> Function() onSubmit;
  final GlobalKey<FormState>? form;
  final bool destructive;
  final Key? panelKey;
  final AckwrapButtonVariant saveVariant;

  @override
  State<_DnsChangeDialog> createState() => _DnsChangeDialogState();
}

class _DnsChangeDialogState extends State<_DnsChangeDialog> {
  bool _saving = false;
  String? _error;

  Future<void> _submit() async {
    if (_saving) return;
    final form = widget.form?.currentState;
    if (form != null && !form.validate()) return;
    form?.save();
    FocusScope.of(context).unfocus();
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.onSubmit();
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.pop(context, true);
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = _dnsWriteError(error);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    Widget content = widget.content;
    if (widget.form case final key?) {
      content = Form(key: key, child: content);
    }
    return PopScope(
      canPop: !_saving,
      child: AckwrapDialog(
        closable: !_saving,
        focusClose: true,
        panelKey: widget.panelKey,
        reserveScrollbarSpace: true,
        title: Text(widget.title),
        size: widget.destructive
            ? AckwrapDialogSize.small
            : AckwrapDialogSize.large,
        content: _fields([
          ExcludeFocus(
            excluding: _saving,
            child: IgnorePointer(ignoring: _saving, child: content),
          ),
          const _DnsHint(_writeNotice),
          if (_error case final message?)
            AckwrapNotice(isError: true, message: message),
        ]),
        actions: [
          AckwrapActionButton(
            label: '取消',
            onPressed: _saving
                ? null
                : () {
                    if (!_saving) Navigator.pop(context);
                  },
          ),
          AckwrapActionButton(
            key: ValueKey(
              widget.destructive ? 'dns-confirm-delete' : 'dns-confirm-save',
            ),
            variant: widget.destructive
                ? AckwrapButtonVariant.danger
                : widget.saveVariant,
            onPressed: _saving ? null : _submit,
            label: _saving
                ? '处理中…'
                : widget.destructive
                ? '确认删除'
                : '保存',
          ),
        ],
      ),
    );
  }
}

Widget _fields(List<Widget> widgets, {double spacing = 9}) => Column(
  mainAxisSize: MainAxisSize.min,
  crossAxisAlignment: CrossAxisAlignment.stretch,
  spacing: spacing,
  children: widgets,
);

Widget _dnsReadOnly(
  String label,
  String value, {
  bool focusable = false,
  TextStyle? labelStyle,
}) => AckwrapField(
  label: label,
  labelStyle: labelStyle,
  child: Tooltip(
    message: '只读，保存时保留原值',
    child: TextFormField(
      key: ValueKey((label, value)),
      initialValue: value,
      readOnly: true,
      canRequestFocus: focusable,
      enableInteractiveSelection: focusable,
    ),
  ),
);

Widget _dropdown<T extends Object>({
  required Key key,
  required String label,
  required T value,
  required Map<T, String> choices,
  required ValueChanged<T>? onChanged,
  FormFieldValidator<T>? validator,
  bool showLabel = true,
}) => AckwrapSelect<T>(
  fieldKey: key,
  value: value,
  label: label,
  showLabel: showLabel,
  validator: validator,
  items: [
    for (final entry in choices.entries)
      DropdownMenuItem(
        value: entry.key,
        child: Text(entry.value, maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
  ],
  onChanged: onChanged == null
      ? null
      : (next) {
          if (next != null) onChanged(next);
        },
);
