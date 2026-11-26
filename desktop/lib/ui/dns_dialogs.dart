part of 'dns_page.dart';

class _ServerEditor extends StatefulWidget {
  const _ServerEditor({
    required this.existing,
    required this.protectedBy,
    required this.commit,
  });

  final DnsServer? existing;
  final String? protectedBy;
  final _DnsCommit commit;

  @override
  State<_ServerEditor> createState() => _ServerEditorState();
}

class _ServerEditorState extends State<_ServerEditor> {
  final _form = GlobalKey<FormState>();
  late String _type = widget.existing?.type ?? 'https';
  late bool _enabled = widget.existing?.enabled ?? true;
  String _tag = '';
  String? _replacement;
  late String _detour = widget.existing?.detour ?? '';

  Future<void> _save() => widget.commit(
    (api) => api.saveServer(
      existing: widget.existing,
      tag: _tag,
      type: _type,
      enabled: _enabled,
      detour: _detour,
      replacementAddress: _type == 'local' ? null : _replacement,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final existing = widget.existing;
    final protectedBy = widget.protectedBy;
    final canChangeEnabled = existing?.enabled != true || protectedBy == null;
    final initialDetour = dnsSafeLabel(existing?.detour ?? '');
    return _DnsChangeDialog(
      title: existing == null ? '新增 DNS 服务器' : '编辑 DNS 服务器',
      form: _form,
      onSubmit: _save,
      content: _fields([
        if (existing != null)
          Text('${_label(existing.tag)} · ${_label(existing.type)}（Tag 和类型不变）')
        else ...[
          AckwrapField(
            label: 'Tag',
            child: TextFormField(
              key: const ValueKey('dns-server-tag'),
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
            choices: {for (final type in dnsEditableTypes) type: type},
            onChanged: (value) => setState(() => _type = value),
          ),
        ],
        if (_type != 'local') ...[
          if (existing != null) Text('当前：${existing.addressLabel}'),
          AckwrapField(
            label: existing == null ? '服务器地址（隐藏输入）' : '替换地址（隐藏输入）',
            child: TextFormField(
              key: const ValueKey('dns-server-address'),
              obscureText: true,
              enableSuggestions: false,
              enableIMEPersonalizedLearning: false,
              autocorrect: false,
              decoration: InputDecoration(
                hintText: switch (_type) {
                  'https' || 'h3' => 'https://resolver.example/dns-query',
                  _ => '192.0.2.53 或 resolver.example:53',
                },
                helperText: existing == null ? null : '留空保留原地址。',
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
        ],
        AckwrapField(
          label: '出站（Detour）',
          child: TextFormField(
            key: const ValueKey('dns-server-detour'),
            initialValue: initialDetour,
            decoration: InputDecoration(
              helperText: initialDetour == null
                  ? '原值已隐藏；留空保留。'
                  : '留空使用默认出站，或填写 direct、proxy 或自定义出站标签。',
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
        _toggle(
          label: '启用此 DNS 服务器',
          caption: canChangeEnabled ? null : '$protectedBy，当前不能停用。',
          value: _enabled,
          onChanged: canChangeEnabled
              ? (value) => setState(() => _enabled = value)
              : null,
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
      title: existing == null ? '新增 Hosts 映射' : '编辑 Hosts 映射',
      form: _form,
      onSubmit: _save,
      content: _fields([
        AckwrapField(
          label: '精确域名',
          child: TextFormField(
            key: const ValueKey('dns-host-domain'),
            initialValue: existing?.domain,
            decoration: const InputDecoration(
              hintText: 'api.example.test',
              errorMaxLines: 2,
            ),
            validator: (value) => dnsHostDomainError(value!),
            onSaved: (value) => _domain = value!.trim(),
          ),
        ),
        AckwrapField(
          label: '返回地址',
          child: TextFormField(
            key: const ValueKey('dns-host-addresses'),
            initialValue: existing?.addresses.join('\n'),
            minLines: 2,
            maxLines: 5,
            decoration: const InputDecoration(
              hintText: '192.0.2.10\n2001:db8::10',
              helperText: '每行一个 IPv4 或 IPv6，也可用逗号分隔。',
              helperMaxLines: 2,
              errorMaxLines: 2,
            ),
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
        _toggle(
          label: '启用此映射',
          value: _enabled,
          onChanged: (value) => setState(() => _enabled = value),
        ),
      ]),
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
    ),
  );

  @override
  Widget build(BuildContext context) {
    final existing = widget.existing;
    return _DnsChangeDialog(
      title: existing == null ? '新增 DNS 规则' : '编辑 DNS 规则',
      form: _form,
      onSubmit: _save,
      content: _fields([
        _dropdown<String>(
          key: const ValueKey('dns-rule-condition'),
          label: '匹配条件',
          value: _condition,
          choices: dnsDomainConditions,
          onChanged: (value) => setState(() => _condition = value),
        ),
        _dropdown<String>(
          key: const ValueKey('dns-rule-server'),
          label: 'DNS 服务器',
          value: _server,
          choices: {
            '': '请选择服务器',
            for (final server in widget.availableServers)
              if (server.tag.isNotEmpty) server.tag: _label(server.tag),
          },
          onChanged: (value) => setState(() => _server = value),
          validator: (value) => value == '' ? '请选择已启用的服务器。' : null,
        ),
        AckwrapField(
          label: '每行一个匹配域名',
          child: TextFormField(
            key: const ValueKey('dns-rule-values'),
            initialValue: _original?.values.join('\n'),
            minLines: 2,
            maxLines: 5,
            decoration: const InputDecoration(
              hintText: 'example.test',
              errorMaxLines: 2,
            ),
            validator: (value) =>
                dnsRuleValuesError(_condition, _splitValues(value!)),
            onSaved: (value) => _values = _splitValues(value!),
          ),
        ),
        _toggle(
          label: '启用此规则',
          value: _enabled,
          onChanged: (value) => setState(() => _enabled = value),
        ),
        _toggle(
          label: '禁用此规则的 DNS 缓存',
          value: _disableCache,
          onChanged: (value) => setState(() => _disableCache = value),
        ),
        if (existing != null) const Text('保留优先级、TTL 和客户端子网。'),
      ]),
    );
  }
}

class _GlobalEditor extends StatefulWidget {
  const _GlobalEditor({
    required this.settings,
    required this.servers,
    required this.commit,
  });

  final DnsGlobalSettings settings;
  final List<DnsServer> servers;
  final _DnsCommit commit;

  @override
  State<_GlobalEditor> createState() => _GlobalEditorState();
}

class _GlobalEditorState extends State<_GlobalEditor> {
  final _form = GlobalKey<FormState>();
  late bool _enabled = widget.settings.enabled;
  late bool _fakeIp = widget.settings.fakeIpEnabled;
  late String _final = widget.settings.finalServer;
  late String _proxyFinal = widget.settings.proxyFinalServer;
  late String _strategy = widget.settings.strategy;

  Future<void> _save() => widget.commit(
    (api) => api.saveGlobal(
      widget.settings,
      enabled: _enabled,
      finalServer: _final,
      proxyFinalServer: _proxyFinal,
      strategy: _strategy,
      fakeIpEnabled: _fakeIp,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final enabledServers = widget.servers.where(
      (server) => server.enabled && !server.isFakeIp,
    );
    final finals = {
      '': '使用后端默认值',
      for (final server in enabledServers) server.tag: _label(server.tag),
    };
    final proxyFinals = {
      '': '自动选择（兼容旧配置）',
      for (final server in enabledServers)
        if (dnsRemoteTypes.contains(server.type))
          server.tag: _label(server.tag),
    };
    final unavailableProxyFinal = !proxyFinals.containsKey(_proxyFinal);
    return _DnsChangeDialog(
      title: '编辑 DNS 全局设置',
      form: _form,
      onSubmit: _save,
      content: _fields([
        _toggle(
          label: '启用 DNS 管理',
          value: _enabled,
          onChanged: (value) => setState(() => _enabled = value),
        ),
        _dropdown<bool>(
          key: const ValueKey('dns-global-mode'),
          label: '返回模式',
          value: _fakeIp,
          choices: const {true: 'FakeIP', false: '真实 IP（redir-host）'},
          onChanged: (value) => setState(() => _fakeIp = value),
        ),
        if (!_fakeIp) const Text('真实 IP 模式会自动启用反向映射。'),
        _dropdown<String>(
          key: const ValueKey('dns-global-final'),
          label: '默认服务器',
          value: _final,
          choices: {
            ...finals,
            if (!finals.containsKey(_final)) _final: '${_label(_final)}（当前不可用）',
          },
          onChanged: (value) => setState(() => _final = value),
        ),
        _dropdown<String>(
          key: const ValueKey('dns-global-proxy-final'),
          label: '代理 DNS Final',
          value: _proxyFinal,
          choices: {
            ...proxyFinals,
            if (unavailableProxyFinal)
              _proxyFinal: '${_label(_proxyFinal)}（当前不可用）',
          },
          onChanged: (value) => setState(() => _proxyFinal = value),
          validator: (_) => unavailableProxyFinal ? '请选择已启用的远程服务器或自动选择。' : null,
        ),
        _dropdown<String>(
          key: const ValueKey('dns-global-strategy'),
          label: 'IP 返回策略',
          value: _strategy,
          choices: {
            for (final strategy in dnsStrategies) strategy: strategy,
            if (!dnsStrategies.contains(_strategy))
              _strategy: _label(_strategy),
          },
          onChanged: (value) => setState(() => _strategy = value),
        ),
        const Text('缓存、客户端子网和 FakeIP 地址池保留现有设置。'),
      ]),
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
  });

  final String title;
  final Widget content;
  final Future<void> Function() onSubmit;
  final GlobalKey<FormState>? form;
  final bool destructive;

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
      if (mounted) Navigator.pop(context, true);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = error is DnsException
            ? error.message
            : '未确认 DNS 写入结果，请检查配置后刷新。';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    Widget content = widget.content;
    if (widget.form case final key?) {
      content = Form(key: key, child: content);
    }
    return PopScope(
      canPop: !_saving,
      child: AckwrapDialog(
        closable: !_saving,
        title: Text(widget.title),
        size: widget.destructive
            ? AckwrapDialogSize.small
            : AckwrapDialogSize.medium,
        content: SizedBox(
          width: 430,
          child: _fields([
            ExcludeFocus(
              excluding: _saving,
              child: IgnorePointer(ignoring: _saving, child: content),
            ),
            Text(
              _writeNotice,
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
            if (_error case final message?)
              AckwrapNotice(isError: true, message: message),
          ]),
        ),
        actions: [
          OutlinedButton(
            onPressed: _saving
                ? null
                : () {
                    if (!_saving) Navigator.pop(context);
                  },
            child: const Text('取消'),
          ),
          FilledButton(
            key: ValueKey(
              widget.destructive ? 'dns-confirm-delete' : 'dns-confirm-save',
            ),
            style: widget.destructive
                ? ackwrapButtonStyle(
                    context,
                    variant: AckwrapButtonVariant.danger,
                  )
                : null,
            onPressed: _saving ? null : _submit,
            child: Text(
              _saving
                  ? '处理中…'
                  : widget.destructive
                  ? '确认删除'
                  : '保存',
            ),
          ),
        ],
      ),
    );
  }
}

Widget _fields(List<Widget> widgets) => Column(
  mainAxisSize: MainAxisSize.min,
  crossAxisAlignment: CrossAxisAlignment.stretch,
  spacing: 9,
  children: widgets,
);

Widget _toggle({
  required String label,
  String? caption,
  required bool value,
  required ValueChanged<bool>? onChanged,
}) => AckwrapCheckbox(
  label: label,
  caption: caption,
  value: value,
  onChanged: onChanged,
);

Widget _dropdown<T extends Object>({
  required Key key,
  required String label,
  required T value,
  required Map<T, String> choices,
  required ValueChanged<T> onChanged,
  FormFieldValidator<T>? validator,
}) => AckwrapSelect<T>(
  fieldKey: key,
  value: value,
  label: label,
  validator: validator,
  items: [
    for (final entry in choices.entries)
      DropdownMenuItem(
        value: entry.key,
        child: Text(entry.value, maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
  ],
  onChanged: (next) {
    if (next != null) onChanged(next);
  },
);
