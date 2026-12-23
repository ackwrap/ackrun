import 'dart:async';
import 'dart:convert';

import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../ackwrap_api.dart'
    show
        ApiException,
        ConfigValidationException,
        configGenerationErrorMessage,
        isConfigCidr;
import '../management_api.dart';
import 'source_widgets.dart' show SourceDialogScope;
import 'workspace_page_insets.dart';
import '../l10n/desktop_language.dart';

part 'configuration_backups.dart';
part 'configuration_files.dart';
part 'configuration_generation.dart';
part 'configuration_modes.dart';
part 'configuration_preview.dart';

class ConfigurationPage extends StatefulWidget {
  const ConfigurationPage({
    super.key,
    required this.api,
    required this.coreStopped,
    required this.canReload,
    required this.onReload,
    required this.onChanged,
    this.modeChangeBlockReason,
    this.onModeConflict,
    this.refreshRevision = 0,
  });

  final DesktopConfigApi api;
  final bool coreStopped;
  final bool canReload;
  final String? modeChangeBlockReason;
  final VoidCallback? onModeConflict;
  final VoidCallback onReload;
  final VoidCallback onChanged;
  final int refreshRevision;

  @override
  State<ConfigurationPage> createState() => _ConfigurationPageState();
}

typedef _ConfigRead<T> = ({T? value, String? error});

class _ConfigurationPageState extends State<ConfigurationPage> {
  final _generationForm = GlobalKey<FormState>();
  final _scroll = ScrollController();
  final _dialogs = SourceDialogScope();
  final _port = TextEditingController();
  final _tun4 = TextEditingController();
  final _tun6 = TextEditingController();
  String? _outbound;
  String? _logLevel;
  _ConfigRead<List<DesktopConfigFile>>? _files;
  _ConfigRead<ConfigGenerationDefaults>? _generationDefaults;
  _ConfigRead<String>? _proxyMode;
  _ConfigRead<String>? _inboundMode;
  bool _reading = false;
  bool _refreshRequested = false;
  String? _pending;
  bool _awaitingInput = false;
  bool _showLocalTools = false;
  bool _generating = false;
  ConfigGenerationPreview? _preview;
  ConfigGenerationDefaults? _lastDefaults;
  ({String message, bool invalid})? _generationFailure;
  String _lastSaveName = '';

  bool get _busy => _reading || _pending != null;
  bool get _canChangeMode =>
      widget.coreStopped && widget.modeChangeBlockReason == null;

  DesktopConfigFile? get _selectedFile =>
      _files?.value?.where((file) => file.active).firstOrNull;

  @override
  void initState() {
    super.initState();
    _requestRefresh();
  }

  @override
  void didUpdateWidget(ConfigurationPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.refreshRevision != widget.refreshRevision) _requestRefresh();
  }

  @override
  void dispose() {
    _dialogs.dispose();
    _scroll.dispose();
    _port.dispose();
    _tun4.dispose();
    _tun6.dispose();
    super.dispose();
  }

  void _requestRefresh() {
    if (_busy) {
      _refreshRequested = true;
      return;
    }
    _refreshRequested = false;
    setState(() => _reading = true);
    unawaited(_finishRefresh());
  }

  Future<void> _finishRefresh() async {
    await _readSnapshot();
    if (!mounted) return;
    setState(() => _reading = false);
    if (_refreshRequested) _requestRefresh();
  }

  Future<void> _readSnapshot() async {
    final api = widget.api;
    final (files, proxy, inbound, defaults) = await (
      _read(api.listConfigFiles, strings.failedToReadProfileRefreshIt),
      _read(api.getProxyMode, strings.readReplacementModeFailedRefreshRetry),
      _read(api.getInboundMode, strings.readingStationAccessModeFailedRefresh),
      _read(
        api.getGenerationDefaults,
        strings.readConfigGenerationOptionsFailed,
      ),
    ).wait;
    if (!mounted || !identical(api, widget.api)) return;
    if (defaults.value case final current?) {
      final previous = _lastDefaults;
      void fill(TextEditingController controller, Object? old, Object? next) {
        final value = next?.toString() ?? '';
        if ((previous == null || controller.text == (old?.toString() ?? '')) &&
            controller.text != value) {
          controller.text = value;
        }
      }

      fill(_port, previous?.mixedPort, current.mixedPort);
      fill(_tun4, previous?.tunIpv4, current.tunIpv4);
      fill(_tun6, previous?.tunIpv6, current.tunIpv6);
      _lastDefaults = current;
    }
    setState(() {
      _files = files;
      _proxyMode = proxy;
      _inboundMode = inbound;
      _generationDefaults = defaults;
    });
  }

  Future<_ConfigRead<T>> _read<T>(
    Future<T> Function() read,
    String fallback,
  ) async {
    try {
      return (value: await read(), error: null);
    } catch (error) {
      return (value: null, error: _safeError(error, fallback));
    }
  }

  Future<void> _perform({
    required String pending,
    required String failure,
    required Future<String?> Function(DesktopConfigApi) action,
    String? conflict,
    bool readBack = false,
    VoidCallback? onConflict,
    String Function(Object error, String fallback)? onFailure,
  }) async {
    if (_busy) return;
    setState(() => _pending = pending);
    var shouldRead = readBack;
    var changed = false;
    try {
      final message = await action(widget.api);
      if (!mounted) return;
      if (message == null) {
        shouldRead = false;
      } else {
        changed = readBack;
        AckwrapToastHost.show(context, message, kind: AckwrapToastKind.success);
      }
    } catch (error) {
      if (mounted) {
        if (onConflict != null &&
            error is ApiException &&
            error.statusCode == 409) {
          onConflict();
        } else {
          final fallback = _safeError(error, failure, conflict: conflict);
          final message = onFailure?.call(error, fallback) ?? fallback;
          AckwrapToastHost.show(context, message, kind: AckwrapToastKind.error);
        }
      }
    } finally {
      if (mounted && shouldRead) await _readSnapshot();
      if (mounted) {
        setState(() => _pending = null);
        if (changed) widget.onChanged();
        if (_refreshRequested) _requestRefresh();
      }
    }
  }

  Future<void> _select(DesktopConfigFile file) => _perform(
    pending: strings.verifyingAndSelectingConfiguration,
    failure: strings.cannotSelectConfigurationFileMayHave,
    readBack: true,
    action: (api) async {
      if (_files?.value?.any(
            (item) => item.name == file.name && !item.active,
          ) !=
          true) {
        return null;
      }
      await api.selectConfig(file.name);
      return strings.selectedNotReloadedCore(file.name.toString());
    },
  );

  Future<void> _backup() => _perform(
    pending: strings.backingUpSelectedConfiguration,
    failure: strings.cannotBackUpSelectedConfigurationConfirm,
    action: (api) async {
      if (_selectedFile == null) return null;
      await api.backupConfig();
      return strings.selectedConfigurationBackedUpTodayAnd;
    },
  );

  Future<void> _openBackups() async {
    if (_busy || _dialogs.isOpen) return;
    final api = widget.api;
    final restored = await _prompt<DesktopConfigBackup>(
      (_) => _ConfigBackupsDialog(
        load: api.listConfigBackups,
        restore: (backup) => _restoreBackup(api, backup),
      ),
    );
    if (!mounted || !identical(api, widget.api) || restored == null) return;
    AckwrapToastHost.show(
      context,
      strings.hasBeenRestoredAndSelectedWithout(restored.configName.toString()),
      kind: AckwrapToastKind.success,
    );
    widget.onChanged();
  }

  Future<void> _restoreBackup(
    DesktopConfigApi api,
    DesktopConfigBackup expected,
  ) async {
    bool current() => mounted && identical(api, widget.api);
    final changed = _ConfigRestoreFailure(
      strings.connectionOrConfigurationStatusHasChanged,
    );
    if (!current() || _busy) throw changed;
    setState(() => _pending = strings.recoveringAndValidatingConfiguration);
    try {
      final snapshot = await _read(
        api.listConfigBackups,
        strings.verifyLatestBackupFailed,
      );
      if (!current()) throw changed;
      final backups = snapshot.value;
      if (backups == null) throw _ConfigRestoreFailure(snapshot.error!);
      if (backups.firstOrNull != expected) throw _ConfigBackupChanged(backups);

      // The server chooses the latest backup. Never send another restore when
      // the acknowledgement or readback is ambiguous.
      _invalidateCandidate();
      var accepted = false;
      try {
        await api.restoreLatestConfigBackup();
        accepted = true;
      } catch (_) {
        // The file may have changed before an error or connection failure.
      }
      if (!current()) throw changed;
      final files = await _read(
        api.listConfigFiles,
        strings.readSelectedConfigFailed,
      );
      if (!current()) throw changed;
      setState(() => _files = files);
      final active = files.value?.where((file) => file.active).toList();
      if (!accepted ||
          active == null ||
          active.length != 1 ||
          active.single.name != expected.configName) {
        throw _ConfigRestoreFailure(
          strings.couldNotConfirmRecoveryResultClose,
          attempted: true,
        );
      }
    } finally {
      if (current()) {
        setState(() => _pending = null);
        if (_refreshRequested) _requestRefresh();
      }
    }
  }

  void _reload() {
    if (!_busy && widget.canReload) widget.onReload();
  }

  void _invalidateCandidate() {
    if (_preview == null && _generationFailure == null) return;
    setState(() {
      _preview = null;
      _generationFailure = null;
    });
  }

  Future<T?> _prompt<T>(WidgetBuilder builder) async {
    setState(() => _awaitingInput = true);
    try {
      return await _dialogs.show<T>(context, builder, dismissible: true);
    } finally {
      if (mounted) setState(() => _awaitingInput = false);
    }
  }

  Future<void> _generate() async {
    final defaults = _generationDefaults?.value;
    if (_busy || defaults == null || _dialogs.isOpen) return;
    final invalid = _generationForm.currentState?.validateGranularly();
    if (invalid == null || invalid.isNotEmpty) {
      if (invalid != null) {
        unawaited(
          Scrollable.ensureVisible(
            invalid.first.context,
            alignment: .25,
            duration: const Duration(milliseconds: 160),
          ),
        );
      }
      return;
    }
    String? optional(TextEditingController controller) {
      final value = controller.text.trim();
      return value.isEmpty ? null : value;
    }

    _invalidateCandidate();
    setState(() => _generating = true);
    await _perform(
      pending: strings.generatingAndValidatingConfiguration,
      failure: strings.couldNotGenerateAndVerifyCheck,
      onFailure: (error, fallback) {
        final message = configGenerationErrorMessage(error) ?? fallback;
        setState(() {
          _generationFailure = (
            message: message,
            invalid: error is ConfigValidationException,
          );
        });
        return message;
      },
      action: (api) async {
        final preview = await api.generateConfiguration(
          mixedPort: int.tryParse(_port.text.trim()),
          outbound: _outbound ?? defaults.outbound,
          logLevel: _logLevel ?? defaults.logLevel,
          tunIpv4: optional(_tun4),
          tunIpv6: optional(_tun6),
        );
        if (!mounted || !identical(api, widget.api)) return null;
        setState(() => _preview = preview);
        return strings.completeConfigurationWasGeneratedAndVerified;
      },
    );
    if (mounted) setState(() => _generating = false);
  }

  Future<void> _save() async {
    if (_busy || _preview == null || _dialogs.isOpen) return;
    final name = await _dialogs.show<String>(
      context,
      (_) => _SaveConfigurationDialog(
        initialName: _lastSaveName.isNotEmpty
            ? _lastSaveName
            : _selectedFile?.name ?? 'config.json',
        existingNames: {
          for (final file in _files?.value ?? const <DesktopConfigFile>[])
            file.name.toLowerCase(),
        },
        onSave: _commitCandidate,
      ),
      dismissible: true,
    );
    if (!mounted || name == null) return;
    AckwrapToastHost.show(
      context,
      strings.savedAndSelectedNotReloadedCore(name.toString()),
      kind: AckwrapToastKind.success,
    );
    widget.onChanged();
  }

  Future<void> _commitCandidate(String name, {required bool overwrite}) async {
    final candidate = _preview;
    if (!mounted || _busy || candidate == null) {
      throw _ConfigSaveFailure(
        strings.canNotOpenMessage,
        needsGeneration: true,
      );
    }
    final api = widget.api;
    setState(() => _pending = strings.savingGeneratedConfiguration);
    try {
      // The backend cannot create a file conditionally. Check again after
      // filename entry even when the name was absent when the dialog opened.
      final files = await _read(
        api.listConfigFiles,
        strings.couldNotConfirmWhetherDocumentRenameed,
      );
      if (!mounted ||
          !identical(api, widget.api) ||
          !identical(candidate, _preview)) {
        throw _ConfigSaveFailure(
          strings.connectionsOrCandidateConfigurationsHaveBeen,
          needsGeneration: true,
        );
      }
      setState(() => _files = files);
      final current = files.value;
      if (current == null) throw _ConfigSaveFailure(files.error!);
      if (!overwrite &&
          current.any(
            (file) => file.name.toLowerCase() == name.toLowerCase(),
          )) {
        throw const _ConfigNameTaken();
      }
      _lastSaveName = name;
      // An interrupted apply may have consumed the shared candidate.
      _invalidateCandidate();
      try {
        await api.saveGeneratedConfig(name);
      } catch (error) {
        throw _ConfigSaveFailure(
          _safeError(error, strings.noSavedResultsConfirmedCheckFile),
          needsGeneration: true,
        );
      } finally {
        if (mounted && identical(api, widget.api)) await _readSnapshot();
      }
    } finally {
      if (mounted && identical(api, widget.api)) {
        setState(() => _pending = null);
        if (_refreshRequested) _requestRefresh();
      }
    }
  }

  void _showFinalPreview(ConfigGenerationPreview preview) {
    if (_dialogs.isOpen) return;
    unawaited(
      _dialogs.show<void>(
        context,
        (_) =>
            _FinalConfigPreviewDialog(preview: preview, onCopy: _copyPreview),
        dismissible: true,
      ),
    );
  }

  Future<void> _copyPreview(String text) async {
    try {
      await Clipboard.setData(ClipboardData(text: text));
      if (mounted) {
        AckwrapToastHost.show(
          context,
          strings.configurationPreviewHasBeenCopied,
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

  Future<void> _changeMode(_ModeKind kind, String mode) async {
    if (_busy || !_canChangeMode || !kind.options.containsKey(mode)) return;
    final current = kind == _ModeKind.proxy
        ? _proxyMode?.value
        : _inboundMode?.value;
    if (!kind.options.containsKey(current) || current == mode) return;
    await _perform(
      pending: strings.saving2(kind.label.toString()),
      failure: strings.savedNotConfirmedCouldConflictWith(
        kind.label.toString(),
      ),
      conflict: strings.serviceDenialModeConfirmThatCore,
      onConflict: widget.onModeConflict,
      readBack: true,
      action: (api) async {
        if (kind == _ModeKind.inbound) {
          final confirmed = await _prompt<bool>(
            (_) => _ConfirmInboundMode(mode: kind.displayName(mode)),
          );
          if (!mounted || confirmed != true) return null;
        }
        if (!_canChangeMode) {
          AckwrapToastHost.show(
            context,
            strings.coreStatusHasChangedConfirmThat,
            kind: AckwrapToastKind.error,
          );
          return null;
        }
        _invalidateCandidate();
        if (kind == _ModeKind.proxy) {
          await api.setProxyMode(mode);
        } else {
          await api.setInboundMode(mode);
        }
        return strings.savedCoreNotActivated(kind.label.toString());
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final mobile = SystemVpnScope.maybeOf(context) != null;
    final width = MediaQuery.sizeOf(context).width;
    final narrow = width < 640;
    final inset = width >= 1024 ? 28.0 : (narrow ? 16.0 : 24.0);
    final preview = _preview;
    return AckwrapScrollbar(
      controller: _scroll,
      child: SingleChildScrollView(
        key: const ValueKey('configuration-scroll'),
        controller: _scroll,
        primary: false,
        padding:
            WorkspacePageInsets.maybeOf(context) ??
            (mobile
                ? const EdgeInsets.fromLTRB(10, 8, 10, 12)
                : EdgeInsets.fromLTRB(inset, narrow ? 16 : 20, inset + 15, 24)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: mobile ? 10 : 16,
          children: [
            _GenerationActions(
              generating: _generating,
              onGenerate: _busy || _generationDefaults?.value == null
                  ? null
                  : _generate,
              onSave: _busy || preview == null ? null : _save,
            ),
            _GeneratePanel(
              formKey: _generationForm,
              port: _port,
              tunIpv4: _tun4,
              tunIpv6: _tun6,
              outbound: _outbound,
              level: _logLevel,
              defaults: _generationDefaults,
              busy: _busy,
              onRetry: _busy ? null : _requestRefresh,
              onParametersChanged: _invalidateCandidate,
              onOutbound: (value) {
                setState(() => _outbound = value);
                _invalidateCandidate();
              },
              onLevel: (value) {
                setState(() => _logLevel = value);
                _invalidateCandidate();
              },
            ),
            _ConfigPreviewPanel(
              key: ObjectKey(preview),
              preview: preview,
              failure: _generationFailure,
              generating: _generating,
              onPreview: _busy || preview == null
                  ? null
                  : () => _showFinalPreview(preview),
              onCopy: _copyPreview,
            ),
            _ConfigSurface(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _ConfigDisclosure(
                    buttonKey: const ValueKey('config-local-tools'),
                    expanded: _showLocalTools,
                    onPressed: () =>
                        setState(() => _showLocalTools = !_showLocalTools),
                    child: Row(
                      spacing: 8,
                      children: [
                        const Icon(Icons.folder_open_outlined, size: 16),
                        Expanded(child: Text(strings.configFilesAndModes)),
                        Icon(
                          _showLocalTools
                              ? Icons.expand_less
                              : Icons.expand_more,
                          size: 16,
                        ),
                      ],
                    ),
                  ),
                  if (_showLocalTools) ...[
                    SizedBox(height: mobile ? 8 : 12),
                    _LocalConfigHeader(
                      fileName: _selectedFile?.name,
                      loadingFiles: _files == null,
                      fileError: _files?.error != null,
                      coreStopped: widget.coreStopped,
                      onRefresh: _busy ? null : _requestRefresh,
                      onReload: !_busy && widget.canReload ? _reload : null,
                    ),
                    SizedBox(
                      height: mobile ? 10 : 16,
                      child: !_awaitingInput && !_generating && _pending != null
                          ? Center(
                              child: LinearProgressIndicator(
                                minHeight: 2,
                                semanticsLabel: _pending,
                              ),
                            )
                          : null,
                    ),
                    AckwrapFormColumns(
                      columns: 2,
                      minViewportWidth: 1024,
                      minColumnWidth: 310,
                      columnGap: mobile ? 10 : 16,
                      rowGap: mobile ? 10 : 16,
                      children: [
                        _ModesPanel(
                          coreStopped: widget.coreStopped,
                          blockedReason: widget.modeChangeBlockReason,
                          enabled: !_busy && _canChangeMode,
                          proxy: _proxyMode,
                          inbound: _inboundMode,
                          onModeChanged: _changeMode,
                        ),
                        _FilesPanel(
                          files: _files,
                          enabled: !_busy,
                          onSelect: _select,
                          onBackup: _selectedFile == null ? null : _backup,
                          onViewBackups: _openBackups,
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

String _safeError(Object error, String fallback, {String? conflict}) =>
    switch (error) {
      ApiException(statusCode: 401 || 403) =>
        strings.accessDeniedCheckTotokenInConnection,
      ApiException(statusCode: 409) =>
        conflict ?? strings.serviceStatusHasChangedRefreshAnd,
      TimeoutException() => strings.serverRespondedTimedOut(
        fallback.toString(),
      ),
      _ => fallback,
    };

class _LocalConfigHeader extends StatelessWidget {
  const _LocalConfigHeader({
    required this.fileName,
    required this.loadingFiles,
    required this.fileError,
    required this.coreStopped,
    required this.onRefresh,
    required this.onReload,
  });

  final String? fileName;
  final bool loadingFiles;
  final bool fileError;
  final bool coreStopped;
  final VoidCallback? onRefresh;
  final VoidCallback? onReload;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final name =
        fileName ??
        (loadingFiles
            ? strings.reading
            : fileError
            ? strings.unknown
            : strings.unselected);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 8,
      children: [
        Text(
          strings.currentSelection(name.toString()),
          style: theme.textTheme.titleSmall,
        ),
        Text(
          coreStopped
              ? strings.savesOrSelectsFilesWithoutReloading
              : strings.savesOrSelectsFileWithoutReloading,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: colors.onSurfaceVariant,
          ),
        ),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            OutlinedButton.icon(
              onPressed: onReload,
              icon: const Icon(Icons.restart_alt_rounded),
              label: Text(strings.reloadCurrentConfiguration),
            ),
            TextButton.icon(
              onPressed: onRefresh,
              icon: const Icon(Icons.refresh_rounded),
              label: Text(strings.refreshConfigurationMode),
            ),
          ],
        ),
      ],
    );
  }
}

class _ConfigCard extends StatelessWidget {
  const _ConfigCard({
    required this.icon,
    required this.title,
    required this.description,
    required this.children,
  });

  final IconData icon;
  final String title;
  final String description;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final mobile = SystemVpnScope.maybeOf(context) != null;
    final t = AckwrapTokens.of(context);
    return Card.outlined(
      color: t.glass ? t.panelInset(context) : colors.surface,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        side: BorderSide(color: colors.outlineVariant),
        borderRadius: BorderRadius.circular(18),
      ),
      child: Padding(
        padding: EdgeInsets.all(mobile ? 12 : 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _ConfigGlyph(icon),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        description,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            SizedBox(height: mobile ? 10 : 14),
            ...children,
          ],
        ),
      ),
    );
  }
}

class _ConfigGlyph extends StatelessWidget {
  const _ConfigGlyph(this.icon, {this.highlight = false});

  final IconData icon;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: highlight ? colors.secondaryContainer : colors.primaryContainer,
        borderRadius: BorderRadius.circular(11),
      ),
      child: SizedBox.square(
        dimension: 36,
        child: Icon(
          icon,
          size: 19,
          color: highlight
              ? colors.onSecondaryContainer
              : colors.onPrimaryContainer,
        ),
      ),
    );
  }
}
