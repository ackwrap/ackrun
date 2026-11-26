part of 'configuration_page.dart';

class _ConfigRestoreFailure implements Exception {
  const _ConfigRestoreFailure(this.message, {this.attempted = false});

  final String message;
  final bool attempted;
}

class _ConfigBackupChanged implements Exception {
  const _ConfigBackupChanged(this.backups);

  final List<DesktopConfigBackup> backups;
}

class _ConfigBackupsDialog extends StatefulWidget {
  const _ConfigBackupsDialog({required this.load, required this.restore});

  final Future<List<DesktopConfigBackup>> Function() load;
  final Future<void> Function(DesktopConfigBackup) restore;

  @override
  State<_ConfigBackupsDialog> createState() => _ConfigBackupsDialogState();
}

class _ConfigBackupsDialogState extends State<_ConfigBackupsDialog> {
  List<DesktopConfigBackup>? _backups;
  String? _error;
  bool _loading = false;
  bool _confirming = false;
  bool _restoring = false;
  bool _uncertain = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    if (_loading || _restoring) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final backups = await widget.load();
      if (mounted) setState(() => _backups = backups);
    } catch (error) {
      if (mounted) {
        setState(() {
          _backups = null;
          _error = _safeError(error, '无法读取备份，请重试。');
        });
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _restore(DesktopConfigBackup backup) async {
    if (_restoring || !_confirming || _uncertain) return;
    setState(() {
      _restoring = true;
      _error = null;
    });
    try {
      await widget.restore(backup);
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.pop(context, backup);
      }
    } on _ConfigBackupChanged catch (change) {
      if (!mounted) return;
      setState(() {
        _backups = change.backups;
        _confirming = false;
        _error = '最新备份已变化，未执行恢复。请重新核对。';
      });
    } on _ConfigRestoreFailure catch (failure) {
      if (!mounted) return;
      setState(() {
        _uncertain = failure.attempted;
        _error = failure.message;
      });
    } finally {
      if (mounted) setState(() => _restoring = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final backups = _backups;
    final latest = backups?.firstOrNull;
    final confirmation = _confirming ? latest : null;
    final error = _error;
    return PopScope(
      canPop: !_restoring,
      child: AckwrapDialog(
        panelKey: const ValueKey('config-backups-panel'),
        size: AckwrapDialogSize.large,
        closable: !_restoring,
        focusClose: true,
        title: Text(confirmation == null ? '配置备份' : '恢复最新备份？'),
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          spacing: 12,
          children: [
            if (confirmation != null) ...[
              Text('备份：${confirmation.fileName}'),
              Text('目标文件：${confirmation.configName}'),
              const Text('该操作会用备份覆盖或重新创建目标文件，并将它设为当前选用配置，不会重载或启动核心。'),
            ] else if (_loading)
              const _ConfigHint(icon: Icons.sync, message: '正在读取配置备份…')
            else if (backups?.isEmpty == true)
              const _ConfigHint(icon: Icons.history_rounded, message: '暂无配置备份。')
            else if (backups != null) ...[
              const Text('恢复时只能使用服务端最新的一份备份。列表不显示配置内容。'),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 320),
                child: ListView.separated(
                  shrinkWrap: true,
                  primary: false,
                  itemCount: backups.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (context, index) {
                    final backup = backups[index];
                    return ListTile(
                      dense: true,
                      contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                      title: Text(backup.fileName),
                      subtitle: Text(
                        '${index == 0 ? '最新 · ' : ''}'
                        '${_formatModifiedAt(backup.createdAt)} · '
                        '${_formatFileSize(backup.sizeBytes)}',
                      ),
                    );
                  },
                ),
              ),
            ],
            if (error != null) AckwrapNotice(message: error, isError: true),
          ],
        ),
        actions: [
          AckwrapActionButton(
            label: confirmation != null && !_uncertain ? '返回列表' : '关闭',
            onPressed: _restoring
                ? null
                : confirmation != null && !_uncertain
                ? () => setState(() {
                    _confirming = false;
                    _error = null;
                  })
                : () => Navigator.pop(context),
          ),
          if (confirmation == null) ...[
            AckwrapActionButton(
              label: '刷新备份',
              icon: Icons.refresh_rounded,
              onPressed: _loading ? null : _load,
            ),
            AckwrapActionButton(
              key: const ValueKey('config-restore-latest'),
              label: '恢复最新备份',
              onPressed: _loading || latest == null
                  ? null
                  : () => setState(() {
                      _confirming = true;
                      _error = null;
                    }),
            ),
          ] else
            AckwrapActionButton(
              key: const ValueKey('config-restore-confirm'),
              label: _restoring ? '正在恢复并核对…' : '确认恢复',
              variant: AckwrapButtonVariant.danger,
              onPressed: _restoring || _uncertain
                  ? null
                  : () => _restore(confirmation),
            ),
        ],
      ),
    );
  }
}
