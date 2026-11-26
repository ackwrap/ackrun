import 'workspace_request.dart';

enum SourceFilterTarget {
  all('all', '全部字段'),
  name('name', '节点名称'),
  type('type', '协议类型'),
  server('server', '服务器地址'),
  raw('raw', '原始内容'),
  rawJson('raw_json', '解析 JSON');

  const SourceFilterTarget(this.value, this.label);

  final String value, label;
}

class SourceFilterRule {
  const SourceFilterRule(this.id, this.name, this.target, this.enabled);

  final int id;
  final String name;
  final SourceFilterTarget target;
  final bool enabled;
}

/// Existing expressions can contain addresses or credentials. They stay at
/// the transport boundary, including when a change must preserve the old one.
class SourceFilterRulesApi {
  SourceFilterRulesApi(this._request);

  final WorkspaceRequest _request;
  static const _path = ['settings', 'node-filters'];
  static const _invalidResponse = FormatException('节点过滤规则响应格式有误。');

  Future<List<SourceFilterRule>> list() async =>
      List.unmodifiable((await _rows()).map((row) => row.rule));

  Future<void> save({
    int? id,
    required String name,
    required SourceFilterTarget target,
    String? pattern,
    required bool enabled,
  }) async {
    final label = name.trim();
    if (label.isEmpty || (id != null && id <= 0)) {
      throw const FormatException('节点过滤规则无效。');
    }
    var expression = pattern?.trim();
    if (expression == null && id != null) {
      final current = await _current(id);
      if (target == current.rule.target) expression = current.pattern;
    }
    if (expression == null || expression.isEmpty) {
      throw const FormatException('请输入过滤规则的正则表达式。');
    }
    await _write(id, label, target, expression, enabled);
  }

  Future<void> setEnabled(int id, bool enabled) async {
    final current = await _current(id);
    if (current.rule.enabled == enabled) return;
    await _write(
      id,
      current.rule.name,
      current.rule.target,
      current.pattern,
      enabled,
    );
  }

  Future<void> delete(int id) async {
    if (id <= 0) throw const FormatException('过滤规则编号无效。');
    final response = await _request('DELETE', [..._path, '$id']);
    if (response case {'success': true}) return;
    throw _invalidResponse;
  }

  Future<void> _write(
    int? id,
    String name,
    SourceFilterTarget target,
    String pattern,
    bool enabled,
  ) async {
    // Validate Go regular expressions on the server; Dart's regexp grammar
    // differs from the backend's.
    final response = await _request(
      id == null ? 'POST' : 'PUT',
      [..._path, if (id != null) '$id'],
      body: {
        'name': name,
        'target': target.value,
        'pattern': pattern,
        'enabled': enabled,
      },
    );
    final saved = _decode(response).rule;
    if (id != null && saved.id != id) throw _invalidResponse;
  }

  Future<List<({SourceFilterRule rule, String pattern})>> _rows() async {
    final response = await _request('GET', _path);
    if (response is! List<Object?>) throw _invalidResponse;
    return response.map(_decode).toList();
  }

  Future<({SourceFilterRule rule, String pattern})> _current(int id) async {
    if (id <= 0) throw const FormatException('过滤规则编号无效。');
    for (final row in await _rows()) {
      if (row.rule.id == id) return row;
    }
    throw StateError('过滤规则已不存在，请刷新后重试。');
  }

  static ({SourceFilterRule rule, String pattern}) _decode(Object? response) {
    if (response case {
      'id': final int id,
      'name': final String name,
      'target': final String target,
      'pattern': final String pattern,
      'enabled': final bool enabled,
    } when id > 0 && name.isNotEmpty && pattern.isNotEmpty) {
      for (final field in SourceFilterTarget.values) {
        if (field.value == target) {
          return (
            rule: SourceFilterRule(id, name, field, enabled),
            pattern: pattern,
          );
        }
      }
    }
    throw _invalidResponse;
  }
}
