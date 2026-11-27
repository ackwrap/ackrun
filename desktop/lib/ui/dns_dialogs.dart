part of 'dns_page.dart';

class _ServerEditor extends StatefulWidget {
  const _ServerEditor({
    required this.existing,
    required this.protectedBy,
    required this.commit,
    required this.loadDetours,
    this.preset,
  });

  final DnsServer? existing;
  final String? protectedBy;
  final _DnsCommit commit;
  final Future<List<String>> Function() loadDetours;
  final _DnsPreset? preset;

  @override
  State<_ServerEditor> createState() => _ServerEditorState();
}

class _ServerEditorState extends State<_ServerEditor> {
  static const _customDetour = '\n';
  static const _keepStrategy = '\n';
  final _form = GlobalKey<FormState>();
  late String _type = widget.existing?.type ?? widget.preset?.$3 ?? 'https';
  late bool _enabled = widget.existing?.enabled ?? true;
  late final _address = TextEditingController(text: widget.preset?.$4);
  late final _detour = TextEditingController(
    text: dnsSafeLabel(widget.existing?.detour ?? ''),
  );
  late String _detourChoice =
      widget.existing?.detour ?? widget.preset?.$5 ?? '';
  late String _addressStrategy = widget.existing == null
      ? ''
      : widget.existing!.addressStrategy ?? _keepStrategy;
  late String _strategy = widget.existing == null
      ? ''
      : widget.existing!.strategy ?? _keepStrategy;
  List<String> _detours = const [];
  bool _detoursUnavailable = false;
  String _tag = '';
  String? _resolver, _clientSubnet;

  @override
  void initState() {
    super.initState();
    unawaited(_loadDetours());
  }

  Future<void> _loadDetours() async {
    try {
      final detours = await widget.loadDetours();
      if (mounted) setState(() => _detours = detours);
    } catch (_) {
      if (mounted) setState(() => _detoursUnavailable = true);
    }
  }

  @override
  void dispose() {
    _address.dispose();
    _detour.dispose();
    super.dispose();
  }

  Future<void> _save() => widget.commit(
    (api) => api.saveServer(
      existing: widget.existing,
      tag: _tag,
      type: _type,
      enabled: _enabled,
      detour: _detourChoice == _customDetour ? _detour.text : _detourChoice,
      replacementAddress: _address.text.trim().isEmpty ? null : _address.text,
      addressResolver: _resolver,
      addressStrategy: _addressStrategy == _keepStrategy
          ? null
          : _addressStrategy,
      strategy: _strategy == _keepStrategy ? null : _strategy,
      clientSubnet: _clientSubnet,
    ),
  );

  Widget _strategyField(
    String field,
    String label,
    String value,
    ValueChanged<String> onChanged, {
    required bool allowKeep,
  }) => _dropdown(
    key: ValueKey('dns-server-$field'),
    label: label,
    value: value,
    choices: {
      if (allowKeep) _keepStrategy: strings.keepUndetectedOriginalValue,
      '': strings.leaveIt,
      for (final strategy in dnsStrategies) strategy: strategy,
    },
    onChanged: (next) => setState(() => onChanged(next)),
  );

  @override
  Widget build(BuildContext context) {
    final existing = widget.existing;
    final protectedBy = widget.protectedBy;
    final canChangeEnabled = existing?.enabled != true || protectedBy == null;
    final initialResolver = dnsSafeLabel(existing?.addressResolver ?? '');
    final types = ['udp', 'tcp', 'https', 'tls', 'quic', 'h3', 'local'];
    return _DnsChangeDialog(
      panelKey: const ValueKey('dns-server-panel'),
      title: existing == null ? strings.newDnsServer : strings.editDnsServers,
      form: _form,
      onSubmit: _save,
      content: _fields([
        AckwrapFormColumns(
          columns: 3,
          minViewportWidth: 768,
          minColumnWidth: 130,
          children: [
            if (existing != null)
              _dnsReadOnly(
                strings.dnsTag,
                _label(existing.tag),
                focusable: true,
              )
            else
              AckwrapField(
                label: strings.dnsTag,
                child: TextFormField(
                  key: const ValueKey('dns-server-tag'),
                  initialValue: widget.preset?.$2,
                  decoration: const InputDecoration(errorMaxLines: 2),
                  validator: (value) {
                    final tag = value!.trim();
                    return tag.isEmpty ||
                            tag.toLowerCase() == 'fakeip' ||
                            dnsSafeLabel(tag) == null
                        ? strings.enterValidTagWhichCannotUse
                        : null;
                  },
                  onSaved: (value) => _tag = value!.trim(),
                ),
              ),
            _dropdown<String>(
              key: const ValueKey('dns-server-type'),
              label: strings.typeLabel,
              value: _type,
              choices: {for (final type in types) type: type},
              onChanged: existing == null
                  ? (value) => setState(() => _type = value)
                  : null,
            ),
            if (_type == 'local')
              _dnsReadOnly(strings.address, strings.systemParser)
            else
              AckwrapField(
                label: strings.address,
                child: TextFormField(
                  key: const ValueKey('dns-server-address'),
                  controller: _address,
                  obscureText: true,
                  enableSuggestions: false,
                  enableIMEPersonalizedLearning: false,
                  autocorrect: false,
                  decoration: InputDecoration(
                    hintText: existing == null
                        ? _type == 'https' || _type == 'h3'
                              ? 'resolver.example'
                              : '192.0.2.53'
                        : strings.keepEmptyOriginalAddress,
                    helperText: existing == null
                        ? null
                        : strings.current(existing.addressLabel.toString()),
                    helperMaxLines: 2,
                    errorMaxLines: 2,
                  ),
                  validator: (value) {
                    final address = value!.trim();
                    return address.isEmpty && existing != null
                        ? null
                        : dnsServerAddressError(address, _type);
                  },
                ),
              ),
            AckwrapField(
              label: strings.addressResolver,
              child: TextFormField(
                key: const ValueKey('dns-server-address-resolver'),
                initialValue: initialResolver,
                decoration: InputDecoration(
                  hintText: strings.dnsServerTagAvailable,
                  helperText: initialResolver == null
                      ? strings.originalValueHiddenLeavingEmpty
                      : null,
                  helperMaxLines: 2,
                  errorMaxLines: 2,
                ),
                validator: (value) {
                  if (value == initialResolver) return null;
                  final tag = value!.trim();
                  return dnsAddressResolverError(tag);
                },
                onSaved: (value) {
                  final tag = value!.trim();
                  _resolver =
                      value == initialResolver ||
                          (tag.isEmpty && initialResolver == null)
                      ? null
                      : tag;
                },
              ),
            ),
            _strategyField(
              'address-strategy',
              'Address Strategy',
              _addressStrategy,
              (value) => _addressStrategy = value,
              allowKeep: existing != null && existing.addressStrategy == null,
            ),
            _strategyField(
              'strategy',
              'Strategy',
              _strategy,
              (value) => _strategy = value,
              allowKeep: existing != null && existing.strategy == null,
            ),
            _dropdown(
              key: const ValueKey('dns-server-detour-choice'),
              label: strings.detour,
              value: _detourChoice,
              choices: {
                '': strings.defaultOutbound,
                'direct': 'direct',
                'proxy': 'proxy',
                for (final name in _detours) name: name,
                if (_detourChoice != _customDetour)
                  _detourChoice: _label(
                    _detourChoice,
                    empty: strings.defaultOutbound,
                  ),
                _customDetour: strings.customOutstations,
              },
              onChanged: (value) => setState(() => _detourChoice = value),
            ),
            _dnsSubnetField(
              key: const ValueKey('dns-server-subnet'),
              current: existing?.clientSubnetLabel ?? '',
              onSaved: (value) => _clientSubnet = value,
            ),
            Padding(
              padding: EdgeInsets.only(
                top: MediaQuery.sizeOf(context).width >= 768 ? 6 : 0,
              ),
              child: AckwrapCheckbox(
                label: strings.enable,
                inline: true,
                value: _enabled,
                onChanged: canChangeEnabled
                    ? (value) => setState(() => _enabled = value)
                    : null,
              ),
            ),
          ],
        ),
        _DnsHint(strings.addressParserAndAddressStrategyOnly),
        if (!canChangeEnabled)
          _DnsHint(strings.cannotBeDisabledAtThisTime(protectedBy.toString())),
        if (_detoursUnavailable) _DnsHint(strings.unableToReadPolicyGroupYou),
        if (_detourChoice == _customDetour)
          AckwrapField(
            label: strings.customOutstations2,
            child: TextFormField(
              key: const ValueKey('dns-server-detour'),
              controller: _detour,
              decoration: const InputDecoration(errorMaxLines: 2),
              validator: (value) {
                final detour = value!.trim();
                return detour.isEmpty ||
                        dnsSafeLabel(detour) == null ||
                        detour == 'block' ||
                        detour == 'reject'
                    ? strings.fillInValidCheckoutLabelDo
                    : null;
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
      title: existing == null ? strings.addHostsMap : strings.editHostsMap,
      form: _form,
      onSubmit: _save,
      content: _fields([
        _DnsFormField(
          strings.accurateDomainName,
          help: strings.wildcardsNotSupportedInternationalizedDomainNames,
          child: TextFormField(
            key: const ValueKey('dns-host-domain'),
            initialValue: existing?.domain,
            decoration: InputDecoration(
              hintText: strings.likeApiExampleCom,
              errorMaxLines: 2,
            ),
            validator: (value) => dnsHostDomainError(value!),
            onSaved: (value) => _domain = value!.trim(),
          ),
        ),
        _DnsFormField(
          strings.returnToAddress,
          help: strings.oneIpv4OrIpv6UpTo,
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
          label: strings.remarks,
          child: TextFormField(
            key: const ValueKey('dns-host-comment'),
            initialValue: initialComment,
            decoration: InputDecoration(
              hintText: strings.optional,
              helperText: initialComment == null
                  ? strings.originalNoteHiddenItLeftBlank
                  : null,
              errorMaxLines: 2,
            ),
            validator: (value) => value!.trim().runes.length > 200
                ? strings.remarksCannotExceed200Characters
                : null,
            onSaved: (value) {
              final comment = value!.trim();
              _comment = comment.isEmpty && initialComment == null
                  ? existing!.comment
                  : comment;
            },
          ),
        ),
        AckwrapCheckbox(
          label: strings.enableThisMapAfterSaving,
          inline: true,
          value: _enabled,
          onChanged: (value) => setState(() => _enabled = value),
        ),
      ], spacing: 16),
    );
  }
}

class _DnsRuleEditor extends StatefulWidget {
  const _DnsRuleEditor({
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
  State<_DnsRuleEditor> createState() => _DnsRuleEditorState();
}

class _DnsMatchDraft {
  _DnsMatchDraft(this.id, this.condition, [this.text = '']);

  final int id;
  String condition, text;

  static List<String> values(String value) => value
      .split('\n')
      .map((line) => line.trim())
      .where((line) => line.isNotEmpty)
      .toList(growable: false);
}

class _DnsRuleEditorState extends State<_DnsRuleEditor> {
  final _form = GlobalKey<FormState>();
  int _nextId = 0;
  late final List<_DnsMatchDraft> _matches = [
    for (final entry
        in (widget.existing?.editableMatches ??
                const {'domain_suffix': <String>[]})
            .entries)
      _DnsMatchDraft(_nextId++, entry.key, entry.value.join('\n')),
  ];
  late String _server =
      widget.availableServers
          .where((server) => server.tag == widget.existing?.server)
          .firstOrNull
          ?.tag ??
      '';
  late bool _enabled = widget.existing?.enabled ?? true;
  late bool _disableCache = widget.existing?.disableCache ?? false;
  int _ttl = 0;
  String? _clientSubnet;

  Future<void> _save() => widget.commit(
    (api) => api.saveRule(
      existing: widget.existing,
      newPriority: widget.newPriority,
      server: widget.availableServers.firstWhere(
        (server) => server.tag == _server,
      ),
      matches: {
        for (final match in _matches)
          match.condition: _DnsMatchDraft.values(match.text),
      },
      enabled: _enabled,
      disableCache: _disableCache,
      rewriteTtl: _ttl,
      clientSubnet: _clientSubnet,
    ),
  );

  Widget _matchType(_DnsMatchDraft match, {required bool first}) => Row(
    crossAxisAlignment: CrossAxisAlignment.end,
    spacing: 8,
    children: [
      Expanded(
        child: _dropdown(
          key: ValueKey(
            first ? 'dns-rule-condition' : 'dns-rule-condition:${match.id}',
          ),
          label: strings.matchingConditions,
          value: match.condition,
          choices: {
            for (final item in dnsRuleConditions)
              if (item == match.condition ||
                  !_matches.any((row) => row.condition == item))
                item: item,
          },
          onChanged: (value) => setState(() => match.condition = value),
        ),
      ),
      if (_matches.length > 1)
        AckwrapIconAction(
          key: ValueKey('dns-rule-remove:${match.id}'),
          label: strings.removeThisMatchingCondition,
          icon: Icons.remove_circle_outline,
          onPressed: () => setState(() => _matches.remove(match)),
        ),
    ],
  );

  Widget _matchValues(_DnsMatchDraft match, {required bool first}) {
    final (hint, help) = switch (match.condition) {
      'geosite' => ('cn\ngeolocation-!cn', strings.oneGeositeClassNamePerRow),
      'rule_set' => ('geosite-cn', strings.configuredRuleSetTabForEach),
      'query_type' => ('A\nAAAA', strings.oneUppercaseDnsQueryTypeOr),
      'network' => ('tcp\nudp', strings.oneNetworkTypePerRowTcp),
      'protocol' => ('dns\ntls', strings.oneNameForEachRowE),
      'clash_mode' => ('rule', strings.onlyFillsInOneClashMode),
      'domain_keyword' => ('example\ncdn', strings.domainNameKeywordForEachRow),
      'domain_regex' => (
        r'^api\d+\.example\.test$',
        strings.oneGoRegularExpressionPerRow,
      ),
      _ => ('baidu.com\nqq.com', strings.oneValuePerRow),
    };
    return KeyedSubtree(
      key: ObjectKey(match),
      child: _DnsFormField(
        strings.matchValue,
        help: help,
        child: _DnsTextArea(
          fieldKey: ValueKey(
            first ? 'dns-rule-values' : 'dns-rule-values:${match.id}',
          ),
          value: match.text,
          hint: hint,
          height: 121,
          validator: (value) => dnsRuleValuesError(
            match.condition,
            _DnsMatchDraft.values(value!),
          ),
          onChanged: (value) => match.text = value,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final existing = widget.existing;
    final t = AckwrapTokens.of(context);
    final nextCondition = dnsRuleConditions
        .where(
          (condition) => !_matches.any((row) => row.condition == condition),
        )
        .firstOrNull;
    final choices = {
      '': strings.selectServer,
      for (final server in widget.availableServers)
        if (server.tag.isNotEmpty) server.tag: _label(server.tag),
    };
    return _DnsChangeDialog(
      panelKey: const ValueKey('dns-rule-panel'),
      title: existing == null ? strings.newDnsRule : strings.editDnsRules,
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
            _matchType(_matches.first, first: true),
            _dropdown<String>(
              key: const ValueKey('dns-rule-server'),
              label: strings.dnsServer,
              value: _server,
              choices: choices,
              onChanged: (value) => setState(() => _server = value),
              validator: (value) =>
                  value == '' ? strings.selectServerThatHasBeenEnabled : null,
            ),
          ],
        ),
        _matchValues(_matches.first, first: true),
        for (final match in _matches.skip(1)) ...[
          _matchType(match, first: false),
          _matchValues(match, first: false),
        ],
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: AckwrapActionButton(
            key: const ValueKey('dns-rule-add-match'),
            label: strings.addMatchConditions,
            icon: Icons.add,
            onPressed: nextCondition == null
                ? null
                : () => setState(
                    () =>
                        _matches.add(_DnsMatchDraft(_nextId++, nextCondition)),
                  ),
          ),
        ),
        AckwrapFormColumns(
          columns: 2,
          minViewportWidth: 768,
          columnGap: 16,
          rowGap: 16,
          children: [
            AckwrapField(
              label: strings.rewriteTtl,
              child: TextFormField(
                key: const ValueKey('dns-rule-ttl'),
                initialValue: '${existing?.rewriteTtl ?? 0}',
                keyboardType: TextInputType.number,
                decoration: InputDecoration(
                  hintText: strings.text0MeansNoRewrite,
                  errorMaxLines: 2,
                ),
                validator: (text) {
                  final number = _ttlValue(text);
                  return number == null || number < 0 || number > 0xffffffff
                      ? strings.enterInteger04294967295
                      : null;
                },
                onSaved: (text) => _ttl = _ttlValue(text)!,
              ),
            ),
            _dnsSubnetField(
              key: const ValueKey('dns-rule-subnet'),
              current: existing?.clientSubnetLabel ?? '',
              onSaved: (value) => _clientSubnet = value,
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
                  label: strings.enableRule,
                  inline: true,
                  value: _enabled,
                  onChanged: (value) => setState(() => _enabled = value),
                ),
                AckwrapCheckbox(
                  label: strings.disableDnsCacheForThisRule,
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

Widget _dnsSubnetField({
  required Key key,
  required String current,
  required ValueChanged<String?> onSaved,
}) {
  final hidden = current.startsWith(strings.invalid);
  return AckwrapField(
    label: strings.clientSubnet,
    child: TextFormField(
      key: key,
      initialValue: hidden ? '' : current,
      decoration: InputDecoration(
        hintText: strings.forExample203113024,
        helperText: hidden ? strings.originalValueHiddenLeavingEmpty : null,
        helperMaxLines: 2,
        errorMaxLines: 2,
      ),
      validator: (value) => dnsClientSubnetError(value ?? ''),
      onSaved: (value) {
        final text = (value ?? '').trim();
        onSaved(text == current || (hidden && text.isEmpty) ? null : text);
      },
    ),
  );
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
    this.onSaved,
    this.onChanged,
  });
  final Key fieldKey;
  final String? value;
  final String hint;
  final double height;
  final FormFieldValidator<String> validator;
  final FormFieldSetter<String>? onSaved;
  final ValueChanged<String>? onChanged;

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
        onChanged: onChanged,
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
    content: Text(
      strings.determinesToDeleteThisOperationCannot(target.toString()),
    ),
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
          _DnsHint(_writeNotice),
          if (_error case final message?)
            AckwrapNotice(isError: true, message: message),
        ]),
        actions: [
          AckwrapActionButton(
            label: strings.cancel,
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
                ? strings.working
                : widget.destructive
                ? strings.confirmDelete
                : strings.save,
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
    message: strings.readOnlyKeepOriginalValueWhile,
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
