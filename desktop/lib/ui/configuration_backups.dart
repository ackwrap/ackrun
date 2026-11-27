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
          _error = _safeError(error, strings.canNotReadBackupTryAgain);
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
        _error = strings.latestBackupHasChangedAndNo;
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
        title: Text(
          confirmation == null
              ? strings.configureBackup
              : strings.getBackUpToDate,
        ),
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          spacing: 12,
          children: [
            if (confirmation != null) ...[
              Text(strings.backup(confirmation.fileName.toString())),
              Text(strings.targetFile(confirmation.configName.toString())),
              Text(strings.thisOperationWillOverwriteOrRecreate),
            ] else if (_loading)
              _ConfigHint(
                icon: Icons.sync,
                message: strings.readingConfigurationBackup,
              )
            else if (backups?.isEmpty == true)
              _ConfigHint(
                icon: Icons.history_rounded,
                message: strings.noConfigBackups,
              )
            else if (backups != null) ...[
              Text(strings.onlyLatestBackupOfServiceEnd),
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
                        '${index == 0 ? strings.latest : ''}'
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
            label: confirmation != null && !_uncertain
                ? strings.returnList
                : strings.close,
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
              label: strings.refreshBackup,
              icon: Icons.refresh_rounded,
              onPressed: _loading ? null : _load,
            ),
            AckwrapActionButton(
              key: const ValueKey('config-restore-latest'),
              label: strings.restoreLatestBackup,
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
              label: _restoring
                  ? strings.recoveringAndChecking
                  : strings.confirmRecovery,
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
