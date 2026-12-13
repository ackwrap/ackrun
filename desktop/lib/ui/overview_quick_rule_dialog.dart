part of 'overview_page.dart';

class _QuickRuleCandidate {
  const _QuickRuleCandidate({
    this.domain = '',
    this.ip = '',
    this.processName = '',
    this.currentRule = '',
    this.currentOutbound = '',
    this.currentDirection = '',
    this.preferredType = '',
  });

  final String domain;
  final String ip;
  final String processName;
  final String currentRule;
  final String currentOutbound;
  final String currentDirection;
  final String preferredType;

  bool get hasCandidate =>
      domain.isNotEmpty || ip.isNotEmpty || processName.isNotEmpty;
}

bool _isSafeOverviewErrorMessage(String message) {
  final trimmed = message.trim();
  return trimmed.isNotEmpty &&
      trimmed.length <= 160 &&
      !trimmed.contains('://') &&
      !trimmed.contains('@') &&
      !trimmed.contains('\n') &&
      !trimmed.contains('\r');
}

String _safeOverviewError(Object error, String fallback) => switch (error) {
  ManagedServiceUnavailable() => strings.managedServiceUnavailable,
  ApiException(statusCode: 401 || 403) =>
    strings.accessDeniedCheckTotokenInConnection,
  ApiException(statusCode: 404) =>
    strings.resourceRequirementsNotFoundCheckManagement,
  ApiException(statusCode: 409) => strings.requestConflictsWithServiceState,
  ApiException(statusCode: null, :final message)
      when _isSafeOverviewErrorMessage(message) =>
    message,
  TimeoutException() => strings.thisServerHasRespondedLateAnd,
  _ => fallback,
};

bool _looksLikeIp(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return false;
  if (trimmed.contains(':')) return true;
  return RegExp(r'^\d{1,3}(\.\d{1,3}){3}$').hasMatch(trimmed);
}

String _toCidr(String rawIp) {
  final trimmed = rawIp.trim();
  if (trimmed.isEmpty || trimmed.contains('/')) return trimmed;
  return trimmed.contains(':') ? '$trimmed/128' : '$trimmed/32';
}

Future<String?> _showDesktopQuickRuleDialog(
  BuildContext context,
  DesktopSession session,
  _QuickRuleCandidate candidate,
) {
  return showDialog<String>(
    context: context,
    barrierDismissible: false,
    builder: (_) =>
        _DesktopQuickRuleDialog(session: session, candidate: candidate),
  );
}

class _DesktopQuickRuleDialog extends StatefulWidget {
  const _DesktopQuickRuleDialog({
    required this.session,
    required this.candidate,
  });

  final DesktopSession session;
  final _QuickRuleCandidate candidate;

  @override
  State<_DesktopQuickRuleDialog> createState() =>
      _DesktopQuickRuleDialogState();
}

class _DesktopQuickRuleDialogState extends State<_DesktopQuickRuleDialog> {
  late final Object? _connection;
  late String _ruleType;
  late String _outbound;
  late final TextEditingController _valueController;
  late final TextEditingController _nameController;
  bool _nameDirty = false;
  bool _applyNow = true;
  bool _saving = false;
  bool _created = false;
  bool get _locked => _saving || _created;
  bool get _needsStrategy => _outbound == 'proxy';
  String? _error;

  @override
  void initState() {
    super.initState();
    _connection = widget.session.connectionIdentity;
    final c = widget.candidate;
    final hasDomain = c.domain.isNotEmpty && !_looksLikeIp(c.domain);
    final hasIp =
        c.ip.isNotEmpty || (c.domain.isNotEmpty && _looksLikeIp(c.domain));
    final hasProcess =
        c.processName.isNotEmpty &&
        context.getInheritedWidgetOfExactType<SystemVpnScope>() == null;

    if (c.preferredType.isNotEmpty &&
        (c.preferredType != 'process_name' || hasProcess) &&
        _suggestedValueFor(c.preferredType).isNotEmpty) {
      _ruleType = c.preferredType;
    } else if (hasDomain) {
      _ruleType = 'domain';
    } else if (hasProcess) {
      _ruleType = 'process_name';
    } else if (hasIp) {
      _ruleType = 'ip_cidr';
    } else {
      _ruleType = 'domain_suffix';
    }

    final currentOut =
        (c.currentDirection.isEmpty ? c.currentOutbound : c.currentDirection)
            .trim()
            .toLowerCase();
    _outbound =
        (currentOut == 'direct' ||
            currentOut == 'bypass' ||
            currentOut == '全球直连')
        ? 'proxy'
        : 'direct';

    final initialValue = _suggestedValueFor(_ruleType);
    _valueController = TextEditingController(text: initialValue);
    _nameController = TextEditingController(
      text: _defaultName(_outbound, initialValue),
    );
  }

  @override
  void dispose() {
    _valueController.dispose();
    _nameController.dispose();
    super.dispose();
  }

  String _suggestedValueFor(String type) {
    final c = widget.candidate;
    final domain = c.domain.isNotEmpty && !_looksLikeIp(c.domain)
        ? c.domain.trim().toLowerCase().replaceFirst(RegExp(r'\.$'), '')
        : '';
    final ip = c.ip.isNotEmpty
        ? c.ip.trim()
        : (c.domain.isNotEmpty && _looksLikeIp(c.domain)
              ? c.domain.trim()
              : '');
    return switch (type) {
      'domain_suffix' => domain,
      'domain' => domain,
      'ip_cidr' => ip.isNotEmpty ? _toCidr(ip) : '',
      'process_name' => c.processName.trim(),
      _ => '',
    };
  }

  String _defaultName(String outbound, String value) {
    final action = switch (outbound) {
      'direct' => strings.trafficInsightsDirDirect,
      'block' => strings.trafficInsightsDirBlock,
      _ => strings.trafficInsightsDirProxy,
    };
    final clean = value.trim();
    return clean.isEmpty ? action : '$action $clean';
  }

  void _selectRuleType(String nextType) {
    if (nextType == _ruleType) return;
    setState(() {
      _ruleType = nextType;
      _valueController.text = _suggestedValueFor(nextType);
      if (!_nameDirty) {
        _nameController.text = _defaultName(_outbound, _valueController.text);
      }
    });
  }

  void _selectOutbound(String nextOutbound) {
    setState(() {
      _outbound = nextOutbound;
      if (!_nameDirty) {
        _nameController.text = _defaultName(_outbound, _valueController.text);
      }
    });
  }

  bool get _sameConnection =>
      mounted && identical(_connection, widget.session.connectionIdentity);

  // A retry and every step of a publish belong to the service that supplied
  // the original traffic evidence.
  Future<Object?> _request(
    String method,
    List<String> path, {
    Map<String, String>? query,
    Map<String, Object?>? body,
  }) async {
    if (!_sameConnection) {
      throw ApiException(strings.connectionChangedTryAgainAfterClosing);
    }
    final send = widget.session.workspaceRequest;
    if (send == null) throw ApiException(strings.localAckwrapApiUnavailable);
    final result = await send(method, path, query: query, body: body);
    if (!_sameConnection) {
      throw ApiException(strings.connectionChangedTryAgainAfterClosing);
    }
    return result;
  }

  Future<void> _submit() async {
    if (_saving) return;
    final name = _nameController.text.trim();
    final value = _valueController.text.trim();
    if (name.isEmpty) {
      setState(() => _error = strings.quickRuleEnterName);
      return;
    }
    if (value.isEmpty) {
      setState(() => _error = strings.quickRuleEnterValue);
      return;
    }

    setState(() {
      _saving = true;
      _error = null;
    });

    try {
      if (!_created) {
        await _request(
          'POST',
          const ['rules'],
          body: {
            'name': name,
            'enabled': !_needsStrategy,
            'priority': 1,
            'rule_type': _ruleType,
            'values': [value],
            'outbound': _outbound,
            'invert': false,
          },
        );
        _created = true;
      }

      final isRunning = widget.session.runtime?.isRunning == true;
      late final String resultMessage;
      if (_needsStrategy) {
        resultMessage = strings.quickRuleProxySaved;
      } else if (_applyNow) {
        final genReq = await _request('GET', const ['config', 'generate']);
        final status = await _request(
          'GET',
          const ['config', 'status'],
          query: const {'validate': 'false'},
        );
        if (genReq is! Map<String, Object?> ||
            status is! Map<String, Object?>) {
          throw ApiException(strings.responseDoesNotMatchAckwrapApi);
        }
        final generated = await _request('POST', const [
          'config',
          'generate',
        ], body: genReq);
        if (generated is! Map<String, Object?>) {
          throw ApiException(strings.responseDoesNotMatchAckwrapApi);
        }
        if (generated['valid'] != true) {
          final errText = generated['error']?.toString().trim();
          throw ApiException(
            errText != null && _isSafeOverviewErrorMessage(errText)
                ? errText
                : strings.validationFailed,
          );
        }
        final activeFile =
            status['file_name'] is String &&
                (status['file_name'] as String).trim().isNotEmpty
            ? (status['file_name'] as String).trim()
            : 'config.json';
        await _request(
          'POST',
          const ['config', 'apply'],
          body: {'file_name': activeFile},
        );
        if (isRunning) {
          await _request('POST', const ['core', 'reload-config']);
          resultMessage = strings.quickRuleSavedReloaded(name);
        } else {
          resultMessage = strings.quickRuleSavedApplied(name);
        }
      } else {
        resultMessage = strings.quickRuleSavedDraft(name);
      }

      if (!mounted) return;
      Navigator.of(context).pop(resultMessage);
    } catch (err) {
      if (!mounted) return;
      setState(() {
        final detail = _safeOverviewError(
          err,
          _created
              ? strings.validationFailed
              : strings.operationNotCompleteRefreshAndTry,
        );
        _error = !_sameConnection
            ? strings.connectionChangedTryAgainAfterClosing
            : _created
            ? strings.quickRuleApplyFailed(detail)
            : detail;
        _saving = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final theme = Theme.of(context);
    final c = widget.candidate;
    final isRunning = widget.session.runtime?.isRunning == true;
    final ruleTypes = [
      ('domain_suffix', strings.quickRuleTypeDomainSuffix),
      ('domain', strings.quickRuleTypeDomain),
      ('ip_cidr', strings.quickRuleTypeIpCidr),
      if (SystemVpnScope.maybeOf(context) == null)
        ('process_name', strings.quickRuleTypeProcessName),
    ];
    final outbounds = [
      ('direct', strings.trafficInsightsDirDirect),
      ('proxy', strings.trafficInsightsDirProxy),
      ('block', strings.trafficInsightsDirBlock),
    ];

    final narrowDialog = MediaQuery.sizeOf(context).width < 480;
    return AlertDialog(
      insetPadding: narrowDialog
          ? const EdgeInsets.symmetric(horizontal: 14, vertical: 16)
          : const EdgeInsets.symmetric(horizontal: 40, vertical: 24),
      title: Text(strings.quickRuleTitle),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 12,
            children: [
              if (c.currentRule.isNotEmpty || c.currentOutbound.isNotEmpty)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: t.inset,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: t.line),
                  ),
                  child: Text(
                    strings.quickRuleCurrentEvidence(
                      c.currentOutbound.isEmpty ? '—' : c.currentOutbound,
                      c.currentRule.isEmpty ? '—' : c.currentRule,
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: t.secondary,
                    ),
                  ),
                ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 6,
                children: [
                  Text(
                    strings.matchType,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: t.secondary,
                    ),
                  ),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final (typeKey, label) in ruleTypes)
                        ChoiceChip(
                          label: Text(label),
                          selected: _ruleType == typeKey,
                          onSelected: _locked
                              ? null
                              : (_) => _selectRuleType(typeKey),
                        ),
                    ],
                  ),
                ],
              ),
              TextField(
                key: const ValueKey('quick-rule-value'),
                controller: _valueController,
                enabled: !_locked,
                onChanged: (next) {
                  if (!_nameDirty) {
                    _nameController.text = _defaultName(_outbound, next);
                  }
                },
                decoration: InputDecoration(
                  labelText: strings.matchValue,
                  hintText: _ruleType == 'ip_cidr'
                      ? '198.51.100.10/32'
                      : _ruleType == 'process_name'
                      ? 'chrome.exe'
                      : 'example.com',
                ),
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 6,
                children: [
                  Text(
                    strings.quickRuleTargetAction,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: t.secondary,
                    ),
                  ),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final (outKey, label) in outbounds)
                        ChoiceChip(
                          label: Text(label),
                          selected: _outbound == outKey,
                          onSelected: _locked
                              ? null
                              : (_) => _selectOutbound(outKey),
                        ),
                    ],
                  ),
                ],
              ),
              TextField(
                key: const ValueKey('quick-rule-name'),
                controller: _nameController,
                enabled: !_locked,
                onChanged: (_) => _nameDirty = true,
                decoration: InputDecoration(labelText: strings.ruleName),
              ),
              if (_needsStrategy)
                Text(
                  strings.quickRuleProxyDraft,
                  style: theme.textTheme.bodySmall,
                )
              else
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  dense: true,
                  value: _applyNow,
                  onChanged: _locked
                      ? null
                      : (checked) =>
                            setState(() => _applyNow = checked ?? true),
                  title: Text(
                    isRunning
                        ? strings.quickRuleApplyNowRunning
                        : strings.quickRuleApplyNowStopped,
                    style: theme.textTheme.bodySmall,
                  ),
                ),
              if (_error != null)
                Text(
                  _error!,
                  style: theme.textTheme.bodySmall?.copyWith(color: t.error),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(),
          child: Text(strings.cancel),
        ),
        FilledButton(
          key: const ValueKey('quick-rule-submit'),
          onPressed: _saving ? null : _submit,
          child: Text(
            _saving
                ? strings.saving
                : _created
                ? strings.quickRuleRetryApply
                : _applyNow && !_needsStrategy
                ? strings.quickRuleSaveAndApply
                : strings.quickRuleSaveOnly,
          ),
        ),
      ],
    );
  }
}
