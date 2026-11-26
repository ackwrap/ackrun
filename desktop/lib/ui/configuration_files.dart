part of 'configuration_page.dart';

class _GeneratePanel extends StatelessWidget {
  const _GeneratePanel({
    required this.formKey,
    required this.port,
    required this.busy,
    required this.candidateReady,
    required this.onPortChanged,
    required this.onGenerate,
    required this.onSave,
  });

  final GlobalKey<FormState> formKey;
  final TextEditingController port;
  final bool busy;
  final bool candidateReady;
  final VoidCallback onPortChanged;
  final VoidCallback onGenerate;
  final VoidCallback onSave;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return _ConfigCard(
      icon: Icons.auto_awesome_outlined,
      title: '生成配置',
      description: '先生成并校验，再把结果保存为文件。',
      children: [
        Form(
          key: formKey,
          child: TextFormField(
            controller: port,
            enabled: !busy,
            onChanged: (_) => onPortChanged(),
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(
              border: OutlineInputBorder(),
              labelText: 'Mixed 端口（可选）',
              hintText: '留空沿用服务设置',
            ),
            validator: _validateMixedPort,
          ),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            FilledButton.icon(
              onPressed: busy ? null : onGenerate,
              icon: const Icon(Icons.fact_check_outlined, size: 18),
              label: const Text('生成并校验'),
            ),
            OutlinedButton.icon(
              onPressed: !busy && candidateReady ? onSave : null,
              icon: const Icon(Icons.save_outlined, size: 18),
              label: const Text('保存为 JSON'),
            ),
          ],
        ),
        const SizedBox(height: 12),
        _ConfigHint(
          icon: candidateReady ? Icons.verified_outlined : Icons.edit_document,
          message: candidateReady ? '候选已校验，可保存' : '等待校验通过的候选配置',
          highlight: candidateReady,
        ),
        const SizedBox(height: 8),
        Text(
          '保存会选用新文件，但不重载。候选由服务共享，请勿同时在网页生成配置。',
          style: theme.textTheme.bodySmall?.copyWith(
            color: colors.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

String? _validateMixedPort(String? input) {
  final value = input?.trim() ?? '';
  if (value.isEmpty) return null;
  if (!RegExp(r'^[0-9]{1,5}$').hasMatch(value)) {
    return '请输入 1–65535 之间的端口。';
  }
  final port = int.parse(value);
  return port < 1 || port > 65535 ? '请输入 1–65535 之间的端口。' : null;
}

class _FilesPanel extends StatelessWidget {
  const _FilesPanel({
    required this.files,
    required this.enabled,
    required this.onSelect,
    required this.onBackup,
  });

  final _ConfigRead<List<DesktopConfigFile>>? files;
  final bool enabled;
  final ValueChanged<DesktopConfigFile> onSelect;
  final VoidCallback? onBackup;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final entries = files?.value;
    return _ConfigCard(
      icon: Icons.folder_open_rounded,
      title: '配置文件',
      description: '本机服务的配置目录 · 修改时间以本地时区显示',
      children: [
        if (files == null)
          const _ConfigHint(icon: Icons.sync, message: '正在读取配置文件…')
        else if (files?.error case final error?)
          _ConfigHint(icon: Icons.error_outline, message: error, isError: true)
        else if (entries == null || entries.isEmpty)
          const _ConfigHint(
            icon: Icons.folder_off_outlined,
            message: '还没有可选用的文件。可先生成并保存一份 JSON 配置。',
          )
        else
          for (final (index, file) in entries.indexed) ...[
            if (index != 0) const SizedBox(height: 6),
            _ConfigFileRow(
              file: file,
              onSelect: enabled && !file.active ? () => onSelect(file) : null,
            ),
          ],
        const SizedBox(height: 12),
        Wrap(
          spacing: 10,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            OutlinedButton.icon(
              onPressed: enabled ? onBackup : null,
              icon: const Icon(Icons.backup_outlined, size: 18),
              label: const Text('备份所选配置'),
            ),
            Text(
              '备份由服务保存，同一天可复用已有备份。',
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
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final action = file.active
        ? const _ConfigHint(
            icon: Icons.check_circle_outline,
            message: '已选用',
            highlight: true,
            compact: true,
          )
        : OutlinedButton(
            key: ValueKey('config-select:${file.name}'),
            onPressed: onSelect,
            child: Text('选用此文件', semanticsLabel: '选用 ${file.name}'),
          );
    return DecoratedBox(
      decoration: BoxDecoration(
        color: file.active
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
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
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
                const SizedBox(width: 10),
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
                      const SizedBox(height: 3),
                      Wrap(
                        spacing: 10,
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
                      if (!inline) ...[const SizedBox(height: 6), action],
                    ],
                  ),
                ),
                if (inline) ...[const SizedBox(width: 12), action],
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
  if (timestamp == null) return '修改时间未知';
  final date = timestamp.toLocal();
  String pad(int value) => value.toString().padLeft(2, '0');
  return '${date.year}-${pad(date.month)}-${pad(date.day)} '
      '${pad(date.hour)}:${pad(date.minute)}';
}

class _SaveConfigurationDialog extends StatefulWidget {
  const _SaveConfigurationDialog({
    required this.initialName,
    required this.existingNames,
  });

  final String initialName;
  final Set<String> existingNames;

  @override
  State<_SaveConfigurationDialog> createState() =>
      _SaveConfigurationDialogState();
}

class _SaveConfigurationDialogState extends State<_SaveConfigurationDialog> {
  final _form = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.initialName);
  bool _submitted = false;

  bool get _duplicate => widget.existingNames.contains(
    _normalizedConfigName(_name.text).toLowerCase(),
  );

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _submit() {
    if (_submitted || _form.currentState?.validate() != true) return;
    _submitted = true;
    Navigator.of(context).pop(_normalizedConfigName(_name.text));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      scrollable: true,
      title: const Text('保存生成配置'),
      content: SizedBox(
        width: 390,
        child: Form(
          key: _form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text('文件将保存在本机服务的配置目录，并设为当前选用。此操作不会重载核心。'),
              const SizedBox(height: 16),
              TextFormField(
                key: const ValueKey('config-save-filename'),
                controller: _name,
                autofocus: true,
                autocorrect: false,
                enableSuggestions: false,
                onChanged: (_) => setState(() {}),
                autovalidateMode: AutovalidateMode.onUserInteraction,
                decoration: const InputDecoration(
                  labelText: 'JSON 文件名',
                  hintText: '例如 desktop.json',
                  border: OutlineInputBorder(),
                ),
                validator: _validateConfigName,
              ),
              const SizedBox(height: 12),
              if (_duplicate)
                const _ConfigHint(
                  icon: Icons.warning_amber_rounded,
                  message: '同名文件已存在。确认后将覆盖原文件。',
                  isError: true,
                )
              else
                Text(
                  '保存会覆盖同名文件，请避免与其他客户端同时保存。',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          style: _duplicate ? _overwriteStyle(theme.colorScheme) : null,
          onPressed: _submit,
          child: Text(_duplicate ? '覆盖并选用' : '保存并选用'),
        ),
      ],
    );
  }
}

class _ConfirmConfigOverwrite extends StatelessWidget {
  const _ConfirmConfigOverwrite({required this.name});

  final String name;

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: const Text('覆盖同名文件？'),
    content: Text('服务中已有 $name。继续会覆盖原文件并选用新配置，不会重载核心。'),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(false),
        child: const Text('取消'),
      ),
      FilledButton(
        style: _overwriteStyle(Theme.of(context).colorScheme),
        onPressed: () => Navigator.of(context).pop(true),
        child: const Text('覆盖并选用'),
      ),
    ],
  );
}

ButtonStyle _overwriteStyle(ColorScheme colors) => FilledButton.styleFrom(
  backgroundColor: colors.error,
  foregroundColor: colors.onError,
);

String _normalizedConfigName(String input) {
  final name = input.trim();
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
    return '请输入 .json 文件名（不含路径，最多 128 个字符）。';
  }
  final stem = name.substring(0, name.length - 5);
  if (stem.isEmpty || stem.endsWith('.') || stem.endsWith(' ')) {
    return '请输入有效的 .json 文件名。';
  }
  final lower = name.toLowerCase();
  if (_reservedName.hasMatch(stem.split('.').first.trimRight()) ||
      lower.endsWith('.bak.json') ||
      lower.startsWith('config.backup.')) {
    return '不能使用系统保留名或备份文件名。';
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
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final (fill, foreground) = switch ((isError, highlight)) {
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
          horizontal: 10,
          vertical: compact ? 5 : 8,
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
