part of 'ssh_sftp_pane.dart';

typedef _LocalFileState = ({DateTime modified, int size});

String _sftpDownloadName(String remote) {
  final name = remote
      .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1f]'), '_')
      .replaceFirst(RegExp(r'[ .]+$'), '');
  if (name.isEmpty) return 'download';
  final reserved = RegExp(
    r'^(CON|PRN|AUX|NUL|COM[0-9¹²³]|LPT[0-9¹²³])$',
    caseSensitive: false,
  );
  return reserved.hasMatch(name.split('.').first.trimRight()) ? '_$name' : name;
}

Future<Uint8List> _downloadSftpBytes(
  SshSftpApi api,
  SshSftpEntry entry,
  bool Function() active,
) async {
  final buffer = BytesBuilder(copy: false);
  await api.download(entry, _SftpBytesDownloadWriter(buffer, active));
  if (!active()) throw ApiException(strings.downloadCancelled);
  return buffer.takeBytes();
}

Future<int> _downloadSftpFile(
  SshSftpApi api,
  SshSftpEntry entry,
  File destination,
  _LocalFileState? original,
  bool Function() active,
) async {
  final scratch = await destination.parent.createTemp('.ackwrap-sftp-');
  final partial = File.fromUri(scratch.uri.resolve('download.part'));
  try {
    final file = await partial.open(mode: FileMode.write);
    final int written;
    try {
      written = await api.download(entry, _SftpDownloadWriter(file, active));
      await file.flush();
    } finally {
      await file.close();
    }
    if (!active()) throw ApiException(strings.downloadCancelled);
    if (original != await _fileState(destination)) {
      throw ApiException(strings.thisTargetFileHasBeenChanged);
    }
    await partial.rename(destination.path);
    return written;
  } finally {
    if (await partial.exists()) await partial.delete();
    await scratch.delete();
  }
}

Future<_LocalFileState?> _fileState(File file) async {
  final type = await FileSystemEntity.type(file.path, followLinks: false);
  if (type == FileSystemEntityType.notFound) return null;
  if (type != FileSystemEntityType.file) {
    throw ApiException(strings.onlyNormalFilesCanBeSaved);
  }
  final stat = await file.stat();
  if (stat.type != FileSystemEntityType.file) {
    throw ApiException(strings.thisTargetFileHasBeenChanged);
  }
  return (modified: stat.modified, size: stat.size);
}

class _SftpDownloadWriter implements StreamConsumer<List<int>> {
  const _SftpDownloadWriter(this.file, this.active);

  final RandomAccessFile file;
  final bool Function() active;

  @override
  Future<void> addStream(Stream<List<int>> stream) async {
    await for (final chunk in stream) {
      if (!active()) throw ApiException(strings.downloadCancelled);
      await file.writeFrom(chunk);
    }
  }

  @override
  Future<void> close() async {}
}

class _SftpBytesDownloadWriter implements StreamConsumer<List<int>> {
  const _SftpBytesDownloadWriter(this.buffer, this.active);

  final BytesBuilder buffer;
  final bool Function() active;

  @override
  Future<void> addStream(Stream<List<int>> stream) async {
    await for (final chunk in stream) {
      if (!active()) throw ApiException(strings.downloadCancelled);
      buffer.add(chunk);
    }
  }

  @override
  Future<void> close() async {}
}
