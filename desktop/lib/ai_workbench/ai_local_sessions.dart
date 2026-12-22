import 'dart:convert';
import 'dart:io';

/// Read-only metadata extracted from a local native CLI session file ONLY when
/// the user explicitly opts in to local session indexing. Raw bodies are never
/// persisted or sent over the network.
class AiLocalSessionEntry {
  const AiLocalSessionEntry({
    required this.client,
    required this.sessionId,
    required this.title,
    required this.projectName,
    required this.updatedAtMs,
    required this.filePath,
  });

  final String client;
  final String sessionId;
  final String title;
  final String projectName;
  final int updatedAtMs;
  final String filePath;
}

String _readBoundedHead(
  File file, {
  int maxBytes = 64 * 1024,
  bool tail = false,
}) {
  RandomAccessFile? raf;
  try {
    raf = file.openSync();
    final len = raf.lengthSync();
    final toRead = len < maxBytes ? len : maxBytes;
    if (toRead <= 0) return '';
    if (tail) raf.setPositionSync(len - toRead);
    final bytes = raf.readSync(toRead);
    return utf8.decode(bytes, allowMalformed: true);
  } catch (_) {
    return '';
  } finally {
    try {
      raf?.closeSync();
    } catch (_) {}
  }
}

final _idOnly = RegExp(
  r'^(?:rollout-.*-)?[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$|^ses_[a-z0-9]+$',
  caseSensitive: false,
);
final _context = RegExp(
  r'<(environment_context|permissions instructions|app-context|system-reminder|local-command-caveat|local-command-stdout|turn_aborted|user_shell_command|ide_opened_file|ide_selection)\b[^>]*>[\s\S]*?</\1>',
  caseSensitive: false,
);
String _cleanSnippet(Object? raw) {
  if (raw is! String) return '';
  var s = raw.trim();
  if (s.startsWith('# AGENTS.md instructions') ||
      s.startsWith('<INSTRUCTIONS>')) {
    return '';
  }
  s = s.replaceAll(_context, ' ').trim();
  final marker = RegExp(
    r'^#{1,4}\s*My request(?: for Codex)?\s*:\s*',
    multiLine: true,
    caseSensitive: false,
  ).firstMatch(s);
  if (marker != null) s = s.substring(marker.end).trim();
  if (s.startsWith('<') ||
      s.startsWith('# Files mentioned') ||
      s.startsWith('# Context from my IDE') ||
      _idOnly.hasMatch(s)) {
    return '';
  }
  final line = s.replaceAll(RegExp(r'\s+'), ' ').trim();
  return line.length <= 100
      ? line
      : '${String.fromCharCodes(line.runes.take(99))}…';
}

// Codex appends renames to this file. Follow the last usable name per ID.
// Reference: yetone/magpie internal/sessions/codex_titles.go @ 3b79fa0 (MIT).
Map<String, String> _codexTitles(Directory dir) {
  final file = File('${dir.path}${Platform.pathSeparator}session_index.jsonl');
  final titles = <String, String>{};
  if (FileSystemEntity.typeSync(file.path, followLinks: false) !=
      FileSystemEntityType.file) {
    return titles;
  }
  final raw = _readBoundedHead(file, maxBytes: 8 << 20, tail: true);
  for (final line in const LineSplitter().convert(raw)) {
    try {
      final row = jsonDecode(line);
      if (row is! Map || row['id'] is! String) continue;
      final title = _cleanSnippet(row['thread_name']);
      if (title.isNotEmpty && title != row['id']) {
        titles[(row['id'] as String).toLowerCase()] = title;
      }
    } on FormatException {
      continue;
    }
  }
  return titles;
}

String _baseName(String path) {
  final clean = path.replaceAll('\\', '/').replaceFirst(RegExp(r'/+$'), '');
  if (clean.isEmpty) return '';
  final idx = clean.lastIndexOf('/');
  return idx >= 0 ? clean.substring(idx + 1) : clean;
}

String _extractText(Object? content) {
  if (content is String) return content;
  if (content is List) {
    final buf = StringBuffer();
    for (final item in content) {
      if (item is Map &&
          (item['type'] == null ||
              item['type'] == 'text' ||
              item['type'] == 'input_text')) {
        final t = item['text'];
        if (t is String && t.trim().isNotEmpty) {
          if (buf.isNotEmpty) buf.write(' ');
          buf.write(t.trim());
        }
      }
    }
    return buf.toString();
  }
  return '';
}

/// Scans standard local CLI session folders (Codex, Claude Code, OpenCode) in
/// read-only bounded mode. Never invoked unless the user opts in.
List<AiLocalSessionEntry> scanLocalNativeSessions({
  Directory? homeDirectoryOverride,
  String query = '',
  int maxFiles = 200,
  String untitled = 'Untitled session',
}) {
  final home =
      homeDirectoryOverride?.path ??
      Platform.environment['USERPROFILE'] ??
      Platform.environment['HOME'] ??
      '';
  if (home.isEmpty) return const [];
  final sep = Platform.pathSeparator;
  final root = home.endsWith('/') || home.endsWith('\\')
      ? home.substring(0, home.length - 1)
      : home;

  final results = <AiLocalSessionEntry>[];
  if (maxFiles <= 0) return const [];
  final codex = Directory('$root$sep.codex');
  final names = _codexTitles(codex);
  final seen = <(String, String)>{};
  final candidates = <({File file, String client, int time})>[];
  void add(Directory dir, String client, String ext) {
    if (!dir.existsSync()) return;
    try {
      for (final entry in dir.listSync(recursive: true, followLinks: false)) {
        if (entry is! File || !entry.path.endsWith(ext)) continue;
        final stat = entry.statSync();
        if (stat.size > 0) {
          candidates.add((
            file: entry,
            client: client,
            time: stat.modified.millisecondsSinceEpoch,
          ));
        }
      }
    } on FileSystemException {
      return;
    }
  }

  add(Directory('${codex.path}${sep}sessions'), 'codex', '.jsonl');
  add(Directory('$root$sep.claude${sep}projects'), 'claude-code', '.jsonl');
  add(
    Directory(
      '$root$sep.local${sep}share${sep}opencode${sep}storage${sep}session',
    ),
    'opencode',
    '.json',
  );
  add(
    Directory('$root$sep.config${sep}opencode${sep}sessions'),
    'opencode',
    '.json',
  );
  candidates.sort((a, b) => b.time.compareTo(a.time));
  for (final entry in candidates.take(maxFiles)) {
    final entity = entry.file;
    final client = entry.client;
    var updated = entry.time;
    var cwd = '';
    var id = _baseName(entity.path).replaceFirst(RegExp(r'\.jsonl?$'), '');
    if (id.length >= 36 && _idOnly.hasMatch(id)) {
      id = id.substring(id.length - 36);
    }
    var title = '';
    var first = '';
    if (client == 'opencode') {
      try {
        final obj = jsonDecode(_readBoundedHead(entity));
        if (obj is! Map || obj['id'] is! String) continue;
        id = obj['id'];
        title = _cleanSnippet(obj['title']);
        if (obj['directory'] is String) cwd = obj['directory'];
        if (obj['time'] case {'updated': num t}) updated = t.toInt();
      } on FormatException {
        continue;
      }
    } else {
      final codexClient = client == 'codex';
      void scan(String raw) {
        for (final line in const LineSplitter().convert(raw)) {
          if (line.isEmpty) continue;
          try {
            final row = jsonDecode(line);
            if (row is! Map) continue;
            final payload = row['payload'];
            if (row['type'] == 'session_meta' && payload is Map) {
              if (payload['id'] is String && payload['id'] != '') {
                id = payload['id'];
              }
              if (payload['cwd'] is String) cwd = payload['cwd'];
            }
            if (row['sessionId'] is String && row['sessionId'] != '') {
              id = row['sessionId'];
            }
            if (cwd.isEmpty && row['cwd'] is String) cwd = row['cwd'];
            if (codexClient) {
              title = names[id.toLowerCase()] ?? '';
              if (title.isNotEmpty && cwd.isNotEmpty) break;
            } else if (row['type'] == 'custom-title') {
              final name = _cleanSnippet(row['customTitle']);
              if (name.isNotEmpty) title = name;
            }
            if (first.isNotEmpty || row['isMeta'] == true) continue;
            final value = switch (row) {
              {
                'type': 'event_msg',
                'payload': {'type': 'user_message', 'message': final message},
              } =>
                message,
              {
                'type': 'response_item',
                'payload': {'role': 'user', 'content': final content},
              } =>
                content,
              {'type': 'user', 'message': {'content': final content}} =>
                content,
              {'role': 'user', 'content': final content} => content,
              _ => null,
            };
            if (value != null) first = _cleanSnippet(_extractText(value));
            if (codexClient && first.isNotEmpty && cwd.isNotEmpty) break;
          } on FormatException {
            continue;
          }
        }
      }

      final head = _readBoundedHead(entity, maxBytes: 256 << 10);
      if (head.isEmpty) continue;
      scan(head);
      if ((!codexClient || title.isEmpty && first.isEmpty) &&
          entity.statSync().size > 256 << 10) {
        scan(_readBoundedHead(entity, maxBytes: 64 << 10, tail: true));
      }
    }
    if (id.isEmpty || !seen.add((client, id))) continue;
    if (title.isEmpty || title == id) title = first;
    if (title.isEmpty || title == id) title = untitled;
    results.add(
      AiLocalSessionEntry(
        client: client,
        sessionId: id,
        title: title,
        projectName: _baseName(cwd),
        updatedAtMs: updated,
        filePath: entity.path,
      ),
    );
  }
  results.sort((a, b) => b.updatedAtMs.compareTo(a.updatedAtMs));

  return filterLocalSessions(results, query);
}

List<AiLocalSessionEntry> filterLocalSessions(
  List<AiLocalSessionEntry> results,
  String query,
) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return results;
  return results
      .where(
        (e) =>
            e.title.toLowerCase().contains(q) ||
            e.projectName.toLowerCase().contains(q) ||
            e.sessionId.toLowerCase().contains(q) ||
            e.client.toLowerCase().contains(q),
      )
      .toList();
}
