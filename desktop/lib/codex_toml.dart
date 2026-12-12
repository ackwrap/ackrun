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
    bool ignoreBlankLines = false,
  }) {
    final kept = StringBuffer();
    final newline = _source.contains('\r\n') ? '\r\n' : '\n';
    final missing = Map.of(topLevel)
      ..removeWhere((key, _) => values.containsKey(key));
    int? rootEnd;
    var inserted = false;
    var table = const <String>[];
    final pendingTrivia = StringBuffer();
    bool isManagedTable(List<String> parts) =>
        parts.length >= 2 && parts[0] == group && parts[1] == name;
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
      // Legacy profile writes re-spaced root keys and tables. Ignore only
      // blank expressions during comparison, never lines inside a string.
      if (ignoreBlankLines && expression == null && source.trim().isEmpty) {
        continue;
      }
      if (expression == null && transformMember == null && isManagedTable(table)) {
        // Hold comments/blanks inside the managed table until we see whether
        // they belong to the next unrelated table or to the managed section.
        pendingTrivia.write(source);
        continue;
      }
      if (expression is TomlTable) {
        final nextTable = [for (final part in expression.name.parts) part.name];
        if (pendingTrivia.isNotEmpty) {
          if (!isManagedTable(nextTable)) {
            kept.write(pendingTrivia);
          }
          pendingTrivia.clear();
        }
        rootEnd ??= kept.length;
        table = nextTable;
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
        pendingTrivia.clear();
        if (transformMember != null) {
          kept.write(transformMember(source));
        } else if (section != null && !inserted && expression is TomlTable) {
          // Keep the table beside its surrounding comments. A dotted key
          // cannot be replaced here: a header would capture later root keys.
          kept.write(section.replaceAll('\n', newline));
          kept.write(newline);
          inserted = true;
        }
        continue;
      }
      if (expression is TomlKeyValuePair &&
          path.length == 1 &&
          topLevel.containsKey(path.single)) {
        final value = topLevel[path.single];
        if (value != null) kept.write('${path.single} = $value$newline');
        rootEnd = kept.length;
        continue;
      }
      kept.write(source);
      if (table.isEmpty && expression is TomlKeyValuePair) {
        rootEnd = kept.length;
      }
    }

    // A commented-out section at EOF has no following header to flush it.
    kept.write(pendingTrivia);
    if (transformMember != null) return kept.toString();
    final body = kept.toString();
    final next = StringBuffer();
    final insertion = rootEnd ?? body.length;
    next.write(body.substring(0, insertion));
    if (missing.values.any((value) => value != null)) {
      if (insertion > 0 && body[insertion - 1] != '\n') next.write(newline);
      for (final entry in missing.entries) {
        if (entry.value != null) {
          next.write('${entry.key} = ${entry.value}$newline');
        }
      }
    }
    next.write(body.substring(insertion));
    if (section != null && !inserted) {
      if (next.isNotEmpty && !next.toString().endsWith('\n')) {
        next.write(newline);
      }
      next.write(section.replaceAll('\n', newline));
      next.write(newline);
    }
    final output = next.toString();
    if (output.trim().isEmpty) return '';
    final checked = CodexToml.parse(output);
    if (checked.contains(group, name) != (section != null)) {
      throw const FormatException('Cannot edit an inline Codex section');
    }
    return output;
  }
}
