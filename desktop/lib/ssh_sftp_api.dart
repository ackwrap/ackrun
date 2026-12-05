part of 'ssh_sessions_api.dart';

typedef SshSftpEntry = ({
  String name,
  String path,
  bool directory,
  bool symlink,
  int size,
  DateTime? modified,
});
typedef SshSftpDirectory = ({
  String path,
  String parent,
  String home,
  List<SshSftpEntry> entries,
});
typedef SshSftpText = ({String content, String sha256});

bool validSftpName(String name) =>
    name.isNotEmpty &&
    name != '.' &&
    name != '..' &&
    !name.contains(RegExp(r'[/\x00\r\n]')) &&
    utf8.encode(name).length <= 255;

String sftpChildPath(String directory, String name) =>
    directory.endsWith('/') ? '$directory$name' : '$directory/$name';

class SshSftpApi {
  const SshSftpApi._(this._api, this._session);

  final AckwrapApi _api;
  final SshSession _session;
  static const maxTextBytes = 2 << 20;
  static const maxTransferBytes = 512 << 20;
  static ApiException get _invalid =>
      ApiException(strings.sftpReturnsInvalidFormat);
  static final _sha256 = RegExp(r'^[a-f0-9]{64}$');

  Future<SshSftpDirectory> list([String path = '']) async {
    final data = await _call(
      ManagementRoute.getAdvancedSshSessionsBySessionIdSftp,
      query: {if (path.isNotEmpty) 'path': path},
    );
    if (data case {
      'path': final String current,
      'parent': final String parent,
      'home': final String home,
      'entries': final List<Object?> entries,
    } when _path(current) && _path(parent) && _path(home)) {
      return (
        path: current,
        parent: parent,
        home: home,
        entries: List<SshSftpEntry>.unmodifiable(
          entries.map((item) => _entry(current, item)),
        ),
      );
    }
    throw _invalid;
  }

  Future<void> create(String path, {required bool directory}) => _action(
    directory
        ? ManagementRoute.postAdvancedSshSessionsBySessionIdSftpMkdir
        : ManagementRoute.postAdvancedSshSessionsBySessionIdSftpTouch,
    {'path': path},
  );

  Future<void> rename(String oldPath, String newPath) => _action(
    ManagementRoute.postAdvancedSshSessionsBySessionIdSftpRename,
    {'old_path': oldPath, 'new_path': newPath},
  );

  Future<void> copy(String source, String destination) => _action(
    ManagementRoute.postAdvancedSshSessionsBySessionIdSftpCopy,
    {'source_path': source, 'target_path': destination},
  );

  Future<void> remove(SshSftpEntry entry) => _action(
    ManagementRoute.deleteAdvancedSshSessionsBySessionIdSftp,
    {'path': entry.path, 'recursive': entry.directory && !entry.symlink},
  );

  Future<SshSftpText> readText(String path) async => _text(
    await _call(
      ManagementRoute.getAdvancedSshSessionsBySessionIdSftpText,
      query: {'path': path},
    ),
  );

  Future<SshSftpText> writeText(String path, String text, String sha256) async {
    if (utf8.encode(text).length > maxTextBytes) {
      throw ApiException(strings.textFilesCannotExceed2Mib);
    }
    return _text(
      await _call(
        ManagementRoute.putAdvancedSshSessionsBySessionIdSftpText,
        body: {'path': path, 'content': text, 'expected_sha256': sha256},
      ),
    );
  }

  Future<int> upload(
    String path,
    int length,
    Stream<List<int>> bytes, {
    required bool overwrite,
  }) => _api.uploadSftp(
    sessionId: _session.id,
    sessionToken: _session.sftpToken,
    remotePath: path,
    length: length,
    bytes: bytes,
    overwrite: overwrite,
  );

  Future<int> download(
    SshSftpEntry entry,
    StreamConsumer<List<int>> destination,
  ) => _api.downloadSftp(
    sessionId: _session.id,
    sessionToken: _session.sftpToken,
    remotePath: entry.path,
    destination: destination,
    maxBytes: entry.size,
  );

  Future<Object?> _call(
    ManagementRoute route, {
    Map<String, String>? query,
    Map<String, Object?>? body,
  }) => _api.callManagement(
    route,
    path: {'sessionID': _session.id},
    query: query,
    body: body,
    sshSessionToken: _session.sftpToken,
  );

  Future<void> _action(ManagementRoute route, Map<String, Object?> body) async {
    if (await _call(route, body: body) case {'success': true}) return;
    throw _invalid;
  }

  static bool _path(String path) =>
      path.isNotEmpty &&
      path.length <= 4096 &&
      !path.contains(RegExp(r'[\x00\r\n]'));

  static SshSftpEntry _entry(String directory, Object? item) {
    if (item
        case {
          'name': final String name,
          'path': final String path,
          'is_dir': final bool directoryEntry,
          'is_symlink': final bool symlink,
          'size': final int size,
          'modified_at': final int modified,
        }
        when validSftpName(name) &&
            path == sftpChildPath(directory, name) &&
            _path(path) &&
            size >= 0) {
      return (
        name: name,
        path: path,
        directory: directoryEntry,
        symlink: symlink,
        size: size,
        modified: _sshDate(modified),
      );
    }
    throw _invalid;
  }

  static SshSftpText _text(Object? data) {
    if (data case {'content': final String content, 'sha256': final String hash}
        when _sha256.hasMatch(hash) &&
            utf8.encode(content).length <= maxTextBytes) {
      return (content: content, sha256: hash);
    }
    throw _invalid;
  }
}
