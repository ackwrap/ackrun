import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../ackwrap_api.dart' show ApiException;
import '../ssh_sessions_api.dart';
import 'advanced_tool_widgets.dart';
import 'source_widgets.dart';
import 'workspace_page_insets.dart';
import '../l10n/desktop_language.dart';

part 'ssh_sftp_dialogs.dart';
part 'ssh_sftp_transfers.dart';

class SshSftpPane extends StatefulWidget {
  const SshSftpPane({
    super.key,
    required this.api,
    required this.active,
    this.saveMobileDownload,
  });

  final SshSftpApi api;
  final bool Function() active;
  final Future<bool> Function(String fileName, Uint8List bytes)?
  saveMobileDownload;

  @override
  State<SshSftpPane> createState() => _SshSftpPaneState();
}

class _SshSftpPaneState extends State<SshSftpPane> {
  final _dialogs = SourceDialogScope();
  final _path = TextEditingController();
  SshSftpDirectory? _directory;
  SshSftpEntry? _selected;
  String Function()? _pending, _notice, _error;

  bool _active() => mounted && widget.active();
  bool get _busy => _pending != null;

  @override
  void initState() {
    super.initState();
    unawaited(_navigate(''));
  }

  @override
  void dispose() {
    _dialogs.dispose();
    _path.dispose();
    super.dispose();
  }

  Future<void> _operate(
    String Function() label,
    Future<void> Function() action,
  ) async {
    if (!_active() || _busy) return;
    setState(() {
      _pending = label;
      _error = null;
      _notice = null;
    });
    try {
      await action();
    } catch (error) {
      if (_active()) setState(() => _error = () => advancedToolError(error));
    } finally {
      if (_active()) setState(() => _pending = null);
    }
  }

  Future<void> _readDirectory(String path) async {
    final result = await widget.api.list(path);
    if (!_active()) return;
    setState(() {
      _path.text = result.path;
      _directory = result;
      _selected = null;
    });
  }

  Future<void> _navigate(String path) =>
      _operate(() => strings.readingDirectory, () => _readDirectory(path));

  Future<void> _updated(String path, String Function() message) async {
    if (!_active()) return;
    setState(() {
      _notice = message;
      _selected = null;
    });
    try {
      await _readDirectory(path);
    } catch (error) {
      if (_active()) {
        setState(() {
          _notice = null;
          _directory = null;
          _error = () => strings.directoryRefresherFailed(
            message(),
            advancedToolError(error),
          );
        });
      }
    }
  }

  Future<void> _nameAction({
    required String Function() title,
    required String directory,
    required Future<void> Function(String) apply,
    String initial = '',
  }) => _operate(() => strings.processingSftpOperations, () async {
    final changed = await _dialogs.show<bool>(
      context,
      (_) => _SftpNameDialog(
        title: title(),
        initial: initial,
        active: _active,
        apply: (name) => apply(sftpChildPath(directory, name)),
      ),
    );
    if (changed == true) {
      await _updated(directory, () => strings.successful(title()));
    }
  });

  void _create(String directory, {required bool folder}) {
    unawaited(
      _nameAction(
        title: () => folder ? strings.newDirectory : strings.newFile,
        directory: directory,
        apply: (path) => widget.api.create(path, directory: folder),
      ),
    );
  }

  Future<void> _remove(String directory, SshSftpEntry entry) => _operate(
    () => strings.processingDeletion,
    () async {
      final removed = await _dialogs.show<bool>(
        context,
        (_) => AdvancedEditDialog<bool>(
          title: strings.deleteRemoteItem(
            (entry.directory ? strings.contents : strings.documentation)
                .toString(),
          ),
          label: strings.delete,
          variant: AckwrapButtonVariant.danger,
          size: AckwrapDialogSize.small,
          active: _active,
          content: (_) => Text(
            entry.directory && !entry.symlink
                ? strings.confirmDeleteDirectoryContents(entry.name.toString())
                : strings.confirmDeleteNamedItem(entry.name.toString()),
          ),
          submit: () async {
            await widget.api.remove(entry);
            return true;
          },
        ),
      );
      if (removed == true) {
        await _updated(directory, () => strings.remoteFileDeleted);
      }
    },
  );

  Future<void> _editText(String directory, SshSftpEntry entry) =>
      _operate(() => strings.readingText, () async {
        final original = await widget.api.readText(entry.path);
        if (!mounted || !_active()) return;
        final saved = await _dialogs.show<bool>(
          context,
          (_) => _SftpTextDialog(
            name: entry.name,
            original: original.content,
            active: _active,
            save: (text) =>
                widget.api.writeText(entry.path, text, original.sha256),
          ),
        );
        if (saved == true) {
          await _updated(directory, () => strings.remoteTextSaved);
        }
      });

  Future<void> _upload(SshSftpDirectory directory) =>
      _operate(() => strings.uploadingFile, () async {
        final source = await FilePicker.pickFile(
          dialogTitle: strings.selectHostFileToUpload,
          windowsOptions: const WindowsOptions(lockParentWindow: true),
        );
        if (!mounted || !_active() || source == null) return;
        final name = source.name;
        final uri = source.uri;
        if (uri.scheme != 'file' || !validSftpName(name)) {
          throw ApiException(strings.selectValidLocalFile);
        }
        final file = File.fromUri(uri);
        final length = await file.length();
        if (length > SshSftpApi.maxTransferBytes) {
          throw ApiException(strings.uploadingFilesCannotExceed512Mib);
        }
        if (!mounted || !_active()) return;
        final existing = directory.entries
            .where((entry) => entry.name == name)
            .firstOrNull;
        if (existing != null) {
          if (existing.directory || existing.symlink) {
            throw ApiException(strings.cannotOverwriteDirectoryOrSymlink);
          }
          if (!await _confirmReplace(name, remote: true) || !_active()) return;
        }
        final written = await widget.api.upload(
          sftpChildPath(directory.path, name),
          length,
          file.openRead(),
          overwrite: existing != null,
        );
        await _updated(
          directory.path,
          () => strings.uploaded(_sftpSize(written)),
        );
      });

  Future<void> _download(SshSftpEntry entry) {
    final useSaveFile =
        widget.saveMobileDownload != null ||
        Platform.isAndroid ||
        Platform.isIOS ||
        SystemVpnScope.maybeOf(context) != null;
    return _operate(
      () => strings.downloadingFiles,
      () async {
        final name = _sftpDownloadName(entry.name);
        if (useSaveFile) {
          final bytes = await _downloadSftpBytes(widget.api, entry, _active);
          if (!_active()) return;
          final saved = widget.saveMobileDownload != null
              ? await widget.saveMobileDownload!(name, bytes)
              : await FilePicker.saveFile(
                      dialogTitle: strings.downloadFile,
                      fileName: name,
                      bytes: bytes,
                      windowsOptions: const WindowsOptions(
                        lockParentWindow: true,
                      ),
                    ) !=
                    null;
          if (!_active() || !saved) return;
          setState(
            () => _notice = () => strings.downloaded(_sftpSize(bytes.length)),
          );
          return;
        }
        final folder = await FilePicker.pickDirectory(
          dialogTitle: strings.selectToSaveFolder(name.toString()),
          windowsOptions: const WindowsOptions(lockParentWindow: true),
        );
        if (!_active() || folder == null) return;
        if (folder.scheme != 'file') {
          throw ApiException(strings.selectYourOwnDirectory);
        }
        final destination = File.fromUri(
          Directory.fromUri(folder).uri.resolveUri(Uri(pathSegments: [name])),
        );
        final original = await _fileState(destination);
        if (!_active()) return;
        if (original != null && !await _confirmReplace(name, remote: false)) {
          return;
        }
        if (!_active()) return;
        final written = await _downloadSftpFile(
          widget.api,
          entry,
          destination,
          original,
          _active,
        );
        if (_active()) {
          setState(
            () => _notice = () => strings.downloaded(_sftpSize(written)),
          );
        }
      },
    );
  }

  Future<bool> _confirmReplace(String name, {required bool remote}) async {
    return await _dialogs.show<bool>(context, (context) {
          final target = remote ? strings.remote : strings.host;
          return AckwrapDialog(
            size: AckwrapDialogSize.small,
            title: Text(strings.overwriteFiles(target.toString())),
            content: Text(
              strings.existsItReplaced(target.toString(), name.toString()),
            ),
            actions: [
              AckwrapActionButton(
                label: strings.cancel,
                onPressed: () => Navigator.pop(context, false),
              ),
              AckwrapActionButton(
                label: strings.confirmOverwrite,
                variant: AckwrapButtonVariant.danger,
                onPressed: () => Navigator.pop(context, true),
              ),
            ],
          );
        }) ==
        true;
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AckwrapTokens.of(context);
    final text = Theme.of(context).textTheme;
    final mobile = SystemVpnScope.maybeOf(context) != null;
    final directory = _directory;
    final selected = _selected;
    final ready = !_busy && directory != null;
    final file = selected != null && !selected.directory && !selected.symlink;
    AckwrapIconAction button(
      String name,
      IconData icon,
      VoidCallback? action,
    ) => AckwrapIconAction(
      label: name,
      icon: icon,
      size: AckwrapButtonSize.row,
      onPressed: action,
    );
    void open(SshSftpEntry entry) {
      if (entry.directory) {
        unawaited(_navigate(entry.path));
      } else if (!entry.symlink && entry.size <= SshSftpApi.maxTextBytes) {
        unawaited(_editText(directory!.path, entry));
      }
    }

    return ColoredBox(
      color: tokens.card,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.all(10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 8,
              children: [
                Row(
                  spacing: 4,
                  children: [
                    Icon(Icons.folder_outlined, size: 17, color: tokens.accent),
                    Expanded(
                      child: Text(strings.sftpFiles, style: text.titleSmall),
                    ),
                    button(
                      strings.homeDirectory,
                      Icons.home_outlined,
                      ready ? () => _navigate(directory.home) : null,
                    ),
                    button(
                      strings.parentDirectory,
                      Icons.arrow_upward,
                      ready && directory.parent != directory.path
                          ? () => _navigate(directory.parent)
                          : null,
                    ),
                    button(
                      strings.refreshDirectory,
                      Icons.refresh_rounded,
                      _busy
                          ? null
                          : () =>
                                _navigate(directory?.path ?? _path.text.trim()),
                    ),
                  ],
                ),
                Row(
                  spacing: 6,
                  children: [
                    Expanded(
                      child: TextField(
                        key: const ValueKey('ssh-sftp-path'),
                        controller: _path,
                        enabled: !_busy,
                        onSubmitted: (path) => _navigate(path.trim()),
                        autocorrect: false,
                        enableSuggestions: false,
                        enableIMEPersonalizedLearning: false,
                        decoration: InputDecoration(
                          hintText: strings.remotePath,
                        ),
                      ),
                    ),
                    AckwrapActionButton(
                      label: strings.goTo,
                      size: AckwrapButtonSize.row,
                      onPressed: _busy
                          ? null
                          : () => _navigate(_path.text.trim()),
                    ),
                  ],
                ),
                Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 4,
                  runSpacing: 4,
                  children: [
                    button(
                      strings.uploadFile,
                      Icons.upload_file_outlined,
                      ready ? () => _upload(directory) : null,
                    ),
                    button(
                      strings.downloadFile,
                      Icons.download_outlined,
                      ready && file ? () => _download(selected) : null,
                    ),
                    button(
                      strings.newFile,
                      Icons.note_add_outlined,
                      ready
                          ? () => _create(directory.path, folder: false)
                          : null,
                    ),
                    button(
                      strings.newDirectory,
                      Icons.create_new_folder_outlined,
                      ready
                          ? () => _create(directory.path, folder: true)
                          : null,
                    ),
                    button(
                      strings.editText,
                      Icons.edit_note_rounded,
                      ready && file && selected.size <= SshSftpApi.maxTextBytes
                          ? () => _editText(directory.path, selected)
                          : null,
                    ),
                    button(
                      strings.copyFileOrDirectory,
                      Icons.content_copy_outlined,
                      ready && selected != null && !selected.symlink
                          ? () => _nameAction(
                              title: () => strings.copy,
                              initial: '${selected.name}.copy',
                              directory: directory.path,
                              apply: (path) =>
                                  widget.api.copy(selected.path, path),
                            )
                          : null,
                    ),
                    button(
                      strings.rename,
                      Icons.drive_file_rename_outline,
                      ready && selected != null
                          ? () => _nameAction(
                              title: () => strings.rename,
                              initial: selected.name,
                              directory: directory.path,
                              apply: (path) =>
                                  widget.api.rename(selected.path, path),
                            )
                          : null,
                    ),
                    button(
                      strings.deleteFileOrDirectory,
                      Icons.delete_outline,
                      ready && selected != null
                          ? () => _remove(directory.path, selected)
                          : null,
                    ),
                  ],
                ),
              ],
            ),
          ),
          if (_error case final error?)
            AckwrapNotice(message: error(), isError: true),
          if (_notice case final notice?) AckwrapNotice(message: notice()),
          if (_pending case final status?)
            LinearProgressIndicator(minHeight: 2, semanticsLabel: status()),
          DecoratedBox(
            decoration: BoxDecoration(color: tokens.inset),
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(
                children: [
                  Expanded(child: Text(strings.name)),
                  SizedBox(
                    width: 68,
                    child: Text(strings.size, textAlign: TextAlign.right),
                  ),
                ],
              ),
            ),
          ),
          Expanded(
            child: switch (directory?.entries) {
              final entries? when entries.isNotEmpty => ListView.separated(
                itemCount: entries.length,
                separatorBuilder: (_, _) =>
                    Divider(height: 1, color: tokens.line),
                itemBuilder: (context, index) {
                  final entry = entries[index];
                  final active = selected?.path == entry.path;
                  final canOpen =
                      entry.directory ||
                      (!entry.symlink && entry.size <= SshSftpApi.maxTextBytes);
                  return Material(
                    color: active
                        ? Color.alphaBlend(tokens.accentWash, tokens.card)
                        : Colors.transparent,
                    child: InkWell(
                      key: ValueKey('ssh-sftp-entry-${entry.name}'),
                      onTap: _busy
                          ? null
                          : () {
                              if (mobile && active && canOpen) {
                                open(entry);
                              } else {
                                setState(() => _selected = entry);
                              }
                            },
                      onDoubleTap: mobile || _busy ? null : () => open(entry),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        child: Row(
                          spacing: 8,
                          children: [
                            Icon(
                              entry.directory
                                  ? Icons.folder_outlined
                                  : entry.symlink
                                  ? Icons.link_rounded
                                  : Icons.insert_drive_file_outlined,
                              size: 16,
                              color: entry.directory
                                  ? tokens.accent
                                  : tokens.secondary,
                            ),
                            Expanded(child: AckwrapTableText(entry.name)),
                            Text(
                              entry.directory ? '—' : _sftpSize(entry.size),
                              style: text.bodySmall,
                            ),
                            if (mobile && entry.directory)
                              Semantics(
                                button: true,
                                enabled: !_busy,
                                label: strings.goTo,
                                child: GestureDetector(
                                  key: ValueKey('ssh-sftp-open-${entry.name}'),
                                  behavior: HitTestBehavior.opaque,
                                  onTap: _busy ? null : () => open(entry),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 4,
                                      vertical: 2,
                                    ),
                                    child: Icon(
                                      Icons.chevron_right_rounded,
                                      size: 18,
                                      color: _busy
                                          ? tokens.disabled
                                          : tokens.secondary,
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
              _ => AckwrapEmptyState(
                message:
                    _pending?.call() ??
                    (directory == null
                        ? strings.displaysFilesAfterReadingDirectory
                        : strings.thisDirectoryEmpty),
                icon: Icons.folder_outlined,
              ),
            },
          ),
          if (directory != null)
            Padding(
              padding: const EdgeInsets.all(8),
              child: Text(
                mobile
                    ? (desktopLocale.languageCode == 'zh'
                          ? '${directory.entries.length} 项；轻点选中，再次轻点打开'
                          : '${directory.entries.length} items; tap to select, tap again to open.')
                    : strings.itemDoubleClickToOpenDirectory(
                        directory.entries.length.toString(),
                      ),
                style: text.bodySmall,
              ),
            ),
        ],
      ),
    );
  }
}

String _sftpSize(int size) {
  if (size < 1024) return '$size B';
  if (size < 1024 * 1024) return '${(size / 1024).toStringAsFixed(1)} KiB';
  if (size < 1024 * 1024 * 1024) {
    return '${(size / (1024 * 1024)).toStringAsFixed(1)} MiB';
  }
  return '${(size / (1024 * 1024 * 1024)).toStringAsFixed(1)} GiB';
}
