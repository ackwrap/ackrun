part of 'settings_page.dart';

class McpSettingsPane extends StatefulWidget {
  const McpSettingsPane({
    super.key,
    required this.api,
    required this.endpoint,
    this.service = McpService.ackrun,
  });

  final DesktopSettingsApi? api;
  final Uri? endpoint;
  final McpService service;

  @override
  State<McpSettingsPane> createState() => _McpPaneState();
}

class _McpPaneState extends State<McpSettingsPane> {
  final _address = TextEditingController();
  final _issued = TextEditingController();
  final _localName = TextEditingController();
  final _revealFocus = FocusNode();
  final _dialogs = SourceDialogScope();
  late final AppLifecycleListener _lifecycle;
  McpSettings? _saved;
  String? _error, _addressError, _localNameError;
  var _enabled = false;
  var _localEnabled = false;
  var _visible = false;
  var _reading = false;
  var _saving = false;

  bool get _canEdit => _saved != null && !_reading && !_saving;
  bool get _ssh => widget.service == McpService.ssh;
  String get _title => _ssh ? 'SSH MCP 服务' : 'Ackrun MCP';

  Uri? get _exportAddress =>
      parseMcpExportAddress(_address.text, service: widget.service);

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onStateChange: (state) {
        if (state != AppLifecycleState.resumed && _visible) {
          setState(() => _visible = false);
        }
      },
    );
    unawaited(_load());
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _dialogs.dispose();
    _revealFocus.dispose();
    _address.dispose();
    _issued.dispose();
    _localName.dispose();
    super.dispose();
  }

  Future<McpSettings?> _read(DesktopSettingsApi api) async {
    try {
      return await api.getMcpSettings(service: widget.service);
    } catch (_) {
      // Do not surface server text: it can contain credentials.
      return null;
    }
  }

  Future<void> _load() async {
    final api = widget.api;
    final endpoint = widget.endpoint;
    if (api == null || endpoint == null || _reading || _saving) return;
    setState(() {
      _reading = true;
      _error = null;
      _addressError = null;
      _localNameError = null;
      _visible = false;
      _issued.clear();
    });
    final settings = await _read(api);
    if (!mounted) return;
    setState(() {
      _reading = false;
      _saved = settings;
      if (settings == null) {
        _error = '无法读取 MCP 配置。';
      } else {
        _enabled = settings.enabled;
        _readLocal(settings.local);
        _address.text = endpoint
            .replace(path: settings.endpointPath)
            .toString();
      }
    });
  }

  void _readLocal(SshMcpLocal? local) {
    if (local == null) return;
    _localEnabled = local.enabled;
    _localName.text = local.name;
  }

  void _requireReload(String message) => setState(() {
    _saved = null;
    _error = message;
    _visible = false;
    _issued.clear();
  });

  Future<void> _save({bool issue = false}) async {
    final api = widget.api;
    final baseline = _saved;
    if (api == null || baseline == null || !_canEdit || _dialogs.isOpen) return;
    final enabled = _enabled;
    SshMcpLocal? local;
    if (baseline.local case final previous?) {
      final name = _localEnabled
          ? normalizeSshMcpLocalName(_localName.text)
          : previous.name;
      if (name == null) {
        setState(() => _localNameError = '本机名称须在 128 个字符以内，且不能包含换行。');
        return;
      }
      local = (enabled: _localEnabled, name: name);
    }
    final generate = issue || (enabled && !baseline.tokenConfigured);
    if (generate && baseline.tokenConfigured) {
      if (_visible) setState(() => _visible = false);
      final confirmed = await _dialogs.show<bool>(
        context,
        (context) => AckwrapDialog(
          size: AckwrapDialogSize.small,
          focusClose: true,
          title: const Text('更换 MCP Token？'),
          content: const Text('更换后旧 Token 立即失效，已连接的客户端需更新配置。'),
          actions: [
            AckwrapActionButton(
              label: '取消',
              onPressed: () => Navigator.of(context).pop(false),
            ),
            AckwrapActionButton(
              key: const ValueKey('mcp-confirm-rotate'),
              label: '更换 Token',
              variant: AckwrapButtonVariant.danger,
              onPressed: () => Navigator.of(context).pop(true),
            ),
          ],
        ),
        dismissible: true,
      );
      if (!mounted || confirmed != true || !_canEdit) return;
    }
    setState(() {
      _saving = true;
      _visible = false;
    });
    try {
      // Avoid knowingly changing a newer setting or generating another token
      // on a stale draft. The management API has no atomic precondition.
      final latest = await _read(api);
      if (!mounted) return;
      if (latest != baseline) {
        _requireReload(
          latest == null ? '无法核对 MCP 配置，未发送保存请求。' : '后端 MCP 配置已变化，未发送保存请求。',
        );
        return;
      }
      final result = await api.setMcpSettings(
        enabled: enabled,
        generateToken: generate,
        service: widget.service,
        local: local,
      );
      if (!mounted) return;
      setState(() {
        _saved = result.settings;
        _enabled = result.settings.enabled;
        _readLocal(result.settings.local);
        if (result.issuedToken case final token?) {
          _issued.text = token;
        } else if (!result.settings.tokenConfigured) {
          _issued.clear();
        }
      });
      AckwrapToastHost.show(
        context,
        'MCP 配置已保存',
        kind: AckwrapToastKind.success,
      );
    } catch (_) {
      if (mounted) _requireReload('无法确认 MCP 配置是否已保存，请重新加载。');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _copy(String text) async {
    if (!_canEdit) return;
    try {
      await Clipboard.setData(ClipboardData(text: text));
      if (mounted) {
        AckwrapToastHost.show(context, '已复制', kind: AckwrapToastKind.success);
      }
    } catch (_) {
      if (mounted) {
        AckwrapToastHost.show(
          context,
          '无法写入剪贴板，请重试。',
          kind: AckwrapToastKind.error,
        );
      }
    }
  }

  void _copyAddress({required bool config}) {
    if (!_canEdit || (config && !_saved!.enabled)) return;
    final endpoint = _exportAddress;
    if (endpoint == null) {
      setState(
        () => _addressError =
            '请输入本机或局域网 IP 的 HTTP(S) ${widget.service.path} 地址，不含凭据、查询或片段。',
      );
      return;
    }
    unawaited(
      _copy(
        config
            ? _formatMcpConfig(
                endpoint.toString(),
                _issued.text.isEmpty ? _mcpTokenPlaceholder : _issued.text,
                service: widget.service,
              )
            : endpoint.toString(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final caption = _settingCaption(context);
    final description = _settingLabel(
      context,
      large: true,
    ).copyWith(color: t.secondary);
    final saved = _saved;
    final hasIssued = _issued.text.isNotEmpty;
    final enableControl = ConstrainedBox(
      constraints: BoxConstraints(
        minWidth: MediaQuery.textScalerOf(context).scale(82),
      ),
      child: AckwrapCheckbox(
        key: const ValueKey('mcp-enabled'),
        label: _ssh ? '启用 HTTP MCP' : '启用 MCP',
        labelStyle: _settingLabel(context, large: true),
        inline: true,
        inlineGap: 8,
        value: _enabled,
        onChanged: _canEdit
            ? (value) => setState(() => _enabled = value)
            : null,
      ),
    );
    return _SettingsCard(
      key: const ValueKey('mcp-card'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            key: const ValueKey('mcp-heading'),
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 12,
            runSpacing: 12,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 8,
                children: [
                  Icon(Icons.power_outlined, size: 18, color: t.text),
                  Flexible(
                    child: Semantics(
                      header: true,
                      child: Text(
                        _title,
                        style: const TextStyle(
                          fontSize: 13,
                          height: 1.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              if (saved != null)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 8,
                  children: [
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        saved.enabled ? '已启用' : '已关闭',
                        key: const ValueKey('mcp-status'),
                        style: caption,
                      ),
                    ),
                    if (_ssh)
                      AckwrapIconAction(
                        label: '重新读取 SSH MCP 配置',
                        icon: Icons.refresh_rounded,
                        size: AckwrapButtonSize.toolbar,
                        onPressed: _canEdit ? _load : null,
                      ),
                  ],
                ),
            ],
          ),
          const SizedBox(height: 16),
          if (widget.api == null || widget.endpoint == null)
            AckwrapNotice(message: '连接本机服务后可管理$_title。')
          else if (_reading)
            Semantics(
              liveRegion: true,
              child: Text('正在读取配置…', style: description),
            )
          else if (_error case final error?)
            AckwrapNotice(
              message: error,
              isError: true,
              actionLabel: '重新加载',
              onAction: _saving ? null : _load,
            )
          else if (saved != null)
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 20,
              children: [
                Text(
                  _ssh
                      ? '通过 MCP 客户端管理已保存的 SSH 主机和连接。'
                      : '通过 MCP 管理订阅、节点、分组、规则、DNS、配置和核心运行。',
                  key: const ValueKey('mcp-description'),
                  style: description,
                ),
                if (_ssh) ...[
                  enableControl,
                  AckwrapCheckbox(
                    key: const ValueKey('mcp-local-enabled'),
                    label: '允许 MCP 操作本机',
                    value: _localEnabled,
                    onChanged: _canEdit
                        ? (enabled) => setState(() {
                            _localEnabled = enabled;
                            _localNameError = null;
                          })
                        : null,
                    inline: true,
                  ),
                  Text(
                    '本机指运行 Ackwrap 的设备；开启后，MCP 客户端可以用 Ackwrap 进程的权限执行命令和读写文件。',
                    style: caption,
                  ),
                  if (_localEnabled)
                    AckwrapField(
                      label: '本机显示名称',
                      child: TextField(
                        key: const ValueKey('mcp-local-name'),
                        controller: _localName,
                        enabled: _canEdit,
                        onChanged: (_) =>
                            setState(() => _localNameError = null),
                        decoration: InputDecoration(
                          hintText: '本机',
                          errorText: _localNameError,
                        ),
                      ),
                    ),
                ],
                Wrap(
                  key: const ValueKey('mcp-controls'),
                  spacing: 12,
                  runSpacing: 12,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (!_ssh) enableControl,
                    _McpButton(
                      key: const ValueKey('mcp-save'),
                      label: _saving
                          ? '正在保存…'
                          : _ssh
                          ? '保存配置'
                          : '保存',
                      minWidth: 52,
                      variant: AckwrapButtonVariant.primary,
                      onPressed: _canEdit ? _save : null,
                    ),
                    _McpButton(
                      key: const ValueKey('mcp-issue'),
                      label: saved.tokenConfigured ? '更换 Token' : '生成 Token',
                      minWidth: 109,
                      icon: Icons.refresh_rounded,
                      onPressed: _canEdit ? () => _save(issue: true) : null,
                    ),
                  ],
                ),
                Text(
                  '仅接受本机或局域网 IP 直连。独立 Token 可管理上述功能，更换后旧值立即失效。',
                  key: const ValueKey('mcp-warning'),
                  style: caption,
                ),
                if (hasIssued)
                  _McpFieldRow(
                    key: const ValueKey('mcp-token-row'),
                    label: '本次 Token（仅显示一次）',
                    actionWidth: 157,
                    field: TextField(
                      key: const ValueKey('mcp-token'),
                      controller: _issued,
                      readOnly: true,
                      obscureText: !_visible,
                      enableInteractiveSelection: false,
                      enableIMEPersonalizedLearning: false,
                      style: _mcpCodeStyle(context, t.text),
                    ),
                    actions: [
                      AckwrapIconAction(
                        key: const ValueKey('mcp-reveal'),
                        label: _visible ? '隐藏 Token' : '显示 Token',
                        icon: _visible
                            ? Icons.visibility_off_outlined
                            : Icons.visibility_outlined,
                        size: AckwrapButtonSize.toolbar,
                        width: 40,
                        iconSize: 14,
                        focusNode: _revealFocus,
                        onPressed: _canEdit
                            ? () {
                                _revealFocus.requestFocus();
                                setState(() => _visible = !_visible);
                              }
                            : null,
                      ),
                      _McpButton(
                        key: const ValueKey('mcp-copy-token'),
                        label: '复制 Token',
                        minWidth: 109,
                        icon: Icons.copy_outlined,
                        onPressed: _canEdit ? () => _copy(_issued.text) : null,
                      ),
                    ],
                  ),
                _McpFieldRow(
                  key: const ValueKey('mcp-address-row'),
                  label: 'Streamable HTTP 地址',
                  actionWidth: 230,
                  error: _addressError,
                  field: TextField(
                    key: const ValueKey('mcp-address'),
                    controller: _address,
                    enabled: _canEdit,
                    style: _mcpCodeStyle(context, t.text),
                    autocorrect: false,
                    enableSuggestions: false,
                    enableIMEPersonalizedLearning: false,
                    enableInlinePrediction: false,
                    keyboardType: TextInputType.url,
                    inputFormatters: [LengthLimitingTextInputFormatter(2048)],
                    onChanged: (_) => setState(() => _addressError = null),
                  ),
                  actions: [
                    _McpButton(
                      key: const ValueKey('mcp-copy-address'),
                      label: '复制地址',
                      minWidth: 98,
                      icon: Icons.copy_outlined,
                      onPressed: _canEdit
                          ? () => _copyAddress(config: false)
                          : null,
                    ),
                    _McpButton(
                      key: const ValueKey('mcp-copy-config'),
                      label: hasIssued ? '复制完整配置' : '复制配置模板',
                      minWidth: 124,
                      icon: Icons.copy_outlined,
                      onPressed: _canEdit && saved.enabled
                          ? () => _copyAddress(config: true)
                          : null,
                    ),
                  ],
                ),
                _McpPreview(
                  value: _formatMcpConfig(
                    _exportAddress?.toString() ?? '',
                    _mcpTokenPlaceholder,
                    service: widget.service,
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }
}
