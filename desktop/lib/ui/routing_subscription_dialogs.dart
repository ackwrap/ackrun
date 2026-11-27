part of 'routing_page.dart';

typedef _SubscriptionSaved = ({
  DesktopRouteSubscription item,
  RuleReferenceAction? reference,
});

class _RuleSubscriptionEditor extends StatefulWidget {
  const _RuleSubscriptionEditor({required this.existing, required this.onSave});

  final DesktopRouteSubscription? existing;
  final Future<DesktopRouteSubscription> Function(RuleSubscriptionDraft) onSave;

  @override
  State<_RuleSubscriptionEditor> createState() =>
      _RuleSubscriptionEditorState();
}

class _RuleSubscriptionEditorState extends State<_RuleSubscriptionEditor> {
  final _form = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.existing?.name);
  late final _tag = TextEditingController(text: widget.existing?.tag);
  final _url = TextEditingController();
  late final _time = TextEditingController(
    text: switch (widget.existing?.syncTime) {
      null => '04:00:00',
      '—' => '',
      final value => value,
    },
  );
  late final _day = TextEditingController(
    text: '${widget.existing?.syncDay ?? 0}',
  );
  late bool _enabled = widget.existing?.enabled ?? true;
  late bool _useProxy = widget.existing?.useProxy ?? false;
  late String _format = widget.existing?.format ?? 'auto';
  late String _mode = widget.existing?.syncMode ?? 'daily';
  bool _generate = true;
  var _outbound = RuleReferenceAction.proxy;
  bool _saving = false, _requiresRefresh = false;
  String? _error;

  bool get _editing => widget.existing != null;

  @override
  void dispose() {
    for (final field in [_name, _tag, _url, _time, _day]) {
      field.dispose();
    }
    super.dispose();
  }

  Future<void> _submit() async {
    if (_saving || _requiresRefresh || !_form.currentState!.validate()) return;
    final draft = (
      name: _name.text,
      tag: _tag.text,
      url: _url.text,
      enabled: _enabled,
      format: _format,
      useProxy: _useProxy,
      syncMode: _mode,
      syncTime: _time.text,
      syncDay: int.tryParse(_day.text.trim()) ?? 0,
    );
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final item = await widget.onSave(draft);
      if (!mounted) return;
      Navigator.of(context).pop<_SubscriptionSaved>((
        item: item,
        reference: !_editing && _generate ? _outbound : null,
      ));
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _requiresRefresh =
            error is RuleSubscriptionChanged ||
            _subscriptionWriteUncertain(error);
        _error = _ruleSubscriptionError(
          error,
          _requiresRefresh
              ? strings.couldNotConfirmSavedResultClose
              : strings.cannotSaveRuleSubscriptionsCheckThat,
        );
      });
    }
  }

  Widget _field(
    String id,
    String label,
    TextEditingController controller, {
    String? hint,
    String? Function(String)? validate,
    bool secret = false,
    IconData? icon,
    TextInputType? keyboard,
  }) => AckwrapField(
    label: label,
    labelStyle: _subscriptionLabel(context),
    child: TextFormField(
      key: ValueKey('rule-subscription-$id'),
      controller: controller,
      readOnly: _saving,
      enabled: !_saving,
      obscureText: secret,
      autocorrect: false,
      enableSuggestions: false,
      enableIMEPersonalizedLearning: false,
      keyboardType: keyboard,
      textInputAction: TextInputAction.next,
      style: _subscriptionLabel(context),
      validator: validate == null ? null : (value) => validate(value ?? ''),
      decoration: InputDecoration(
        hintText: hint,
        errorMaxLines: 2,
        suffixIcon: icon == null ? null : Icon(icon, size: 14),
        suffixIconConstraints: const BoxConstraints(minWidth: 30),
      ),
    ),
  );

  Widget _select(
    String id,
    String label,
    String value,
    List<String> items,
    ValueChanged<String> changed,
  ) => AckwrapField(
    label: label,
    labelStyle: _subscriptionLabel(context),
    child: AckwrapSelect<String>(
      fieldKey: ValueKey('rule-subscription-$id'),
      value: value,
      items: [
        for (final item in items)
          DropdownMenuItem(value: item, child: Text(item)),
      ],
      onChanged: _saving
          ? null
          : (value) {
              if (value != null) setState(() => changed(value));
            },
    ),
  );

  Widget _checkbox(
    String id,
    String label,
    bool value,
    ValueChanged<bool> changed,
  ) => AckwrapCheckbox(
    key: ValueKey('rule-subscription-$id'),
    label: label,
    value: value,
    inline: true,
    inlineGap: 8,
    labelStyle: _subscriptionLabel(context),
    onChanged: _saving ? null : (value) => setState(() => changed(value)),
  );

  @override
  Widget build(BuildContext context) => PopScope<_SubscriptionSaved>(
    canPop: !_saving,
    child: AckwrapDialog(
      size: AckwrapDialogSize.large,
      panelKey: const ValueKey('rule-subscription-form'),
      title: Text(
        _editing ? strings.editRuleSubscription : strings.newRuleSubscription,
      ),
      focusClose: true,
      closable: !_saving,
      reserveScrollbarSpace: true,
      content: Form(
        key: _form,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 12,
          children: [
            AckwrapFormColumns(
              columns: 2,
              children: [
                _field(
                  'name',
                  strings.name,
                  _name,
                  hint: strings.subscriptionName,
                  validate: validateRuleSubscriptionName,
                ),
                _field(
                  'tag',
                  strings.setOfRulesTag,
                  _tag,
                  hint: strings.likePravate,
                  validate: validateRuleSubscriptionTag,
                ),
              ],
            ),
            _field(
              'url',
              strings.downloadAddress,
              _url,
              hint: _editing ? strings.keepEmptyOriginalAddress : 'https://...',
              secret: true,
              keyboard: TextInputType.url,
              validate: (value) =>
                  validateRuleSubscriptionUrl(value, replacing: _editing),
            ),
            AckwrapFormColumns(
              columns: 2,
              children: [
                _select(
                  'format',
                  strings.format,
                  _format,
                  ruleSubscriptionFormats,
                  (value) => _format = value,
                ),
                _select(
                  'cycle',
                  strings.synchronizationCycle,
                  _mode,
                  ruleSubscriptionSyncModes,
                  (value) => _mode = value,
                ),
                _field(
                  'time',
                  strings.synchronizationTime,
                  _time,
                  hint: '04:00:00',
                  keyboard: TextInputType.datetime,
                  icon: Icons.schedule,
                  validate: (value) => _mode == 'off'
                      ? null
                      : validateRuleSubscriptionTime(value),
                ),
                _field(
                  'day',
                  strings.sundayDate2,
                  _day,
                  keyboard: TextInputType.number,
                  validate: (value) => validateRuleSubscriptionDay(
                    _mode,
                    int.tryParse(value.trim()),
                  ),
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Wrap(
                spacing: 20,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  _checkbox(
                    'enabled',
                    strings.enable,
                    _enabled,
                    (value) => _enabled = value,
                  ),
                  _checkbox(
                    'use-proxy',
                    strings.downloadProxy,
                    _useProxy,
                    (value) => _useProxy = value,
                  ),
                  if (!_editing) ...[
                    _checkbox(
                      'generate',
                      strings.generateReferenceRulesSimultaneously,
                      _generate,
                      (value) => _generate = value,
                    ),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      spacing: 8,
                      children: [
                        Text(
                          strings.referenceActions,
                          style: _subscriptionLabel(context),
                        ),
                        SizedBox(
                          width: 112,
                          child: AckwrapSelect<RuleReferenceAction>(
                            fieldKey: const ValueKey(
                              'rule-subscription-outbound',
                            ),
                            label: strings.referenceActions,
                            showLabel: false,
                            value: _outbound,
                            items: [
                              for (final action in RuleReferenceAction.values)
                                DropdownMenuItem(
                                  value: action,
                                  child: Text(action.name),
                                ),
                            ],
                            onChanged: _saving
                                ? null
                                : (value) {
                                    if (value != null) {
                                      setState(() => _outbound = value);
                                    }
                                  },
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
            if (_error case final error?)
              AckwrapNotice(message: error, isError: true),
          ],
        ),
      ),
      actions: [
        AckwrapActionButton(
          label: strings.cancel,
          onPressed: _saving ? null : () => Navigator.of(context).pop(),
        ),
        AckwrapActionButton(
          key: const ValueKey('rule-subscription-save'),
          label: _saving
              ? strings.saving3
              : (_editing
                    ? strings.updateSubscriptions
                    : strings.addSubscription),
          icon: Icons.link,
          variant: AckwrapButtonVariant.successAction,
          onPressed: _saving || _requiresRefresh ? null : _submit,
        ),
      ],
    ),
  );
}

sealed class _SubscriptionCommand {
  const _SubscriptionCommand();
}

class _SubscriptionEdit extends _SubscriptionCommand {
  const _SubscriptionEdit();
}

class _SubscriptionDelete extends _SubscriptionCommand {
  const _SubscriptionDelete();
}

class _SubscriptionSync extends _SubscriptionCommand {
  const _SubscriptionSync();
}

class _SubscriptionToggle extends _SubscriptionCommand {
  const _SubscriptionToggle();
}

class _SubscriptionPreview extends _SubscriptionCommand {
  const _SubscriptionPreview();
}

class _SubscriptionReference extends _SubscriptionCommand {
  const _SubscriptionReference(this.action);
  final RuleReferenceAction action;
}

class _RuleSubscriptionActions extends StatelessWidget {
  const _RuleSubscriptionActions({required this.item, required this.syncing});

  final DesktopRouteSubscription item;
  final bool syncing;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final type = Theme.of(context).textTheme;
    Widget action(
      String label,
      _SubscriptionCommand command, {
      IconData? icon,
      bool enabled = true,
      bool danger = false,
    }) => AckwrapActionButton(
      label: label,
      icon: icon,
      variant: danger
          ? AckwrapButtonVariant.dangerAction
          : AckwrapButtonVariant.secondary,
      onPressed: enabled
          ? () => Navigator.of(context).pop<_SubscriptionCommand>(command)
          : null,
    );
    Widget group(String label, IconData icon, List<Widget> buttons) =>
        _SubscriptionBox(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                spacing: 8,
                children: [
                  Icon(icon, size: 15),
                  Flexible(child: Text(label, style: type.titleSmall)),
                ],
              ),
              const SizedBox(height: 12),
              for (final (i, button) in buttons.indexed) ...[
                if (i != 0) const SizedBox(height: 8),
                button,
              ],
            ],
          ),
        );
    final groups = [
      group(strings.generateReferenceRules, Icons.alt_route, [
        for (final choice in RuleReferenceAction.values)
          action(
            choice.name,
            _SubscriptionReference(choice),
            enabled: item.canEdit,
          ),
      ]),
      group(strings.contentsAndUpdates, Icons.data_object, [
        Tooltip(
          message: item.canPreview
              ? strings.readsBackendRuleSetDownloadsFrom
              : strings.binaryRuleSetDoesNotProvide,
          child: action(
            strings.preview,
            const _SubscriptionPreview(),
            icon: Icons.data_object,
            enabled: item.canPreview,
          ),
        ),
        action(
          strings.synchronizeImmediately,
          const _SubscriptionSync(),
          icon: Icons.refresh,
          enabled: !syncing,
        ),
      ]),
      group(strings.subscriptions, Icons.edit_outlined, [
        action(
          item.enabled ? strings.disable : strings.enable,
          const _SubscriptionToggle(),
          icon: Icons.power_settings_new,
          enabled: item.canEdit,
        ),
        action(
          strings.editSubscription,
          const _SubscriptionEdit(),
          icon: Icons.edit_outlined,
          enabled: item.canEdit,
        ),
        action(
          strings.deleteSubscriptions,
          const _SubscriptionDelete(),
          icon: Icons.delete_outline,
          enabled: item.canEdit,
          danger: true,
        ),
      ]),
    ];
    return AckwrapDialog(
      panelKey: const ValueKey('rule-subscription-actions'),
      size: AckwrapDialogSize.large,
      title: Row(
        spacing: 8,
        children: [
          const Icon(Icons.cloud_outlined, size: 18),
          Flexible(child: Text(item.name)),
        ],
      ),
      focusClose: true,
      reserveScrollbarSpace: true,
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 16,
        children: [
          _SubscriptionBox(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 4,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(item.tag, style: type.titleSmall),
                    DecoratedBox(
                      decoration: BoxDecoration(
                        color: t.buttonFill,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        child: Text(item.format, style: type.labelSmall),
                      ),
                    ),
                    Text(
                      _ruleSubscriptionSyncLabel(item, waiting: syncing),
                      style: type.labelSmall?.copyWith(color: t.tertiary),
                    ),
                  ],
                ),
                Text(
                  strings.addressHidden,
                  style: _subscriptionLabel(
                    context,
                  )?.copyWith(color: t.secondary),
                ),
                if (item.syncStatus == 'failed' && !syncing)
                  Text(
                    strings.synchronisingFailedCheckDownloadAddressFormat,
                    style: type.bodySmall?.copyWith(color: t.error),
                  ),
                if (!item.canEdit)
                  Text(
                    strings.backendDoesNotReturnFullEditable,
                    style: type.bodySmall?.copyWith(color: t.secondary),
                  ),
              ],
            ),
          ),
          LayoutBuilder(
            builder: (context, constraints) {
              final split =
                  MediaQuery.sizeOf(context).width >= 640 &&
                  constraints.maxWidth >=
                      MediaQuery.textScalerOf(context).scale(510);
              if (!split) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 12,
                  children: groups,
                );
              }
              return IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 12,
                  children: [
                    for (final group in groups) Expanded(child: group),
                  ],
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}

class _DeleteRuleSubscription extends StatelessWidget {
  const _DeleteRuleSubscription({required this.item});

  final DesktopRouteSubscription item;

  @override
  Widget build(BuildContext context) => AckwrapDialog(
    panelKey: const ValueKey('rule-subscription-delete'),
    size: AckwrapDialogSize.small,
    title: Text(strings.deleteRuleSubscription),
    focusClose: true,
    content: Text(strings.confirmDeleteRuleSubscription(item.name.toString())),
    actions: [
      AckwrapActionButton(
        label: strings.cancel,
        onPressed: () => Navigator.of(context).pop(),
      ),
      AckwrapActionButton(
        label: strings.confirmDelete,
        variant: AckwrapButtonVariant.dangerAction,
        onPressed: () => Navigator.of(context).pop(true),
      ),
    ],
  );
}

class _RuleSubscriptionContent extends StatefulWidget {
  const _RuleSubscriptionContent({required this.item, required this.read});

  final DesktopRouteSubscription item;
  final Future<RuleSubscriptionPreview> Function() read;

  @override
  State<_RuleSubscriptionContent> createState() =>
      _RuleSubscriptionContentState();
}

class _RuleSubscriptionContentState extends State<_RuleSubscriptionContent> {
  late Future<RuleSubscriptionPreview> _request = widget.read();

  @override
  Widget build(BuildContext context) => AckwrapDialog(
    size: AckwrapDialogSize.large,
    panelKey: const ValueKey('rule-subscription-preview'),
    focusClose: true,
    title: Row(
      spacing: 8,
      children: [
        const Icon(Icons.data_object, size: 18),
        Flexible(
          child: Text(strings.conversionResults(widget.item.name.toString())),
        ),
      ],
    ),
    content: FutureBuilder<RuleSubscriptionPreview>(
      future: _request,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return LinearProgressIndicator(
            semanticsLabel: strings.readingRuleSet,
          );
        }
        if (snapshot.hasError) {
          return AckwrapNotice(
            message: _ruleSubscriptionError(
              snapshot.error!,
              strings.cannotPreviewRuleSetCheckSynchronisation,
            ),
            isError: true,
            actionLabel: strings.tryAgain,
            onAction: () => setState(() => _request = widget.read()),
          );
        }
        final preview = snapshot.requireData;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 8,
          children: [
            if (preview.partial) Text(strings.onlyContentOfSupportedAndDe),
            SizedBox(
              height: 484,
              child: TextFormField(
                key: const ValueKey('rule-subscription-json'),
                initialValue: preview.json,
                readOnly: true,
                expands: true,
                maxLines: null,
                textAlignVertical: TextAlignVertical.top,
                style: _subscriptionLabel(
                  context,
                )?.copyWith(fontFamily: 'monospace', height: 5 / 3),
              ),
            ),
          ],
        );
      },
    ),
  );
}

class _SubscriptionBox extends StatelessWidget {
  const _SubscriptionBox({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: t.base,
        border: Border.all(color: t.border),
        borderRadius: BorderRadius.circular(t.radiusLarge),
      ),
      child: Padding(padding: const EdgeInsets.all(13), child: child),
    );
  }
}

TextStyle? _subscriptionLabel(BuildContext context) =>
    Theme.of(context).textTheme.bodySmall?.copyWith(height: 4 / 3);
