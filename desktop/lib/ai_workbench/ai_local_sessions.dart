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

String _readBoundedHead(File file, {int maxBytes = 64 * 1024}) {
  RandomAccessFile? raf;
  try {
    raf = file.openSync();
    final len = raf.lengthSync();
    final toRead = len < maxBytes ? len : maxBytes;
    if (toRead <= 0) return '';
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

String _cleanSnippet(String raw) {
  final singleLine = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (singleLine.length <= 100) return singleLine;
  return '${singleLine.substring(0, 99)}…';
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
      if (item is Map) {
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
}) {
  final home = homeDirectoryOverride?.path ??
      Platform.environment['USERPROFILE'] ??
      Platform.environment['HOME'] ??
      '';
  if (home.isEmpty) return const [];
  final sep = Platform.pathSeparator;
  final root = home.endsWith('/') || home.endsWith('\\')
      ? home.substring(0, home.length - 1)
      : home;

  final results = <AiLocalSessionEntry>[];
  var scanned = 0;

  void collectJsonl(Directory dir, String client) {
    if (!dir.existsSync() || scanned >= maxFiles) return;
    try {
      for (final entity in dir.listSync(recursive: true, followLinks: false)) {
        if (scanned >= maxFiles) break;
        if (entity is! File || !entity.path.endsWith('.jsonl')) continue;
        scanned++;
        final head = _readBoundedHead(entity);
        if (head.isEmpty) continue;
        final mtime = entity.statSync().modified.millisecondsSinceEpoch;
        var sessionId = _baseName(entity.path).replaceFirst('.jsonl', '');
        var cwd = '';
        var title = '';
        for (final line in const LineSplitter().convert(head)) {
          if (line.trim().isEmpty) continue;
          try {
            final obj = jsonDecode(line);
            if (obj is! Map) continue;
            if (obj['type'] == 'session_meta' && obj['payload'] is Map) {
              final p = obj['payload'] as Map;
              if (p['id'] is String && (p['id'] as String).isNotEmpty) {
                sessionId = p['id'] as String;
              }
              if (p['cwd'] is String && cwd.isEmpty) cwd = p['cwd'] as String;
            }
            if (obj['cwd'] is String && cwd.isEmpty) {
              cwd = obj['cwd'] as String;
            }
            if (obj['sessionId'] is String &&
                (obj['sessionId'] as String).isNotEmpty) {
              sessionId = obj['sessionId'] as String;
            }
            if (title.isEmpty) {
              // Codex response_item or Claude user message
              if (obj['type'] == 'user' && obj['message'] is Map) {
                final txt = _extractText((obj['message'] as Map)['content']);
                if (txt.isNotEmpty) title = _cleanSnippet(txt);
              } else if (obj['type'] == 'response_item' &&
                  obj['payload'] is Map) {
                final p = obj['payload'] as Map;
                if (p['role'] == 'user') {
                  final txt = _extractText(p['content']);
                  if (txt.isNotEmpty) title = _cleanSnippet(txt);
                }
              } else if (obj['role'] == 'user') {
                final txt = _extractText(obj['content']);
                if (txt.isNotEmpty) title = _cleanSnippet(txt);
              }
            }
            if (title.isNotEmpty && cwd.isNotEmpty) break;
          } catch (_) {
            continue;
          }
        }
        results.add(
          AiLocalSessionEntry(
            client: client,
            sessionId: sessionId,
            title: title.isEmpty ? sessionId : title,
            projectName: _baseName(cwd),
            updatedAtMs: mtime,
            filePath: entity.path,
          ),
        );
      }
    } catch (_) {}
  }

  void collectOpenCode(Directory dir) {
    if (!dir.existsSync() || scanned >= maxFiles) return;
    try {
      for (final entity in dir.listSync(recursive: true, followLinks: false)) {
        if (scanned >= maxFiles) break;
        if (entity is! File || !entity.path.endsWith('.json')) continue;
        scanned++;
        final raw = _readBoundedHead(entity, maxBytes: 32 * 1024);
        if (raw.isEmpty) continue;
        try {
          final obj = jsonDecode(raw);
          if (obj is! Map) continue;
          final id = (obj['id'] as String? ?? '').trim();
          if (id.isEmpty) continue;
          final title = _cleanSnippet((obj['title'] as String? ?? '').trim());
          final dirPath = (obj['directory'] as String? ?? '').trim();
          final timeMap = obj['time'] is Map ? obj['time'] as Map : const {};
          final updated = (timeMap['updated'] as num?)?.toInt() ??
              entity.statSync().modified.millisecondsSinceEpoch;
          results.add(
            AiLocalSessionEntry(
              client: 'opencode',
              sessionId: id,
              title: title.isEmpty ? id : title,
              projectName: _baseName(dirPath),
              updatedAtMs: updated,
              filePath: entity.path,
            ),
          );
        } catch (_) {}
      }
    } catch (_) {}
  }

  collectJsonl(Directory('$root$sep.codex${sep}sessions'), 'codex');
  collectJsonl(Directory('$root$sep.claude${sep}projects'), 'claude-code');
  collectOpenCode(
    Directory(
      '$root$sep.local${sep}share${sep}opencode${sep}storage${sep}session',
    ),
  );
  collectOpenCode(Directory('$root$sep.config${sep}opencode${sep}sessions'));

  results.sort((a, b) => b.updatedAtMs.compareTo(a.updatedAtMs));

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
