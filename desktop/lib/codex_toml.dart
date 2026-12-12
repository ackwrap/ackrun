import 'package:toml/toml.dart';

/// Parse before editing and validate the result, but keep the original source
/// for every unrelated expression, including comments and multiline values.
class CodexToml {
  CodexToml._(this._source, this.values);

  factory CodexToml.parse(String raw) {
    final source = raw.startsWith('\uFEFF') ? raw.substring(1) : raw;
    try {
      return CodexToml._(source, TomlDocument.parse(source).toMap());
    } on TomlException {
      // Parser errors can include the user's original configuration.
      throw const FormatException('Invalid or unsupported Codex TOML');
    }
  }

  final String _source;
  final Map<String, dynamic> values;

  bool contains(String group, String name) {
    final entries = values[group];
    return entries is Map && entries.containsKey(name);
  }

  String replaceSection(
    String group,
    String name, {
    String? section,
    Map<String, String?> topLevel = const {},
    String Function(String)? transformMember,
  }) {
    final kept = StringBuffer();
    var table = const <String>[];
    var offset = 0;
    while (offset < _source.length) {
      // The expression parser stops before the newline, even for a value
      // spanning many lines. Blank lines and standalone comments yield null.
      final result = TomlExpression.parser.parse(_source, start: offset);
      final expression = result.value;
      var end = result.position;
      if (_source.startsWith('\r', end)) end++;
      if (_source.startsWith('\n', end)) end++;
      if (end <= offset) {
        throw const FormatException('Invalid Codex expression');
      }
      final source = _source.substring(offset, end);
      offset = end;
      if (expression is TomlTable) {
        table = [for (final part in expression.name.parts) part.name];
      }
      final path = [
        ...table,
        if (expression is TomlKeyValuePair)
          for (final part in expression.key.parts) part.name,
      ];
      if (expression != null &&
          path.length >= 2 &&
          path[0] == group &&
          path[1] == name) {
        if (transformMember != null) kept.write(transformMember(source));
        continue;
      }
      if (expression is TomlKeyValuePair &&
          path.length == 1 &&
          topLevel.containsKey(path.single)) {
        continue;
      }
      kept.write(source);
    }

    if (transformMember != null) return kept.toString();
    final newline = _source.contains('\r\n') ? '\r\n' : '\n';
    final body = kept.toString();
    final next = StringBuffer();
    for (final entry in topLevel.entries) {
      if (entry.value != null) {
        next.write('${entry.key} = ${entry.value}$newline');
      }
    }
    if (body.trim().isNotEmpty) next.write(body);
    if (section != null) {
      if (body.trim().isNotEmpty && !body.endsWith('\n')) next.write(newline);
      next.write(section.replaceAll('\n', newline));
      next.write(newline);
    }
    final output = next.toString();
    final checked = CodexToml.parse(output);
    if (checked.contains(group, name) != (section != null)) {
      throw const FormatException('Cannot edit an inline Codex section');
    }
    return output;
  }
}
