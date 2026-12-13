part of 'ai_workbench_page.dart';

extension _AiWorkbenchProfilesView on _AiWorkbenchPageState {
  List<Widget> _buildProfileSections(BuildContext context) {
    return [
      AdvancedToolSection(
        title: strings.aiCliStatusTitle,
        description: strings.aiCliStatusDesc,
        actions: const [],
        child: Column(
          spacing: 10,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final item in _cliInspections)
              _buildCliInspectionCard(context, item),
          ],
        ),
      ),
      AdvancedToolSection(
        title: strings.aiProfilesTitle,
        description: strings.aiProfilesDesc,
        actions: [
          AckwrapActionButton(
            key: const ValueKey('ai-profile-add'),
            label: strings.aiProfileAdd,
            icon: Icons.add_rounded,
            size: AckwrapButtonSize.toolbar,
            variant: AckwrapButtonVariant.primary,
            onPressed: _loadingProfiles ? null : () => _openProfileEditor(),
          ),
        ],
        child: _savedProfiles.isEmpty
            ? Text(
                strings.aiProfileEmpty,
                style: Theme.of(context).textTheme.bodySmall,
              )
            : Column(
                spacing: 10,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final profile in _savedProfiles)
                    _buildProfileCard(context, profile),
                ],
              ),
      ),
    ];
  }

  Widget _buildCliInspectionCard(BuildContext context, AiCliInspection info) {
    final t = AckwrapTokens.of(context);
    final theme = Theme.of(context);
    final endpointText = info.activeBaseUrl.isEmpty
        ? strings.aiCliOfficialDefault
        : info.activeBaseUrl;
    final details = <String>[
      endpointText,
      if (info.activeMaskedKey.isNotEmpty) info.activeMaskedKey,
      if (info.activeModel.isNotEmpty) info.activeModel,
    ].join(' · ');

    return DecoratedBox(
      decoration: BoxDecoration(
        color: t.inset,
        borderRadius: BorderRadius.circular(t.radiusMedium),
        border: Border.all(color: t.border),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 12,
          runSpacing: 8,
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 3,
              children: [
                Text(
                  info.cli.displayName,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  details,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: t.secondary,
                  ),
                ),
                if (info.targetPath.isNotEmpty)
                  Text(
                    info.targetPath,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: t.tertiary,
                      fontFamily: 'Consolas',
                      fontSize: 11,
                    ),
                  ),
                if (info.hasOfficialOAuthLogin)
                  Text(
                    strings.aiCliOAuthPreserved,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: t.success,
                      fontSize: 11,
                    ),
                  ),
              ],
            ),
            if (info.baselineBackupExists)
              AckwrapActionButton(
                key: ValueKey('ai-restore-${info.cli.id}'),
                label: strings.aiCliRestoreBaseline,
                icon: Icons.restore_rounded,
                size: AckwrapButtonSize.toolbar,
                onPressed: () => _restoreBaseline(info.cli),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildProfileCard(BuildContext context, AiApiProfile profile) {
    final t = AckwrapTokens.of(context);
    final theme = Theme.of(context);
    final isActive = _activeProfileIds[profile.cli] == profile.id;
    final validation = _validations[profile.id];
    final validating = _validatingIds.contains(profile.id);
    final isOfficialMode = profile.mode == AiProfileMode.officialAccount;
    final summaryParts = <String>[
      profile.cli.displayName,
      isOfficialMode
          ? strings.aiProfileModeOfficial
          : (profile.baseUrl.isEmpty
                ? strings.aiCliOfficialDefault
                : profile.baseUrl),
      if (!isOfficialMode && profile.maskedKey.isNotEmpty) profile.maskedKey,
      if (!isOfficialMode && profile.defaultModel.isNotEmpty)
        profile.defaultModel,
      '${profile.priceMultiplier.toStringAsFixed(2)}x',
    ];

    return DecoratedBox(
      decoration: BoxDecoration(
        color: t.inset,
        borderRadius: BorderRadius.circular(t.radiusMedium),
        border: Border.all(color: isActive ? t.accent : t.border),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 8,
          children: [
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 12,
              runSpacing: 8,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 3,
                  children: [
                    Wrap(
                      spacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          profile.name,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        if (isActive)
                          AckwrapStatusPill(
                            label: strings.aiProfileActiveBadge,
                            highlight: true,
                          ),
                      ],
                    ),
                    Text(
                      summaryParts.join(' · '),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: t.secondary,
                      ),
                    ),
                  ],
                ),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    if (profile.mode == AiProfileMode.apiEndpoint)
                      AckwrapActionButton(
                        key: ValueKey('ai-profile-test-${profile.id}'),
                        label: strings.aiProfileTest,
                        icon: Icons.network_check_rounded,
                        size: AckwrapButtonSize.toolbar,
                        onPressed: validating
                            ? null
                            : () => _validateProfile(profile),
                      ),
                    AckwrapActionButton(
                      key: ValueKey('ai-profile-apply-${profile.id}'),
                      label: strings.aiProfilePreviewApply,
                      icon: Icons.published_with_changes_rounded,
                      size: AckwrapButtonSize.toolbar,
                      variant: AckwrapButtonVariant.primary,
                      onPressed: () => _previewAndApplyProfile(profile),
                    ),
                    AckwrapIconAction(
                      label: strings.aiProfileEdit,
                      icon: Icons.edit_outlined,
                      size: AckwrapButtonSize.row,
                      onPressed: () => _openProfileEditor(existing: profile),
                    ),
                    AckwrapIconAction(
                      label: strings.delete,
                      icon: Icons.delete_outline,
                      size: AckwrapButtonSize.row,
                      variant: AckwrapButtonVariant.danger,
                      onPressed: () => _deleteProfile(profile),
                    ),
                  ],
                ),
              ],
            ),
            if (validation != null)
              Text(
                _formatValidationMessage(validation),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: validation.ok ? t.success : t.error,
                  fontSize: 11,
                ),
              ),
          ],
        ),
      ),
    );
  }

  String _formatValidationMessage(AiProfileValidationResult result) =>
      switch (result.code) {
        AiProfileValidationCode.officialAccount =>
          strings.aiProfileModeOfficial,
        AiProfileValidationCode.invalidBaseUrl ||
        AiProfileValidationCode.insecureBaseUrl ||
        AiProfileValidationCode.emptyApiKey ||
        AiProfileValidationCode.invalidApiKey => strings.aiProfileInvalidInput,
        AiProfileValidationCode.httpOk =>
          'HTTP ${result.statusCode ?? 200} · ${strings.latencyMs(result.latencyMs)}',
        AiProfileValidationCode.httpRedirect ||
        AiProfileValidationCode.httpError =>
          '${strings.checkFailed} (HTTP ${result.statusCode ?? 0}) · ${strings.latencyMs(result.latencyMs)}',
        AiProfileValidationCode.timeout ||
        AiProfileValidationCode.networkError =>
          '${strings.connectionFailed} · ${strings.latencyMs(result.latencyMs)}',
      };

  Future<void> _validateProfile(AiApiProfile profile) async {
    _updateState(() => _validatingIds.add(profile.id));
    try {
      final result = await _profiles.validateProfile(profile);
      _updateState(() => _validations[profile.id] = result);
    } catch (error) {
      if (mounted) _showError(error);
    } finally {
      _updateState(() => _validatingIds.remove(profile.id));
    }
  }

  Future<void> _restoreBaseline(AiProfileTargetCli cli) async {
    try {
      final restored = await _profiles.restoreBaseline(cli);
      if (!mounted || !restored) return;
      final nextActive = Map<AiProfileTargetCli, String>.from(_activeProfileIds)
        ..remove(cli);
      await _profiles.saveWorkspace(
        profiles: _savedProfiles,
        activeIds: nextActive,
      );
      await _reloadProfiles();
      if (mounted) {
        AckwrapToastHost.show(
          context,
          strings.aiCliRestored(cli.displayName),
          kind: AckwrapToastKind.success,
        );
      }
    } catch (error) {
      if (mounted) _showError(error);
    }
  }

  Future<void> _deleteProfile(AiApiProfile target) async {
    try {
      final next = _savedProfiles.where((p) => p.id != target.id).toList();
      final nextActive = Map<AiProfileTargetCli, String>.from(_activeProfileIds)
        ..removeWhere((_, id) => id == target.id);
      await _profiles.saveWorkspace(profiles: next, activeIds: nextActive);
      _updateState(() => _validations.remove(target.id));
      await _reloadProfiles();
      if (mounted) {
        AckwrapToastHost.show(
          context,
          strings.aiProfileDeleted,
          kind: AckwrapToastKind.success,
        );
      }
    } catch (error) {
      if (mounted) _showError(error);
    }
  }

  Future<void> _openProfileEditor({AiApiProfile? existing}) async {
    final saved = await _dialogs.show<AiApiProfile>(
      context,
      (_) => _AiProfileEditorDialog(existing: existing),
      dismissible: true,
    );
    if (!mounted || saved == null) return;
    try {
      final next = <AiApiProfile>[];
      var replaced = false;
      for (final item in _savedProfiles) {
        if (item.id == saved.id) {
          next.add(saved);
          replaced = true;
        } else {
          next.add(item);
        }
      }
      if (!replaced) next.add(saved);
      final nextActive = Map<AiProfileTargetCli, String>.from(_activeProfileIds);
      if (existing != null &&
          existing.cli != saved.cli &&
          nextActive[existing.cli] == existing.id) {
        nextActive.remove(existing.cli);
      }
      await _profiles.saveWorkspace(
        profiles: next,
        activeIds: nextActive,
      );
      _updateState(() => _validations.remove(saved.id));
      await _reloadProfiles();
      if (mounted) {
        AckwrapToastHost.show(
          context,
          strings.aiProfileSaved,
          kind: AckwrapToastKind.success,
        );
      }
    } catch (error) {
      if (mounted) _showError(error);
    }
  }

  Future<void> _previewAndApplyProfile(AiApiProfile profile) async {
    AiProfileApplyPlan plan;
    try {
      plan = await _profiles.planApply(profile);
    } catch (error) {
      if (mounted) _showError(error);
      return;
    }
    if (!mounted) return;
    final confirmed = await _dialogs.show<bool>(
      context,
      (dialogContext) {
        final t = AckwrapTokens.of(dialogContext);
        final codeStyle = TextStyle(
          fontSize: 11,
          fontFamily: 'Consolas',
          color: t.secondary,
        );
        return AckwrapDialog(
          size: AckwrapDialogSize.medium,
          title: Text(strings.aiProfileDiffTitle),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 420),
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 12,
                children: [
                  if (plan.preservesOfficialOAuth)
                    AckwrapNotice(message: strings.aiCliOAuthPreserved),
                  for (final diff in plan.diffs) ...[
                    Text(
                      diff.filePath,
                      style: codeStyle.copyWith(
                        color: t.text,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(strings.aiProfileDiffBefore, style: codeStyle),
                    DecoratedBox(
                      decoration: BoxDecoration(
                        color: t.elevated,
                        borderRadius: BorderRadius.circular(t.radiusMedium),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(10),
                        child: Text(
                          _diffContentOrPlaceholder(
                            diff.filePath,
                            diff.beforeRedacted,
                          ),
                          style: codeStyle,
                        ),
                      ),
                    ),
                    Text(strings.aiProfileDiffAfter, style: codeStyle),
                    DecoratedBox(
                      decoration: BoxDecoration(
                        color: t.elevated,
                        borderRadius: BorderRadius.circular(t.radiusMedium),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(10),
                        child: Text(
                          _diffContentOrPlaceholder(
                            diff.filePath,
                            diff.afterRedacted,
                          ),
                          key: const ValueKey('ai-profile-diff-after'),
                          style: codeStyle,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            AckwrapActionButton(
              label: strings.cancel,
              onPressed: () => Navigator.of(dialogContext).pop(false),
            ),
            AckwrapActionButton(
              key: const ValueKey('ai-profile-confirm-apply'),
              label: strings.aiProfileConfirmApply,
              variant: AckwrapButtonVariant.primary,
              onPressed: () => Navigator.of(dialogContext).pop(true),
            ),
          ],
        );
      },
      dismissible: true,
    );
    if (!mounted || confirmed != true) return;
    try {
      await _profiles.applyProfile(profile);
      final nextActive = Map<AiProfileTargetCli, String>.from(_activeProfileIds)
        ..[profile.cli] = profile.id;
      await _profiles.saveWorkspace(
        profiles: _savedProfiles,
        activeIds: nextActive,
      );
      await _reloadProfiles();
      if (mounted) {
        AckwrapToastHost.show(
          context,
          strings.aiProfileApplied(profile.cli.displayName, profile.name),
          kind: AckwrapToastKind.success,
        );
      }
    } catch (error) {
      if (mounted) _showError(error);
    }
  }

  String _diffContentOrPlaceholder(String filePath, String content) {
    if (content.trim().isNotEmpty) return content.trimRight();
    return filePath.toLowerCase().endsWith('.toml') ? '# —' : '{}';
  }
}

class _AiProfileEditorDialog extends StatefulWidget {
  const _AiProfileEditorDialog({this.existing});

  final AiApiProfile? existing;

  @override
  State<_AiProfileEditorDialog> createState() => _AiProfileEditorDialogState();
}

class _AiProfileEditorDialogState extends State<_AiProfileEditorDialog> {
  late final _name = TextEditingController(text: widget.existing?.name ?? '');
  late final _baseUrl = TextEditingController(
    text: widget.existing?.baseUrl ?? '',
  );
  late final _apiKey = TextEditingController(
    text: widget.existing?.apiKey ?? '',
  );
  late final _model = TextEditingController(
    text: widget.existing?.defaultModel ?? '',
  );
  late final _multiplier = TextEditingController(
    text: (widget.existing?.priceMultiplier ?? 1.0).toString(),
  );
  late AiProfileTargetCli _cli =
      widget.existing?.cli ?? AiProfileTargetCli.claudeCode;
  late AiProfileMode _mode =
      widget.existing?.mode ?? AiProfileMode.apiEndpoint;
  bool _showKey = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _baseUrl.dispose();
    _apiKey.dispose();
    _model.dispose();
    _multiplier.dispose();
    super.dispose();
  }

  void _save() {
    final name = _name.text.trim();
    final mult = double.tryParse(_multiplier.text.trim());
    final isApiMode = _mode == AiProfileMode.apiEndpoint;
    final rawBaseUrl = isApiMode ? _baseUrl.text : '';
    final rawApiKey = isApiMode ? _apiKey.text : '';
    final rawModel = isApiMode ? _model.text : '';

    final baseUrlValid =
        !isApiMode ||
        AiProfileManager.isValidBaseUrl(rawBaseUrl, allowEmpty: true);
    final modelValid = !isApiMode || AiProfileManager.isValidModelName(rawModel);
    final apiKeyValid =
        !isApiMode ||
        (rawApiKey.trim().isNotEmpty &&
            AiProfileManager.isValidApiKey(rawApiKey));

    if (name.isEmpty ||
        AiProfileManager.containsControlChars(name) ||
        mult == null ||
        !mult.isFinite ||
        mult <= 0 ||
        !baseUrlValid ||
        !modelValid ||
        !apiKeyValid) {
      setState(() => _error = strings.aiProfileInvalidInput);
      return;
    }
    final id =
        widget.existing?.id ??
        'profile-${DateTime.now().microsecondsSinceEpoch}';
    Navigator.of(context).pop(
      AiApiProfile(
        id: id,
        name: name,
        cli: _cli,
        mode: _mode,
        baseUrl: isApiMode ? rawBaseUrl.trim() : '',
        apiKey: isApiMode ? rawApiKey.trim() : '',
        defaultModel: isApiMode ? rawModel.trim() : '',
        priceMultiplier: mult,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AckwrapDialog(
      size: AckwrapDialogSize.medium,
      title: Text(
        widget.existing == null ? strings.aiProfileAdd : strings.aiProfileEdit,
      ),
      content: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 12,
          children: [
            if (_error case final err?)
              AckwrapNotice(message: err, isError: true),
            AckwrapField(
              label: strings.aiProfileTargetCli,
              child: Wrap(
                spacing: 8,
                children: [
                  for (final item in AiProfileTargetCli.values)
                    AckwrapActionButton(
                      key: ValueKey('ai-editor-cli-${item.id}'),
                      label: item.displayName,
                      size: AckwrapButtonSize.toolbar,
                      variant: _cli == item
                          ? AckwrapButtonVariant.primary
                          : AckwrapButtonVariant.secondary,
                      onPressed: () => setState(() => _cli = item),
                    ),
                ],
              ),
            ),
            AckwrapField(
              label: strings.aiProfileModeLabel,
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  AckwrapActionButton(
                    key: const ValueKey('ai-editor-mode-endpoint'),
                    label: strings.aiProfileModeEndpoint,
                    size: AckwrapButtonSize.toolbar,
                    variant: _mode == AiProfileMode.apiEndpoint
                        ? AckwrapButtonVariant.primary
                        : AckwrapButtonVariant.secondary,
                    onPressed: () =>
                        setState(() => _mode = AiProfileMode.apiEndpoint),
                  ),
                  AckwrapActionButton(
                    key: const ValueKey('ai-editor-mode-official'),
                    label: strings.aiProfileModeOfficial,
                    size: AckwrapButtonSize.toolbar,
                    variant: _mode == AiProfileMode.officialAccount
                        ? AckwrapButtonVariant.primary
                        : AckwrapButtonVariant.secondary,
                    onPressed: () =>
                        setState(() => _mode = AiProfileMode.officialAccount),
                  ),
                ],
              ),
            ),
            AckwrapField(
              label: strings.aiProfileName,
              child: TextField(
                key: const ValueKey('ai-editor-name'),
                controller: _name,
              ),
            ),
            if (_mode == AiProfileMode.apiEndpoint) ...[
              AckwrapField(
                label: strings.aiProfileBaseUrl,
                child: TextField(
                  key: const ValueKey('ai-editor-base-url'),
                  controller: _baseUrl,
                  autocorrect: false,
                  enableSuggestions: false,
                ),
              ),
              AckwrapField(
                label: strings.aiProfileApiKey,
                child: Row(
                  spacing: 8,
                  children: [
                    Expanded(
                      child: TextField(
                        key: const ValueKey('ai-editor-api-key'),
                        controller: _apiKey,
                        obscureText: !_showKey,
                        autocorrect: false,
                        enableSuggestions: false,
                      ),
                    ),
                    AckwrapIconAction(
                      label: _showKey ? strings.hideToken : strings.showToken,
                      icon: _showKey
                          ? Icons.visibility_off_outlined
                          : Icons.visibility_outlined,
                      size: AckwrapButtonSize.toolbar,
                      onPressed: () => setState(() => _showKey = !_showKey),
                    ),
                  ],
                ),
              ),
              AckwrapField(
                label: strings.aiProfileDefaultModel,
                child: TextField(
                  key: const ValueKey('ai-editor-model'),
                  controller: _model,
                  autocorrect: false,
                ),
              ),
            ],
            AckwrapField(
              label: strings.aiProfileMultiplier,
              child: TextField(
                key: const ValueKey('ai-editor-multiplier'),
                controller: _multiplier,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        AckwrapActionButton(
          label: strings.cancel,
          onPressed: () => Navigator.of(context).pop(),
        ),
        AckwrapActionButton(
          key: const ValueKey('ai-editor-save'),
          label: strings.save,
          variant: AckwrapButtonVariant.primary,
          onPressed: _save,
        ),
      ],
    );
  }
}
