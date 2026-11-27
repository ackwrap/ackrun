import 'dart:convert';

import 'library_label.dart';
import 'library_node_actions.dart';
import 'workspace_request.dart';
import 'l10n/desktop_language.dart';

enum NodeGroupKind {
  selector,
  urltest;

  const NodeGroupKind();

  String get label => switch (this) {
    selector => strings.manual,
    urltest => strings.automatic,
  };

  String get option => switch (this) {
    selector => strings.manualSwitch,
    urltest => strings.autoselectSpeed,
  };
}

typedef NodeGroupDraft = ({
  String name,
  NodeGroupKind kind,
  bool enabled,
  Set<String> protocols,
  Set<String> subscriptions,
  String include,
  String exclude,
  Set<String> fixedNodes,
  int tolerance,
});

class NodeGroup {
  const NodeGroup._(
    this.id,
    this.count,
    this.values,
    this.editable,
    this._priority,
    this._testUrl,
    this._testInterval,
    this._include,
    this._exclude,
  );

  final int id, count;
  final NodeGroupDraft values;
  final bool editable;
  final int _priority, _testInterval;
  final String _testUrl, _include, _exclude;
}

typedef NodeGroupMember = ({
  String uid,
  String name,
  String protocol,
  String source,
  int latency,
  String status,
});

/// Uses the same loopback transport as the other library panes. Private
/// settings not editable on this screen are carried through, never displayed.
class NodeGroupsApi {
  NodeGroupsApi(this._request);

  final WorkspaceRequest _request;
  static const _path = ['node-groups'];
  static FormatException get _invalid =>
      FormatException(strings.nodeGroupingRespondedInIncorrectFormat);
  static final _protocol = RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9_+-]{0,31}$');
  static final _subscription = RegExp(r'^[1-9][0-9]{0,18}$');

  Future<List<NodeGroup>> list() async {
    final data = await _request('GET', _path);
    if (data == null) {
      return const []; // The Go store returns nil for an empty list.
    }
    if (data is! List<Object?>) throw _invalid;
    final groups = data.map(_parseGroup).toList(growable: false);
    if (groups.map((group) => group.id).toSet().length != groups.length) {
      throw _invalid;
    }
    return List.unmodifiable(groups);
  }

  Future<List<NodeGroupMember>> preview(NodeGroup group) async {
    final fixed = group.values.fixedNodes;
    final data = await _request(
      'GET',
      [..._path, 'preview'],
      query: fixed.isNotEmpty
          ? const {}
          : {
              ..._filters(group.values.protocols, group.values.subscriptions),
              'filter_include': group._include,
              'filter_exclude': group._exclude,
            },
    );
    if (data is! List<Object?>) throw _invalid;
    // The preview endpoint only accepts dynamic filters. Fixed membership uses
    // the same enabled-node set as the store, not the group's dynamic filters.
    return List.unmodifiable(
      data
          .map(_parseMember)
          .where((node) => fixed.isEmpty || fixed.contains(node.uid)),
    );
  }

  Future<void> save(NodeGroupDraft draft, {NodeGroup? original}) async {
    final name = draft.name.trim();
    final include = draft.include.trim();
    final exclude = draft.exclude.trim();
    if (libraryDisplayLabel(name, '') != name ||
        name.isEmpty ||
        name == '全球直连' ||
        (original != null && !original.editable) ||
        libraryDisplayLabel(include, '') != include ||
        libraryDisplayLabel(exclude, '') != exclude ||
        !draft.fixedNodes.every(LibraryNodeActions.supportsUid) ||
        draft.tolerance < 0 ||
        draft.tolerance > 2147483647) {
      throw FormatException(strings.nodeGroupNameOrFilterCondition);
    }
    final body = {
      'name': name,
      'type': draft.kind.name,
      ..._filters(draft.protocols, draft.subscriptions),
      // The write contract requires a value; the store treats .* as unrestricted.
      'filter_include': include.isEmpty ? '.*' : include,
      'filter_exclude': exclude,
      'node_uids': draft.fixedNodes.toList(growable: false),
      'enabled': draft.enabled,
      'tolerance': draft.tolerance,
      'priority': original?._priority ?? 0,
      if (original != null) ...{
        'test_url': original._testUrl,
        'test_interval': original._testInterval,
      },
    };
    if (original == null) {
      final data = await _request('POST', _path, body: body);
      if (data case {'id': final int id} when id > 0) return;
      throw _invalid;
    }
    await _action('PUT', [..._path, '${original.id}'], body: body);
  }

  Future<void> remove(Set<int> ids, {bool batch = false}) async {
    if (ids.isEmpty || ids.any((id) => id <= 0)) {
      throw FormatException(strings.noNodeGroupSelectedToBe);
    }
    if (!batch && ids.length == 1) {
      await _action('DELETE', [..._path, '${ids.single}']);
    } else {
      await _action(
        'POST',
        [..._path, 'batch-delete'],
        body: {'ids': ids.toList(growable: false)},
      );
    }
  }

  Future<void> quickSetup(Set<String> protocols, Set<String> subscriptions) =>
      _action('POST', [
        ..._path,
        'quick-setup',
      ], body: _filters(protocols, subscriptions));

  Future<void> _action(
    String method,
    List<String> path, {
    Map<String, Object?>? body,
  }) async {
    if (await _request(method, path, body: body) case {'success': true}) return;
    throw _invalid;
  }

  static Map<String, String> _filters(
    Set<String> protocols,
    Set<String> subscriptions,
  ) {
    if (!protocols.every(_protocol.hasMatch) ||
        !subscriptions.every(_subscription.hasMatch)) {
      throw FormatException(strings.nodeGroupFilterRangeNotValid);
    }
    return {
      'filter_protocols': protocols.join(','),
      'filter_subscriptions': subscriptions.join(','),
    };
  }

  static NodeGroup _parseGroup(Object? data) {
    if (data case {
      'id': final int id,
      'name': final String name,
      'type': final String type,
      'filter_protocols': final String protocols,
      'filter_subscriptions': final String subscriptions,
      'filter_include': final String include,
      'filter_exclude': final String exclude,
      'node_uids': final String fixed,
      'enabled': final bool enabled,
      'tolerance': final int tolerance,
      'priority': final int priority,
      'test_interval': final int interval,
      'test_url': final String url,
      'matched_node_count': final int count,
    } when id > 0 && count >= 0 && tolerance >= 0) {
      final kind = NodeGroupKind.values.asNameMap()[type];
      if (kind == null) throw _invalid;
      final safeName = libraryDisplayLabel(name, '');
      final safeInclude = libraryDisplayLabel(include, '');
      final safeExclude = libraryDisplayLabel(exclude, '');
      final selectedProtocols = _split(protocols, _protocol);
      final selectedSubscriptions = _split(subscriptions, _subscription);
      final value = fixed.trim().isEmpty ? null : jsonDecode(fixed);
      if (value != null &&
          (value is! List<Object?> ||
              value.any(
                (uid) => uid is! String || !LibraryNodeActions.supportsUid(uid),
              ))) {
        throw _invalid;
      }
      final fixedNodes = (value as List<Object?>?)?.cast<String>() ?? const [];
      return NodeGroup._(
        id,
        count,
        (
          name: safeName.isEmpty ? strings.unnamedNodeGroup : safeName,
          kind: kind,
          enabled: enabled,
          protocols: selectedProtocols,
          subscriptions: selectedSubscriptions,
          include: safeInclude.isEmpty && include.trim().isNotEmpty
              ? strings.hidden
              : safeInclude,
          exclude: safeExclude.isEmpty && exclude.trim().isNotEmpty
              ? strings.hidden
              : safeExclude,
          fixedNodes: Set.unmodifiable(fixedNodes),
          tolerance: tolerance == 0 ? 100 : tolerance,
        ),
        safeName.isNotEmpty &&
            safeName != '全球直连' &&
            safeInclude == include.trim() &&
            safeExclude == exclude.trim(),
        priority,
        url,
        interval,
        include,
        exclude,
      );
    }
    throw _invalid;
  }

  static Set<String> _split(String value, RegExp valid) {
    final words = value
        .split(',')
        .map((word) => word.trim())
        .where((word) => word.isNotEmpty);
    if (!words.every(valid.hasMatch)) throw _invalid;
    return Set.unmodifiable(words);
  }

  static NodeGroupMember _parseMember(Object? data) {
    if (data case {
      'uid': final String uid,
      'name': final String name,
      'type': final String protocol,
      'subscription_id': final int subscription,
      'subscription_name': final String source,
      'latency_ms': final int latency,
      'status': final String status,
    } when LibraryNodeActions.supportsUid(uid) && latency >= 0) {
      return (
        uid: uid,
        name: libraryDisplayLabel(name, strings.unnamedNode),
        protocol: _protocol.hasMatch(protocol) ? protocol : '—',
        source: libraryDisplayLabel(
          source,
          subscription > 0
              ? strings.subscriptions3(subscription.toString())
              : '—',
        ),
        latency: latency,
        status: switch (status) {
          'available' || 'unavailable' => status,
          _ => 'unknown',
        },
      );
    }
    throw _invalid;
  }
}
