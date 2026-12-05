import 'workspace_request.dart';
import 'l10n/desktop_language.dart';

enum NodeRenameMode {
  prefix,
  suffix,
  replace,
  lines;

  const NodeRenameMode();

  String get label => switch (this) {
    prefix => strings.addPrefix,
    suffix => strings.addSuffix,
    replace => strings.findReplace,
    lines => strings.changeOfNameByLine,
  };
}

typedef NodeBatchResult = ({int success, int failed});

/// Metadata management only. The address, raw config and sharing endpoints are
/// intentionally not exposed by this client.
class LibraryNodeActions {
  LibraryNodeActions(this._request);

  final WorkspaceRequest _request;
  static final _uid = RegExp(r'^[0-9a-f]{16}$');
  static bool supportsUid(String uid) => _uid.hasMatch(uid);

  Future<NodeBatchResult> addEmoji(List<String> uids) =>
      _post('add-emoji', uids);
  Future<NodeBatchResult> delete(List<String> uids) =>
      _post('batch-delete', uids);

  Future<NodeBatchResult> rename(
    List<String> uids,
    NodeRenameMode mode, {
    required String text,
    String replacement = '',
    bool Function()? isCurrent,
  }) async {
    _validate(uids);
    if (text.trim().isEmpty) throw FormatException(strings.enterChanges);
    if (mode == NodeRenameMode.lines) {
      final names = text
          .trim()
          .split(RegExp(r'\r?\n'))
          .map((name) => name.trim())
          .toList();
      if (names.length != uids.length || names.any((name) => name.isEmpty)) {
        throw FormatException(strings.enterNameForEachRowIn);
      }
      // The backend selects by UID without a guaranteed result order.
      // Submit one name to one UID, never pair names with SQL result order.
      var success = 0;
      for (final (index, uid) in uids.indexed) {
        if (isCurrent?.call() == false) break;
        try {
          final result = await _post(
            'batch-rename',
            [uid],
            {
              'mode': 'lines',
              'names': [names[index]],
            },
          );
          if (result.success > 0) success++;
        } catch (_) {
          // Preserve and report earlier successes; don't retry a write.
        }
      }
      return (success: success, failed: uids.length - success);
    }
    return _post('batch-rename', uids, {
      'mode': mode.name,
      if (mode == NodeRenameMode.replace) ...{
        'find': text,
        'replace': replacement,
      } else
        mode.name: text,
    });
  }

  static void _validate(List<String> uids) {
    if (uids.isEmpty ||
        uids.length > 200 ||
        uids.toSet().length != uids.length ||
        !uids.every(supportsUid)) {
      throw FormatException(strings.selectedNodeCannotBeBatchedRefresh);
    }
  }

  Future<NodeBatchResult> _post(
    String action,
    List<String> uids, [
    Map<String, Object?> payload = const {},
  ]) async {
    _validate(uids);
    final data = await _request(
      'POST',
      ['nodes', action],
      body: {'uids': uids, ...payload},
    );
    if (data case {
      'success': final int success,
      'failed': final int failed,
    } when success >= 0 && failed >= 0) {
      return (success: success, failed: failed);
    }
    throw FormatException(strings.nodeBatchOperationRespondedInIncorrect);
  }
}
