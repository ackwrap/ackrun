part of 'settings_page.dart';

class _McpPane extends StatefulWidget {
  const _McpPane({super.key, required this.api, required this.endpoint});

  final DesktopSettingsApi? api;
  final Uri? endpoint;

  @override
  State<_McpPane> createState() => _McpPaneState();
}

class _McpPaneState extends State<_McpPane> {
  final _address = TextEditingController();
  final _issued = TextEditingController();
  final _revealFocus = FocusNode();
  final _dialogs = SourceDialogScope();
  late final AppLifecycleListener _lifecycle;
  McpSettings? _saved;
  String? _error, _addressError;
  var _enabled = false;
  var _visible = false;
  var _reading = false;
  var _saving = false;

  bool get _canEdit => _saved != null && !_reading && !_saving;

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
    super.dispose();
  }

  Future<McpSettings?> _read(DesktopSettingsApi api) async {
    try {
      return await api.getMcpSettings();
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
        _address.text = endpoint
            .replace(path: settings.endpointPath)
            .toString();
      }
    });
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
      );
      if (!mounted) return;
      setState(() {
        _saved = result.settings;
        _enabled = result.settings.enabled;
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
    final endpoint = parseMcpExportAddress(_address.text);
    if (endpoint == null) {
      setState(
        () => _addressError = '请输入本机或局域网 IP 的 HTTP(S) /mcp 地址，不含凭据、查询或片段。',
      );
      return;
    }
    unawaited(
      _copy(
        config
            ? _formatMcpConfig(
                endpoint.toString(),
                _issued.text.isEmpty ? _mcpTokenPlaceholder : _issued.text,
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
                      child: const Text(
                        'Ackrun MCP',
                        style: TextStyle(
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
                Semantics(
                  liveRegion: true,
                  child: Text(
                    saved.enabled ? '已启用' : '已关闭',
                    key: const ValueKey('mcp-status'),
                    style: caption,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 16),
          if (widget.api == null || widget.endpoint == null)
            const AckwrapNotice(message: '连接本机服务后可管理 Ackrun MCP。')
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
                  '通过 MCP 管理订阅、节点、分组、规则、DNS、配置和核心运行。',
                  key: const ValueKey('mcp-description'),
                  style: description,
                ),
                Wrap(
                  key: const ValueKey('mcp-controls'),
                  spacing: 12,
                  runSpacing: 12,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        minWidth: MediaQuery.textScalerOf(context).scale(82),
                      ),
                      child: AckwrapCheckbox(
                        key: const ValueKey('mcp-enabled'),
                        label: '启用 MCP',
                        labelStyle: _settingLabel(context, large: true),
                        inline: true,
                        inlineGap: 8,
                        value: _enabled,
                        onChanged: _canEdit
                            ? (value) => setState(() => _enabled = value)
                            : null,
                      ),
                    ),
                    _McpButton(
                      key: const ValueKey('mcp-save'),
                      label: _saving ? '正在保存…' : '保存',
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
                    parseMcpExportAddress(_address.text)?.toString() ?? '',
                    _mcpTokenPlaceholder,
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }
}
