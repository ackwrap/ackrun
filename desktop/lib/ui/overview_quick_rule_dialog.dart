part of 'overview_page.dart';

class _QuickRuleCandidate {
  const _QuickRuleCandidate({
    this.domain = '',
    this.ip = '',
    this.processName = '',
    this.currentRule = '',
    this.currentOutbound = '',
  });

  final String domain;
  final String ip;
  final String processName;
  final String currentRule;
  final String currentOutbound;

  bool get hasCandidate =>
      domain.isNotEmpty || ip.isNotEmpty || processName.isNotEmpty;
}

const _quickRuleTwoPartTLDs = {
  'co.uk',
  'org.uk',
  'ac.uk',
  'com.cn',
  'net.cn',
  'org.cn',
  'gov.cn',
  'com.hk',
  'com.tw',
  'co.jp',
  'ne.jp',
  'or.jp',
  'com.au',
  'com.sg',
  'com.br',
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

String _suggestRootDomain(String rawDomain) {
  final clean = rawDomain.trim().toLowerCase().replaceFirst(RegExp(r'\.$'), '');
  final parts = clean.split('.').where((p) => p.isNotEmpty).toList();
  if (parts.length <= 2) return clean;
  final lastTwo = '${parts[parts.length - 2]}.${parts[parts.length - 1]}';
  if (_quickRuleTwoPartTLDs.contains(lastTwo) && parts.length >= 3) {
    return '${parts[parts.length - 3]}.$lastTwo';
  }
  return lastTwo;
}

Future<String?> _showDesktopQuickRuleDialog(
  BuildContext context,
  DesktopSession session,
  _QuickRuleCandidate candidate,
) {
  return showDialog<String>(
    context: context,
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
  late String _ruleType;
  late String _outbound;
  late final TextEditingController _valueController;
  late final TextEditingController _nameController;
  bool _nameDirty = false;
  bool _applyNow = true;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final c = widget.candidate;
    final hasDomain = c.domain.isNotEmpty && !_looksLikeIp(c.domain);
    final hasIp =
        c.ip.isNotEmpty || (c.domain.isNotEmpty && _looksLikeIp(c.domain));
    final hasProcess = c.processName.isNotEmpty;

    if (hasDomain) {
      _ruleType = 'domain_suffix';
    } else if (hasProcess) {
      _ruleType = 'process_name';
    } else if (hasIp) {
      _ruleType = 'ip_cidr';
    } else {
      _ruleType = 'domain_suffix';
    }

    final currentOut = c.currentOutbound.trim().toLowerCase();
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
      'domain_suffix' => domain.isNotEmpty ? _suggestRootDomain(domain) : '',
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
    setState(() {
      _ruleType = nextType;
      final suggested = _suggestedValueFor(nextType);
      if (suggested.isNotEmpty) {
        _valueController.text = suggested;
      }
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

  Future<void> _submit() async {
    if (_saving) return;
    final request = widget.session.workspaceRequest;
    if (request == null) {
      setState(() => _error = strings.localAckwrapApiUnavailable);
      return;
    }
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
      await request(
        'POST',
        const ['rules'],
        body: {
          'name': name,
          'enabled': true,
          'priority': 1,
          'rule_type': _ruleType,
          'values': [value],
          'outbound': _outbound,
          'invert': false,
        },
      );

      final isRunning = widget.session.runtime?.isRunning == true;
      late final String resultMessage;
      if (_applyNow) {
        final genReq = await request('GET', const ['config', 'generate']);
        final status = await request(
          'GET',
          const ['config', 'status'],
          query: const {'validate': 'false'},
        );
        final generateBody = genReq is Map<String, Object?>
            ? Map<String, Object?>.from(genReq)
            : <String, Object?>{};
        final generated = await request(
          'POST',
          const ['config', 'generate'],
          body: generateBody,
        );
        if (generated is Map<String, Object?> && generated['valid'] == false) {
          final errText = generated['error']?.toString().trim();
          throw ApiException(
            errText != null && errText.isNotEmpty
                ? errText
                : strings.validationFailed,
          );
        }
        final activeFile =
            status is Map<String, Object?> &&
                status['file_name'] is String &&
                (status['file_name'] as String).trim().isNotEmpty
            ? (status['file_name'] as String).trim()
            : 'config.json';
        await request(
          'POST',
          const ['config', 'apply'],
          body: {'file_name': activeFile},
        );
        if (isRunning) {
          await request('POST', const ['core', 'reload-config']);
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
        _error = err.toString();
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
      ('process_name', strings.quickRuleTypeProcessName),
    ];
    final outbounds = [
      ('direct', strings.trafficInsightsDirDirect),
      ('proxy', strings.trafficInsightsDirProxy),
      ('block', strings.trafficInsightsDirBlock),
    ];

    return AlertDialog(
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
                          onSelected: _saving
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
                enabled: !_saving,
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
                          onSelected: _saving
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
                enabled: !_saving,
                onChanged: (_) => _nameDirty = true,
                decoration: InputDecoration(labelText: strings.ruleName),
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                dense: true,
                value: _applyNow,
                onChanged: _saving
                    ? null
                    : (checked) => setState(() => _applyNow = checked ?? true),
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
                : _applyNow
                ? strings.quickRuleSaveAndApply
                : strings.quickRuleSaveOnly,
          ),
        ),
      ],
    );
  }
}
