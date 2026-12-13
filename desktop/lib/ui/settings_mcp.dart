part of 'settings_page.dart';

class McpSettingsPane extends StatefulWidget {
  const McpSettingsPane({
    super.key,
    required this.api,
    required this.endpoint,
    this.service = McpService.ackrun,
    this.installer = const McpClientInstaller(),
  });

  final DesktopSettingsApi? api;
  final Uri? endpoint;
  final McpService service;
  final McpClientInstaller installer;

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
  var _accessMode = McpAccessMode.readOnly;
  var _toolProfile = McpToolProfile.compact;
  var _clientFormat = McpClientFormat.generic;
  McpLocalClientStatus? _localClientStatus;
  var _localWriting = false;
  var _localEnabled = false;
  var _visible = false;
  var _reading = false;
  var _saving = false;

  bool get _canEdit => _saved != null && !_reading && !_saving;
  bool get _ssh => widget.service == McpService.ssh;
  bool get _mobileHost =>
      mounted &&
      context.getInheritedWidgetOfExactType<SystemVpnScope>() != null;
  String get _title => _ssh ? strings.sshMcpService : 'Ackrun MCP';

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
        _error = strings.readMcpSettingsFailed;
      } else {
        _enabled = settings.enabled;
        _accessMode = settings.accessMode;
        _toolProfile = settings.toolProfile;
        _readLocal(settings.local);
        _address.text = endpoint
            .replace(path: settings.endpointPath)
            .toString();
        unawaited(_refreshLocalStatus());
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
        setState(() => _localNameError = strings.nameOfThisMachineMustBe);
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
          title: Text(strings.mcpToken),
          content: Text(strings.oldTokenAfterReplacementDisabledImmediately),
          actions: [
            AckwrapActionButton(
              label: strings.cancel,
              onPressed: () => Navigator.of(context).pop(false),
            ),
            AckwrapActionButton(
              key: const ValueKey('mcp-confirm-rotate'),
              label: strings.tokenReplacement,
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
          latest == null
              ? strings.couldNotVerifyMcpBeforeSave
              : strings.backendMcpConfigurationChangedNoSaving,
        );
        return;
      }
      final result = await api.setMcpSettings(
        enabled: enabled,
        generateToken: generate,
        service: widget.service,
        accessMode: !_ssh && _accessMode != baseline.accessMode
            ? _accessMode
            : null,
        toolProfile: !_ssh && _toolProfile != baseline.toolProfile
            ? _toolProfile
            : null,
        local: local,
      );
      if (!mounted) return;
      setState(() {
        _saved = result.settings;
        _enabled = result.settings.enabled;
        _accessMode = result.settings.accessMode;
        _toolProfile = result.settings.toolProfile;
        _readLocal(result.settings.local);
        if (result.issuedToken case final token?) {
          _issued.text = token;
        } else if (!result.settings.tokenConfigured) {
          _issued.clear();
        }
      });
      AckwrapToastHost.show(
        context,
        strings.mcpConfigurationSaved,
        kind: AckwrapToastKind.success,
      );
    } catch (_) {
      if (mounted) _requireReload(strings.couldNotConfirmIfMcpConfiguration);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _copy(String text) async {
    if (!_canEdit) return;
    try {
      await Clipboard.setData(ClipboardData(text: text));
      if (mounted) {
        AckwrapToastHost.show(
          context,
          strings.copyed,
          kind: AckwrapToastKind.success,
        );
      }
    } catch (_) {
      if (mounted) {
        AckwrapToastHost.show(
          context,
          strings.writeClipboardFailed,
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
        () => _addressError = strings.enterHttpSAddressForYour(
          widget.service.path.toString(),
        ),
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
                format: _clientFormat,
              )
            : endpoint.toString(),
      ),
    );
  }

  Future<void> _refreshLocalStatus() async {
    if (_mobileHost || !_clientFormat.supportsLocalInstall) {
      if (mounted && _localClientStatus != null) {
        setState(() => _localClientStatus = null);
      }
      return;
    }
    final format = _clientFormat;
    final status = await widget.installer.inspect(
      format,
      widget.service.clientName,
    );
    if (!mounted || _clientFormat != format) return;
    setState(() => _localClientStatus = status);
  }

  void _selectClientFormat(McpClientFormat format) {
    if (_clientFormat == format) return;
    setState(() {
      _clientFormat = format;
      _localClientStatus = null;
    });
    unawaited(_refreshLocalStatus());
  }

  Future<void> _installLocalClient() async {
    final saved = _saved;
    if (_mobileHost ||
        !_canEdit ||
        _localWriting ||
        saved == null ||
        !saved.enabled ||
        !_clientFormat.supportsLocalInstall) {
      return;
    }
    if (_issued.text.isEmpty) {
      AckwrapToastHost.show(
        context,
        strings.mcpInstallNeedIssuedToken,
        kind: AckwrapToastKind.error,
      );
      return;
    }
    final endpoint = _exportAddress;
    if (endpoint == null) {
      setState(
        () => _addressError = strings.enterHttpSAddressForYour(
          widget.service.path.toString(),
        ),
      );
      return;
    }
    final target = _clientFormat;
    setState(() => _localWriting = true);
    try {
      await widget.installer.install(
        format: target,
        clientName: widget.service.clientName,
        address: endpoint.toString(),
        token: _issued.text,
      );
      await _refreshLocalStatus();
      if (mounted) {
        AckwrapToastHost.show(
          context,
          strings.mcpInstallSucceeded(target.displayLabel),
          kind: AckwrapToastKind.success,
        );
      }
    } catch (_) {
      if (mounted) {
        AckwrapToastHost.show(
          context,
          strings.mcpLocalWriteFailed,
          kind: AckwrapToastKind.error,
        );
      }
    } finally {
      if (mounted) setState(() => _localWriting = false);
    }
  }

  Future<void> _uninstallLocalClient() async {
    if (_mobileHost ||
        !_canEdit ||
        _localWriting ||
        !_clientFormat.supportsLocalInstall) {
      return;
    }
    final target = _clientFormat;
    setState(() => _localWriting = true);
    try {
      await widget.installer.uninstall(
        format: target,
        clientName: widget.service.clientName,
      );
      await _refreshLocalStatus();
      if (mounted) {
        AckwrapToastHost.show(
          context,
          strings.mcpUninstallSucceeded(target.displayLabel),
          kind: AckwrapToastKind.success,
        );
      }
    } catch (_) {
      if (mounted) {
        AckwrapToastHost.show(
          context,
          strings.mcpLocalWriteFailed,
          kind: AckwrapToastKind.error,
        );
      }
    } finally {
      if (mounted) setState(() => _localWriting = false);
    }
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
    final mobile = SystemVpnScope.maybeOf(context) != null;
    final enableControl = ConstrainedBox(
      constraints: BoxConstraints(
        minWidth: MediaQuery.textScalerOf(context).scale(82),
      ),
      child: AckwrapCheckbox(
        key: const ValueKey('mcp-enabled'),
        label: _ssh ? strings.enableHttpMcp : strings.enableMcp,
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
                        saved.enabled ? strings.enabled : strings.closed,
                        key: const ValueKey('mcp-status'),
                        style: caption,
                      ),
                    ),
                    if (_ssh)
                      AckwrapIconAction(
                        label: strings.rereadSshMcpConfiguration,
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
            AckwrapNotice(
              message: strings.wireAccessWillManage(_title.toString()),
            )
          else if (_reading)
            Semantics(
              liveRegion: true,
              child: Text(strings.readingConfiguration, style: description),
            )
          else if (_error case final error?)
            AckwrapNotice(
              message: error,
              isError: true,
              actionLabel: strings.reload,
              onAction: _saving ? null : _load,
            )
          else if (saved != null)
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 20,
              children: [
                Text(
                  _ssh
                      ? strings.managesSavedSshHostsAndConnections
                      : strings.manageSubscriptionsNodesGroupingRulesDns,
                  key: const ValueKey('mcp-description'),
                  style: description,
                ),
                if (_ssh) ...[
                  enableControl,
                  AckwrapCheckbox(
                    key: const ValueKey('mcp-local-enabled'),
                    label: strings.allowMcpOperationHome,
                    value: _localEnabled,
                    onChanged: _canEdit
                        ? (enabled) => setState(() {
                            _localEnabled = enabled;
                            _localNameError = null;
                          })
                        : null,
                    inline: true,
                  ),
                  Text(strings.thisDeviceThatRunsAckwrapWhen, style: caption),
                  if (_localEnabled)
                    AckwrapField(
                      label: strings.showHostName,
                      child: TextField(
                        key: const ValueKey('mcp-local-name'),
                        controller: _localName,
                        enabled: _canEdit,
                        onChanged: (_) =>
                            setState(() => _localNameError = null),
                        decoration: InputDecoration(
                          hintText: strings.host,
                          errorText: _localNameError,
                        ),
                      ),
                    ),
                ],
                if (!_ssh && !saved.policyReported)
                  Text(strings.mcpPolicyFallback, style: caption),
                if (!_ssh)
                  _McpPolicyControls(
                    accessMode: _accessMode,
                    toolProfile: _toolProfile,
                    enabled: _canEdit,
                    onAccessChanged: (mode) =>
                        setState(() => _accessMode = mode),
                    onProfileChanged: (profile) =>
                        setState(() => _toolProfile = profile),
                  ),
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
                          ? strings.saving
                          : _ssh
                          ? strings.saveConfiguration
                          : strings.save,
                      minWidth: 52,
                      variant: AckwrapButtonVariant.primary,
                      onPressed: _canEdit ? _save : null,
                    ),
                    _McpButton(
                      key: const ValueKey('mcp-issue'),
                      label: saved.tokenConfigured
                          ? strings.tokenReplacement
                          : strings.generateToken,
                      minWidth: 109,
                      icon: Icons.refresh_rounded,
                      onPressed: _canEdit ? () => _save(issue: true) : null,
                    ),
                  ],
                ),
                Text(
                  strings.acceptsOnlyHomeServerOrLan,
                  key: const ValueKey('mcp-warning'),
                  style: caption,
                ),
                if (hasIssued)
                  _McpFieldRow(
                    key: const ValueKey('mcp-token-row'),
                    label: strings.thisTokenShowOnlyOnce,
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
                        label: _visible ? strings.hideToken : strings.showToken,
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
                        label: strings.copyToken,
                        minWidth: 109,
                        icon: Icons.copy_outlined,
                        onPressed: _canEdit ? () => _copy(_issued.text) : null,
                      ),
                    ],
                  ),
                _McpFieldRow(
                  key: const ValueKey('mcp-address-row'),
                  label: strings.streamableHttpAddress,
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
                      label: strings.copyAddress,
                      minWidth: 98,
                      icon: Icons.copy_outlined,
                      onPressed: _canEdit
                          ? () => _copyAddress(config: false)
                          : null,
                    ),
                    _McpButton(
                      key: const ValueKey('mcp-copy-config'),
                      label: hasIssued
                          ? strings.copyFullConfiguration
                          : strings.copyConfigurationTemplate,
                      minWidth: 124,
                      icon: Icons.copy_outlined,
                      onPressed: _canEdit && saved.enabled
                          ? () => _copyAddress(config: true)
                          : null,
                    ),
                  ],
                ),
                if (mobile)
                  _MobileMcpPreview(
                    value: _formatMcpConfig(
                      _exportAddress?.toString() ?? '',
                      _mcpTokenPlaceholder,
                      service: widget.service,
                      format: _clientFormat,
                    ),
                    format: _clientFormat,
                    onFormatChanged: _selectClientFormat,
                    canEdit: _canEdit,
                    showPrompts: !_ssh,
                    onCopyPrompt: _copy,
                  )
                else
                  _McpPreview(
                    value: _formatMcpConfig(
                      _exportAddress?.toString() ?? '',
                      _mcpTokenPlaceholder,
                      service: widget.service,
                      format: _clientFormat,
                    ),
                    format: _clientFormat,
                    onFormatChanged: _selectClientFormat,
                    localStatus: _localClientStatus,
                    serviceEnabled: saved.enabled,
                    hasIssuedToken: hasIssued,
                    writingLocal: _localWriting,
                    canEdit: _canEdit,
                    onInstallLocal: _installLocalClient,
                    onUninstallLocal: _uninstallLocalClient,
                    showPrompts: !_ssh,
                    onCopyPrompt: _copy,
                  ),
              ],
            ),
        ],
      ),
    );
  }
}

class _MobileMcpPreview extends StatefulWidget {
  const _MobileMcpPreview({
    required this.value,
    required this.format,
    required this.onFormatChanged,
    required this.canEdit,
    required this.showPrompts,
    required this.onCopyPrompt,
  });

  final String value;
  final McpClientFormat format;
  final ValueChanged<McpClientFormat> onFormatChanged;
  final bool canEdit;
  final bool showPrompts;
  final ValueChanged<String> onCopyPrompt;

  @override
  State<_MobileMcpPreview> createState() => _MobileMcpPreviewState();
}

class _MobileMcpPreviewState extends State<_MobileMcpPreview> {
  final _scroll = ScrollController();
  var _expanded = false;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final caption = _settingCaption(context);
    final codeStyle = _mcpCodeStyle(context, t.secondary);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        Semantics(
          expanded: _expanded,
          child: OutlinedButton(
            key: const ValueKey('mcp-details'),
            onPressed: () => setState(() => _expanded = !_expanded),
            style:
                ackwrapButtonStyle(
                  context,
                  variant: AckwrapButtonVariant.ghost,
                ).copyWith(
                  alignment: AlignmentDirectional.centerStart,
                  minimumSize: WidgetStatePropertyAll(
                    Size(0, t.controlHeight(16)),
                  ),
                  padding: const WidgetStatePropertyAll(EdgeInsets.zero),
                  backgroundColor: const WidgetStatePropertyAll(
                    Colors.transparent,
                  ),
                  shape: const WidgetStatePropertyAll(RoundedRectangleBorder()),
                  textStyle: WidgetStatePropertyAll(caption),
                ),
            child: Row(
              spacing: 2,
              children: [
                Icon(
                  _expanded ? Icons.arrow_drop_down : Icons.arrow_right,
                  size: 12,
                ),
                Flexible(child: Text(strings.clientConfiguration)),
              ],
            ),
          ),
        ),
        if (_expanded) ...[
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final item in McpClientFormat.values)
                AckwrapActionButton(
                  key: ValueKey('mcp-format-${item.id}'),
                  label: item == McpClientFormat.generic
                      ? strings.mcpFormatGeneric
                      : item.displayLabel,
                  size: AckwrapButtonSize.toolbar,
                  variant: widget.format == item
                      ? AckwrapButtonVariant.primary
                      : AckwrapButtonVariant.secondary,
                  onPressed: () => widget.onFormatChanged(item),
                ),
            ],
          ),
          LayoutBuilder(
            builder: (context, constraints) {
              const inset = 12.0;
              final measurement = TextPainter(
                text: TextSpan(text: widget.value, style: codeStyle),
                textDirection: Directionality.of(context),
                textScaler: MediaQuery.textScalerOf(context),
              )..layout();
              final overflow =
                  measurement.width > constraints.maxWidth - 2 * inset;
              measurement.dispose();
              final code = SingleChildScrollView(
                controller: _scroll,
                scrollDirection: Axis.horizontal,
                primary: false,
                padding: EdgeInsets.fromLTRB(
                  inset,
                  inset,
                  inset,
                  overflow ? inset + 15 : inset,
                ),
                child: Text(
                  widget.value,
                  key: const ValueKey('mcp-preview'),
                  style: codeStyle,
                  softWrap: false,
                ),
              );
              return ClipRRect(
                key: const ValueKey('mcp-preview-box'),
                borderRadius: BorderRadius.circular(t.radiusMedium),
                child: ColoredBox(
                  color: t.elevated,
                  child: AckwrapScrollbar(
                    axis: Axis.horizontal,
                    controller: _scroll,
                    thumbColor: t.pageScrollThumb,
                    child: code,
                  ),
                ),
              );
            },
          ),
          if (widget.showPrompts) ...[
            Text(strings.mcpQuickPrompts, style: _settingLabel(context)),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                AckwrapActionButton(
                  key: const ValueKey('mcp-prompt-diagnose'),
                  label: strings.mcpPromptDiagnoseLabel,
                  icon: Icons.copy_outlined,
                  size: AckwrapButtonSize.toolbar,
                  onPressed: widget.canEdit
                      ? () => widget.onCopyPrompt(strings.mcpPromptDiagnoseText)
                      : null,
                ),
                AckwrapActionButton(
                  key: const ValueKey('mcp-prompt-switch'),
                  label: strings.mcpPromptSwitchLabel,
                  icon: Icons.copy_outlined,
                  size: AckwrapButtonSize.toolbar,
                  onPressed: widget.canEdit
                      ? () => widget.onCopyPrompt(strings.mcpPromptSwitchText)
                      : null,
                ),
              ],
            ),
          ],
        ],
      ],
    );
  }
}
