part of 'configuration_page.dart';

class _FilesPanel extends StatelessWidget {
  const _FilesPanel({
    required this.files,
    required this.enabled,
    required this.onSelect,
    required this.onBackup,
    required this.onViewBackups,
  });

  final _ConfigRead<List<DesktopConfigFile>>? files;
  final bool enabled;
  final ValueChanged<DesktopConfigFile> onSelect;
  final VoidCallback? onBackup;
  final VoidCallback onViewBackups;

  @override
  Widget build(BuildContext context) {
    final mobile = SystemVpnScope.maybeOf(context) != null;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final entries = files?.value;
    return _ConfigCard(
      icon: Icons.folder_open_rounded,
      title: strings.configFile,
      description: strings.configurationDirectoryForThisServerChanges,
      children: [
        if (files == null)
          _ConfigHint(icon: Icons.sync, message: strings.readingProfile)
        else if (files?.error case final error?)
          _ConfigHint(icon: Icons.error_outline, message: error, isError: true)
        else if (entries == null || entries.isEmpty)
          _ConfigHint(
            icon: Icons.folder_off_outlined,
            message: strings.thereNoOptionalFileAvailableMr,
          )
        else
          for (final (index, file) in entries.indexed) ...[
            if (index != 0) SizedBox(height: mobile ? 5 : 6),
            _ConfigFileRow(
              file: file,
              onSelect: enabled && !file.active ? () => onSelect(file) : null,
            ),
          ],
        SizedBox(height: mobile ? 10 : 12),
        Wrap(
          spacing: mobile ? 8 : 10,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            OutlinedButton.icon(
              onPressed: enabled ? onBackup : null,
              icon: const Icon(Icons.backup_outlined, size: 18),
              label: Text(strings.backupSelectedConfiguration),
            ),
            AckwrapActionButton(
              key: const ValueKey('config-view-backups'),
              icon: Icons.history_rounded,
              label: strings.viewBackup,
              onPressed: enabled ? onViewBackups : null,
            ),
            Text(
              strings.backupSavedByServiceAndCan,
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _ConfigFileRow extends StatelessWidget {
  const _ConfigFileRow({required this.file, required this.onSelect});

  final DesktopConfigFile file;
  final VoidCallback? onSelect;

  @override
  Widget build(BuildContext context) {
    final mobile = SystemVpnScope.maybeOf(context) != null;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final t = AckwrapTokens.of(context);
    final action = file.active
        ? _ConfigHint(
            icon: Icons.check_circle_outline,
            message: strings.selected,
            highlight: true,
            compact: true,
          )
        : OutlinedButton(
            key: ValueKey('config-select:${file.name}'),
            onPressed: onSelect,
            child: Text(
              strings.selectThisFile,
              semanticsLabel: strings.selection(file.name.toString()),
            ),
          );
    return DecoratedBox(
      decoration: BoxDecoration(
        color: t.glass
            ? (file.active ? t.accentWash : t.panelInset(context))
            : file.active
            ? Color.lerp(colors.surface, colors.secondaryContainer, .45)
            : colors.surfaceContainer,
        border: Border.all(
          color: file.active
              ? colors.secondaryContainer
              : colors.outlineVariant,
        ),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: mobile ? 10 : 12,
          vertical: mobile ? 6 : 8,
        ),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final inline = constraints.maxWidth >= 400;
            return Row(
              crossAxisAlignment: inline
                  ? CrossAxisAlignment.center
                  : CrossAxisAlignment.start,
              children: [
                _ConfigGlyph(
                  Icons.description_outlined,
                  highlight: file.active,
                ),
                SizedBox(width: mobile ? 8 : 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Tooltip(
                        message: file.name,
                        child: Text(
                          file.name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      SizedBox(height: mobile ? 2 : 3),
                      Wrap(
                        spacing: mobile ? 8 : 10,
                        runSpacing: 2,
                        children: [
                          Text(
                            _formatFileSize(file.sizeBytes),
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                          Text(
                            _formatModifiedAt(file.updatedAt),
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                      if (!inline) ...[
                        SizedBox(height: mobile ? 5 : 6),
                        action,
                      ],
                    ],
                  ),
                ),
                if (inline) ...[SizedBox(width: mobile ? 10 : 12), action],
              ],
            );
          },
        ),
      ),
    );
  }
}

String _formatFileSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KiB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MiB';
}

String _formatModifiedAt(DateTime? timestamp) {
  if (timestamp == null) return strings.changedAtUnknownTime;
  final date = timestamp.toLocal();
  String pad(int value) => value.toString().padLeft(2, '0');
  return '${date.year}-${pad(date.month)}-${pad(date.day)} '
      '${pad(date.hour)}:${pad(date.minute)}';
}

class _SaveConfigurationDialog extends StatefulWidget {
  const _SaveConfigurationDialog({
    required this.initialName,
    required this.existingNames,
    required this.onSave,
  });

  final String initialName;
  final Set<String> existingNames;
  final Future<void> Function(String name, {required bool overwrite}) onSave;

  @override
  State<_SaveConfigurationDialog> createState() =>
      _SaveConfigurationDialogState();
}

class _SaveConfigurationDialogState extends State<_SaveConfigurationDialog> {
  final _form = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.initialName);
  late final _knownNames = widget.existingNames.toSet();
  bool _saving = false;
  bool _needsGeneration = false;
  String? _error;

  bool get _duplicate =>
      _knownNames.contains(_normalizedConfigName(_name.text).toLowerCase());

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_saving || _needsGeneration || _form.currentState?.validate() != true) {
      return;
    }
    final name = _normalizedConfigName(_name.text);
    final overwrite = _duplicate;
    // Keep keyboard focus in the dialog's route, including on write failure.
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.onSave(name, overwrite: overwrite);
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.of(context).pop(name);
      }
    } on _ConfigNameTaken {
      if (!mounted) return;
      setState(() => _knownNames.add(name.toLowerCase()));
    } on _ConfigSaveFailure catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.message;
        _needsGeneration = error.needsGeneration;
      });
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_saving,
      child: AckwrapDialog(
        panelKey: const ValueKey('config-save-panel'),
        closable: !_saving,
        focusClose: true,
        reserveScrollbarSpace: true,
        size: AckwrapDialogSize.small,
        title: Text(strings.saveAsActiveConfiguration),
        content: Form(
          key: _form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 12,
            children: [
              AckwrapField(
                label: strings.configureFileName,
                child: TextFormField(
                  key: const ValueKey('config-save-filename'),
                  controller: _name,
                  enabled: !_saving && !_needsGeneration,
                  autocorrect: false,
                  enableSuggestions: false,
                  onChanged: (_) => setState(() => _error = null),
                  onFieldSubmitted: (_) {
                    if (!_duplicate) unawaited(_submit());
                  },
                  autovalidateMode: AutovalidateMode.onUserInteraction,
                  decoration: InputDecoration(
                    hintText: strings.forExampleHomeJson,
                    errorMaxLines: 2,
                  ),
                  validator: _validateConfigName,
                ),
              ),
              Text(
                strings.automaticallyAddsJsonIfExtensionNot,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  height: 5 / 3,
                  letterSpacing: 0,
                  color: AckwrapTokens.of(context).tertiary,
                ),
              ),
              if (_duplicate && !_needsGeneration)
                _ConfigHint(
                  icon: Icons.warning_amber_rounded,
                  message: strings.fileWithSameNameAlreadyExists,
                  isError: true,
                ),
              if (_error case final error?)
                AckwrapNotice(message: error, isError: true),
            ],
          ),
        ),
        actions: [
          AckwrapActionButton(
            label: _needsGeneration ? strings.close : strings.cancel,
            onPressed: _saving ? null : () => Navigator.of(context).pop(),
          ),
          AckwrapActionButton(
            key: const ValueKey('config-save-submit'),
            label: _saving
                ? strings.saving
                : (_duplicate ? strings.overwriteAndSelect : strings.save),
            variant: _duplicate
                ? AckwrapButtonVariant.danger
                : AckwrapButtonVariant.primary,
            onPressed: _saving || _needsGeneration ? null : _submit,
          ),
        ],
      ),
    );
  }
}

class _ConfigNameTaken implements Exception {
  const _ConfigNameTaken();
}

class _ConfigSaveFailure implements Exception {
  const _ConfigSaveFailure(this.message, {this.needsGeneration = false});

  final String message;
  final bool needsGeneration;
}

String _normalizedConfigName(String input) {
  final name = input.trim();
  if (name.isNotEmpty && !name.contains('.')) return '$name.json';
  if (!name.toLowerCase().endsWith('.json')) return name;
  return '${name.substring(0, name.length - 5)}.json';
}

final _forbiddenNameCharacters = RegExp(
  r'[<>:"/\\|?*\u0000-\u001f\u007f-\u009f]',
);
final _reservedName = RegExp(
  r'^(?:CON|PRN|AUX|NUL|CONIN\$|CONOUT\$|(?:COM|LPT)[1-9¹²³])$',
  caseSensitive: false,
);

String? _validateConfigName(String? input) {
  final name = _normalizedConfigName(input ?? '');
  if (!name.endsWith('.json') ||
      name.runes.length > 128 ||
      _forbiddenNameCharacters.hasMatch(name)) {
    return strings.enterJsonFilenameNotIncludingPath;
  }
  final stem = name.substring(0, name.length - 5);
  if (stem.isEmpty || stem.endsWith('.') || stem.endsWith(' ')) {
    return strings.enterValidJsonFilename;
  }
  final lower = name.toLowerCase();
  if (_reservedName.hasMatch(stem.split('.').first.trimRight()) ||
      lower.endsWith('.bak.json') ||
      lower.startsWith('config.backup.')) {
    return strings.reservedOrBackupFilename;
  }
  return null;
}

class _ConfigHint extends StatelessWidget {
  const _ConfigHint({
    required this.icon,
    required this.message,
    this.highlight = false,
    this.isError = false,
    this.compact = false,
  });

  final IconData icon;
  final String message;
  final bool highlight;
  final bool isError;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final mobile = SystemVpnScope.maybeOf(context) != null;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final t = AckwrapTokens.of(context);
    final (fill, foreground) = switch ((isError, highlight)) {
      (true, _) when t.glass => (t.errorWash, t.error),
      (_, true) when t.glass => (t.accentWash, t.accent),
      _ when t.glass => (t.panelInset(context), t.secondary),
      (true, _) => (colors.errorContainer, colors.onErrorContainer),
      (_, true) => (colors.secondaryContainer, colors.onSecondaryContainer),
      _ => (colors.surfaceContainerHigh, colors.onSurfaceVariant),
    };
    return DecoratedBox(
      decoration: BoxDecoration(
        color: fill,
        borderRadius: BorderRadius.circular(compact ? 20 : 10),
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: mobile ? 8 : 10,
          vertical: compact ? (mobile ? 4 : 5) : (mobile ? 6 : 8),
        ),
        child: Row(
          mainAxisSize: compact ? MainAxisSize.min : MainAxisSize.max,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, size: 16, color: foreground),
            const SizedBox(width: 7),
            Flexible(
              child: Text(
                message,
                style: theme.textTheme.bodySmall?.copyWith(color: foreground),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
