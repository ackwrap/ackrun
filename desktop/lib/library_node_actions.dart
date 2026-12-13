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

class NodeSelection {
  const NodeSelection.ids(List<int> ids) : _key = 'ids', _values = ids;
  const NodeSelection.uids(List<String> uids) : _key = 'uids', _values = uids;

  final String _key;
  final List<Object> _values;

  void _validate() {
    if (_values.isEmpty ||
        _values.length > 200 ||
        _values.toSet().length != _values.length ||
        !_values.every(
          (value) => switch (value) {
            int id => id > 0,
            String uid => LibraryNodeActions.supportsUid(uid),
            _ => false,
          },
        )) {
      throw FormatException(strings.selectedNodeCannotBeBatchedRefresh);
    }
  }
}

/// Metadata management only. The address, raw config and sharing endpoints are
/// intentionally not exposed by this client.
class LibraryNodeActions {
  LibraryNodeActions(this._request);

  final WorkspaceRequest _request;
  static final _uid = RegExp(r'^[0-9a-f]{16}$');
  static bool supportsUid(String uid) => _uid.hasMatch(uid);

  Future<NodeBatchResult> addEmoji(NodeSelection selection) =>
      _post('add-emoji', selection);
  Future<NodeBatchResult> delete(NodeSelection selection) =>
      _post('batch-delete', selection);

  Future<NodeBatchResult> rename(
    NodeSelection selection,
    NodeRenameMode mode, {
    required String text,
    String replacement = '',
    bool Function()? isCurrent,
  }) async {
    selection._validate();
    if (text.trim().isEmpty) throw FormatException(strings.enterChanges);
    if (mode == NodeRenameMode.lines) {
      final names = text
          .trim()
          .split(RegExp(r'\r?\n'))
          .map((name) => name.trim())
          .toList();
      if (names.length != selection._values.length ||
          names.any((name) => name.isEmpty)) {
        throw FormatException(strings.enterNameForEachRowIn);
      }
      // Older UID-only servers do not guarantee result order.
      if (selection._key == 'ids') {
        return _post('batch-rename', selection, {
          'mode': 'lines',
          'names': names,
        });
      }
      var success = 0;
      for (final (index, uid) in selection._values.indexed) {
        if (isCurrent?.call() == false) break;
        try {
          final result = await _post(
            'batch-rename',
            NodeSelection.uids([uid as String]),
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
      return (success: success, failed: selection._values.length - success);
    }
    return _post('batch-rename', selection, {
      'mode': mode.name,
      if (mode == NodeRenameMode.replace) ...{
        'find': text,
        'replace': replacement,
      } else
        mode.name: text,
    });
  }

  Future<NodeBatchResult> _post(
    String action,
    NodeSelection selection, [
    Map<String, Object?> payload = const {},
  ]) async {
    selection._validate();
    final data = await _request(
      'POST',
      ['nodes', action],
      body: {selection._key: selection._values, ...payload},
    );
    if (data case {'success': final int success, 'failed': final int failed}
        when success >= 0 && failed >= 0) {
      return (success: success, failed: failed);
    }
    throw FormatException(strings.nodeBatchOperationRespondedInIncorrect);
  }
}
