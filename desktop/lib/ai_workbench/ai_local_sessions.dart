import 'dart:convert';
import 'dart:io';

import 'ai_model_metadata.dart';

typedef LocalModelPrices = ({
  double? input,
  double? output,
  double? read,
  double? write,
});

/// A single cleaned, bounded preview message extracted from a local agent
/// session file. Only kept in memory for local display and never transmitted.
class AiLocalSessionMessage {
  const AiLocalSessionMessage({required this.role, required this.text});

  final String role; // 'user' or 'assistant'
  final String text;
}

/// Read-only metadata & local usage analytics extracted from a native CLI
/// session file ONLY when the user explicitly opts in to local session
/// indexing. Raw bodies are never persisted or sent over the network.
class AiLocalSessionEntry {
  const AiLocalSessionEntry({
    required this.client,
    required this.sessionId,
    required this.title,
    this.hasTitle = true,
    required this.projectName,
    required this.updatedAtMs,
    required this.filePath,
    this.projectPath = '',
    this.gitBranch = '',
    this.model = '',
    this.models = const [],
    this.inputTokens = 0,
    this.outputTokens = 0,
    this.cacheReadTokens = 0,
    this.cacheWriteTokens = 0,
    this.reasoningTokens = 0,
    this.estimatedCostUsd = 0,
    this.costKnown = false,
    this.turns = 0,
    this.toolCalls = 0,
    this.startedAtMs = 0,
    this.previewMessages = const [],
    this.fromBackend = false,
    this.localReport = false,
    this.fileBytes = 0,
    this.sharedStore = false,
    this.metadataOnly = false,
    this.cacheReported = false,
    this.partial = false,
    this.contextWindow = 0,
    this.lastInput = 0,
    this.peakInput = 0,
    this.peakAtMs = 0,
    this.repeatedTools = 0,
    this.compactions = 0,
    this.recentInputs = const [],
    this.usage = const [],
  });

  factory AiLocalSessionEntry.fromJson(
    Map<String, dynamic> map, {
    String untitled = 'Untitled session',
    bool localReport = false,
  }) {
    final rawMsgs = map['preview_messages'] as List? ?? const [];
    final msgs = <AiLocalSessionMessage>[
      for (final m in rawMsgs)
        if (m is Map && (m['text'] as String? ?? '').trim().isNotEmpty)
          AiLocalSessionMessage(
            role: (m['role'] as String? ?? 'assistant').trim(),
            text: (m['text'] as String).trim(),
          ),
    ];
    final title = (map['title'] as String? ?? '').trim();
    return AiLocalSessionEntry(
      client: (map['client'] as String? ?? '').trim(),
      sessionId: (map['session_id'] as String? ?? '').trim(),
      title: title.isEmpty ? untitled : title,
      hasTitle: title.isNotEmpty,
      projectName: (map['project_name'] as String? ?? '').trim(),
      projectPath: (map['project_path'] as String? ?? '').trim(),
      gitBranch: (map['git_branch'] as String? ?? '').trim(),
      model: (map['model'] as String? ?? '').trim(),
      models: List<String>.from(map['models'] ?? const []),
      inputTokens: _intField(map['input_tokens']),
      outputTokens: _intField(map['output_tokens']),
      cacheReadTokens: _intField(map['cache_read_tokens']),
      cacheWriteTokens: _intField(map['cache_write_tokens']),
      reasoningTokens: _intField(map['reasoning_tokens']),
      estimatedCostUsd: (map['estimated_cost_usd'] as num? ?? 0).toDouble(),
      costKnown: map['cost_known'] == true,
      turns: _intField(map['turns']),
      toolCalls: _intField(map['tool_calls']),
      startedAtMs: _timestampField(map['started_at_ms']),
      updatedAtMs: _timestampField(map['updated_at_ms']),
      filePath: (map['file_path'] as String? ?? '').trim(),
      previewMessages: msgs,
      fromBackend: !localReport,
      localReport: localReport,
      fileBytes: _intField(map['file_bytes']),
      partial: map['partial'] == true,
      sharedStore: map['shared_store'] == true,
      metadataOnly: map['metadata_only'] == true,
      cacheReported: map['cache_reported'] == true,
      contextWindow: _intField(map['context_window']),
      lastInput: _intField(map['last_input']),
      peakInput: _intField(map['peak_input']),
      peakAtMs: _timestampField(map['peak_at_ms']),
      repeatedTools: _intField(map['repeated_tools']),
      compactions: _intField(map['compactions']),
      recentInputs: [
        for (final n in map['recent_inputs'] as List? ?? const [])
          if (n is num) n.toInt(),
      ],
      usage: [
        for (final point in map['usage'] as List? ?? const [])
          if (point is Map)
            AiLocalSessionEntry.fromJson({
              'client': map['client'],
              'session_id': map['session_id'],
              'project_name': map['project_name'],
              'project_path': map['project_path'],
              'git_branch': map['git_branch'],
              // OpenCode remainders and agy checkpoints can lack a model.
              if (map['client'] != 'opencode' && map['client'] != 'agy')
                'model': map['model'],
              ...Map<String, dynamic>.from(point),
              'updated_at_ms': point['at_ms'],
              'usage': null,
            }, localReport: localReport),
      ],
    );
  }

  final String client;
  final String sessionId;
  final String title;
  final bool hasTitle;
  final String projectName;
  final int updatedAtMs;
  final String filePath;
  final String projectPath;
  final String gitBranch;
  final String model;
  final List<String> models;
  final int inputTokens;
  final int outputTokens;
  final int cacheReadTokens;
  final int cacheWriteTokens;
  final int reasoningTokens;
  final double estimatedCostUsd;
  final bool costKnown;
  final int turns;
  final int toolCalls;
  final int startedAtMs;
  final List<AiLocalSessionMessage> previewMessages;
  final bool fromBackend;
  final bool localReport;
  final int fileBytes,
      contextWindow,
      lastInput,
      peakInput,
      peakAtMs,
      repeatedTools,
      compactions;
  final bool sharedStore, partial, metadataOnly, cacheReported;
  final List<int> recentInputs;
  // Only model/day counter slices. No preview text is duplicated.
  final List<AiLocalSessionEntry> usage;
  int? get contextPercent => contextWindow > 0 && lastInput > 0
      ? (lastInput * 100 / contextWindow).round()
      : null;
  String get identity => '$client\u0000$sessionId';

  int get totalTokens =>
      inputTokens + outputTokens + cacheReadTokens + cacheWriteTokens;

  // Apply the reviewed catalog to each model/day slice. Retain source costs
  // when the store reports a charge or the catalog is incomplete.
  AiLocalSessionEntry priced(Map<String, LocalModelPrices?> rates) {
    if (rates.isEmpty || (sharedStore && costKnown)) return this;
    var cost = 0.0;
    final slices = <AiLocalSessionEntry>[];
    if (usage.isNotEmpty) {
      var changed = false;
      for (final point in usage) {
        final next = point.priced(rates);
        changed |= !identical(next, point);
        slices.add(next);
        if (next.costKnown) cost += next.estimatedCostUsd;
      }
      if (!changed) return this;
    } else {
      final rate = rates[model];
      if (rate == null ||
          totalTokens == 0 ||
          models.length > 1 ||
          (inputTokens > 0 && rate.input == null) ||
          (outputTokens > 0 && rate.output == null) ||
          (cacheReadTokens > 0 && rate.read == null) ||
          (cacheWriteTokens > 0 && rate.write == null)) {
        return this;
      }
      cost =
          (inputTokens * (rate.input ?? 0) +
              outputTokens * (rate.output ?? 0) +
              cacheReadTokens * (rate.read ?? 0) +
              cacheWriteTokens * (rate.write ?? 0)) /
          1e6;
    }
    return AiLocalSessionEntry(
      client: client,
      sessionId: sessionId,
      title: title,
      hasTitle: hasTitle,
      projectName: projectName,
      updatedAtMs: updatedAtMs,
      filePath: filePath,
      projectPath: projectPath,
      gitBranch: gitBranch,
      model: model,
      models: models,
      inputTokens: inputTokens,
      outputTokens: outputTokens,
      cacheReadTokens: cacheReadTokens,
      cacheWriteTokens: cacheWriteTokens,
      reasoningTokens: reasoningTokens,
      estimatedCostUsd: cost,
      costKnown: true,
      turns: turns,
      toolCalls: toolCalls,
      startedAtMs: startedAtMs,
      previewMessages: previewMessages,
      fromBackend: fromBackend,
      localReport: localReport,
      fileBytes: fileBytes,
      sharedStore: sharedStore,
      metadataOnly: metadataOnly,
      cacheReported: cacheReported,
      partial: partial,
      contextWindow: contextWindow,
      lastInput: lastInput,
      peakInput: peakInput,
      peakAtMs: peakAtMs,
      repeatedTools: repeatedTools,
      compactions: compactions,
      recentInputs: recentInputs,
      usage: slices,
    );
  }
}

class AiLocalUsageBucket {
  const AiLocalUsageBucket({
    required this.key,
    required this.label,
    this.secondary = '',
    required this.members,
    required this.turns,
    required this.toolCalls,
    required this.inputTokens,
    required this.outputTokens,
    required this.cacheReadTokens,
    required this.cacheWriteTokens,
    required this.reasoningTokens,
    required this.costUsd,
    required this.lastUpdatedMs,
  });

  final String key;
  final String label;
  final String secondary;
  final Set<AiLocalSessionEntry> members;
  int get sessions => members.length;
  final int turns;
  final int toolCalls;
  final int inputTokens;
  final int outputTokens;
  final int cacheReadTokens;
  final int cacheWriteTokens;
  final int reasoningTokens;
  final double costUsd;
  final int lastUpdatedMs;

  int get totalTokens =>
      inputTokens + outputTokens + cacheReadTokens + cacheWriteTokens;
}

class AiLocalUsageDay {
  const AiLocalUsageDay({
    required this.day,
    required this.sessions,
    required this.inputTokens,
    required this.outputTokens,
    required this.cacheReadTokens,
    required this.cacheWriteTokens,
    required this.costUsd,
  });

  final String day;
  final int sessions;
  final int inputTokens;
  final int outputTokens;
  final int cacheReadTokens;
  final int cacheWriteTokens;
  final double costUsd;

  int get totalTokens =>
      inputTokens + outputTokens + cacheReadTokens + cacheWriteTokens;
}

class AiLocalUsageSummary {
  const AiLocalUsageSummary({
    required this.sessions,
    required this.activeProjects,
    required this.activeBranches,
    required this.turns,
    required this.toolCalls,
    required this.inputTokens,
    required this.outputTokens,
    required this.cacheReadTokens,
    required this.cacheWriteTokens,
    required this.reasoningTokens,
    required this.estimatedCostUsd,
    required this.pricedSessions,
    this.undatedTokens = 0,
    required this.byClient,
    required this.byProject,
    required this.byBranch,
    required this.byModel,
    this.byDate = const [],
    required this.days,
  });

  final int sessions;
  final int activeProjects;
  final int activeBranches;
  final int turns;
  final int toolCalls;
  final int inputTokens;
  final int outputTokens;
  final int cacheReadTokens;
  final int cacheWriteTokens;
  final int reasoningTokens;
  final double estimatedCostUsd;
  final int pricedSessions;
  final int undatedTokens;
  final List<AiLocalUsageBucket> byClient;
  final List<AiLocalUsageBucket> byProject;
  final List<AiLocalUsageBucket> byBranch;
  final List<AiLocalUsageBucket> byModel;
  final List<AiLocalUsageBucket> byDate;
  final List<AiLocalUsageDay> days;

  int get totalTokens =>
      inputTokens + outputTokens + cacheReadTokens + cacheWriteTokens;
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

String _cleanSnippet(Object? raw, {int maxChars = 100}) {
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
  return line.length <= maxChars
      ? line
      : '${String.fromCharCodes(line.runes.take(maxChars - 1))}…';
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
              item['type'] == 'input_text' ||
              item['type'] == 'output_text')) {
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

int _intField(Object? v) {
  if (v is int) return v < 0 ? 0 : v;
  if (v is num) {
    final i = v.toInt();
    return i < 0 ? 0 : i;
  }
  return 0;
}

// Invalid millisecond values must not break the entire local report.
int _timestampField(Object? raw) {
  if (raw is! num || !raw.isFinite || raw <= 0 || raw > 8640000000000000) {
    return 0;
  }
  return raw.toInt();
}

int _parseTimestampMs(Object? raw) {
  if (raw is num) {
    final v = _timestampField(raw);
    return v > 1000000000000 ? v : v * 1000;
  }
  if (raw is String && raw.trim().isNotEmpty) {
    final dt = DateTime.tryParse(raw.trim());
    if (dt != null) return dt.millisecondsSinceEpoch;
  }
  return 0;
}

/// Read-only `.git/HEAD` branch lookup walking up at most 4 parent levels.
/// Never spawns a git subprocess.
String _readGitBranchForDir(String dirPath, Map<String, String> cache) {
  final key = dirPath.trim();
  if (key.isEmpty || key.startsWith(r'\\') || key.startsWith('//')) return '';
  final cached = cache[key];
  if (cached != null) return cached;

  var branch = '';
  try {
    var current = Directory(key);
    for (var depth = 0; depth < 4; depth++) {
      if (!current.existsSync()) break;
      final dotGitPath = '${current.path}${Platform.pathSeparator}.git';
      final entityType = FileSystemEntity.typeSync(
        dotGitPath,
        followLinks: false,
      );
      File? headFile;
      if (entityType == FileSystemEntityType.directory) {
        headFile = File('$dotGitPath${Platform.pathSeparator}HEAD');
      } else if (entityType == FileSystemEntityType.file) {
        final pointer = _readBoundedHead(File(dotGitPath), maxBytes: 1024);
        final match = RegExp(
          r'^gitdir:\s*(.+)$',
          multiLine: true,
        ).firstMatch(pointer);
        if (match != null) {
          final target = match.group(1)!.trim();
          if (target.startsWith(r'\\') || target.startsWith('//')) break;
          final resolved =
              target.startsWith('/') ||
                  RegExp(r'^[a-zA-Z]:[\\/]').hasMatch(target)
              ? target
              : '${current.path}${Platform.pathSeparator}$target';
          headFile = File('$resolved${Platform.pathSeparator}HEAD');
        }
      }
      if (headFile != null && headFile.existsSync()) {
        final head = _readBoundedHead(headFile, maxBytes: 256).trim();
        if (head.startsWith('ref:')) {
          final ref = head.substring(4).trim();
          branch = ref.startsWith('refs/heads/')
              ? ref.substring('refs/heads/'.length)
              : ref;
        } else if (head.length >= 7) {
          branch = head.substring(0, 7);
        }
        break;
      }
      final parent = current.parent;
      if (parent.path == current.path) break;
      current = parent;
    }
  } catch (_) {
    branch = '';
  }
  cache[key] = branch;
  return branch;
}

void _appendPreview(
  List<AiLocalSessionMessage> target,
  String role,
  String snippet, {
  int maxCount = 6,
}) {
  if (snippet.isEmpty) return;
  if (target.isNotEmpty &&
      target.last.role == role &&
      target.last.text == snippet) {
    return;
  }
  if (target.length < maxCount) {
    target.add(AiLocalSessionMessage(role: role, text: snippet));
  } else if (maxCount >= 4) {
    // Keep the first 2 messages (opening intent) and slide the tail window.
    target.removeAt(2);
    target.add(AiLocalSessionMessage(role: role, text: snippet));
  }
}

class _TokenAccumulator {
  int input = 0;
  int output = 0;
  int cacheRead = 0;
  int cacheWrite = 0;
  int reasoning = 0;
  double knownCost = 0;
  bool hasKnownCost = false;
}

class _MessageUsage {
  int input = 0;
  int output = 0;
  int cacheRead = 0;
  int cacheWrite = 0;
  String model = '';
}

/// Bounded fallback for plain-text logs. The installed reader handles
/// compressed rollouts and SQLite. Only invoked when the user opts in.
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
  final branchCache = <String, String>{};
  final candidates = <({File file, String client, int time, int size})>[];

  void add(
    Directory dir,
    String client,
    String ext, {
    bool Function(File)? predicate,
  }) {
    if (!dir.existsSync()) return;
    try {
      for (final entry in dir.listSync(recursive: true, followLinks: false)) {
        if (entry is! File || !entry.path.endsWith(ext)) continue;
        if (predicate != null && !predicate(entry)) continue;
        final stat = entry.statSync();
        if (stat.size > 0) {
          candidates.add((
            file: entry,
            client: client,
            time: stat.modified.millisecondsSinceEpoch,
            size: stat.size,
          ));
        }
      }
    } on FileSystemException {
      return;
    }
  }

  add(Directory('${codex.path}${sep}sessions'), 'codex', '.jsonl');
  String source(String key, String fallback) {
    final override = homeDirectoryOverride == null
        ? Platform.environment[key]
        : null;
    return override != null && Directory(override).isAbsolute
        ? override
        : '$root$sep$fallback';
  }

  final claude = source('CLAUDE_CONFIG_DIR', '.claude');
  final cursor = source('CURSOR_DATA_DIR', '.cursor');
  final grok = Directory('${source("GROK_HOME", ".grok")}${sep}sessions');
  add(
    grok,
    'grok',
    'updates.jsonl',
    predicate: (f) =>
        _baseName(f.path) == 'updates.jsonl' &&
        f.parent.parent.parent.path == grok.path,
  );
  add(Directory('$claude${sep}projects'), 'claude-code', '.jsonl');
  add(
    Directory('$cursor${sep}projects'),
    'cursor-ide',
    '.jsonl',
    predicate: (file) => _cursorTranscript(file) != null,
  );
  add(
    Directory('$root$sep.gemini${sep}tmp'),
    'gemini-cli',
    '.json',
    predicate: (f) {
      final normalized = f.path.replaceAll('\\', '/');
      return normalized.contains('/chats/') &&
          _baseName(normalized).startsWith('session-');
    },
  );

  // Modern Antigravity CLI transcripts (~/.gemini/antigravity-cli/brain/<id>/.system_generated/logs/transcript.jsonl)
  final agyBrainDir = Directory(
    '$root$sep.gemini${sep}antigravity-cli${sep}brain',
  );
  if (agyBrainDir.existsSync()) {
    try {
      for (final sub in agyBrainDir.listSync(followLinks: false)) {
        if (sub is! Directory) continue;
        final logs = '${sub.path}$sep.system_generated${sep}logs$sep';
        final full = File('${logs}transcript_full.jsonl');
        final transcript = full.existsSync() && full.lengthSync() > 0
            ? full
            : File('${logs}transcript.jsonl');
        if (transcript.existsSync()) {
          final stat = transcript.statSync();
          if (stat.size > 0) {
            candidates.add((
              file: transcript,
              client: 'agy',
              time: stat.modified.millisecondsSinceEpoch,
              size: stat.size,
            ));
          }
        }
      }
    } on FileSystemException {
      // Ignore unreadable brain directory.
    }
  }

  candidates.sort((a, b) => b.time.compareTo(a.time));

  for (final entry in candidates.take(maxFiles)) {
    final parsed = _parseSessionFile(
      file: entry.file,
      client: entry.client,
      fileTimeMs: entry.time,
      fileSize: entry.size,
      codexTitles: names,
      branchCache: branchCache,
      untitled: untitled,
      maxPreviewMessages: 6,
    );
    if (parsed == null) continue;
    if (!seen.add((parsed.client, parsed.sessionId))) continue;
    results.add(parsed);
  }
  results.sort((a, b) => b.updatedAtMs.compareTo(a.updatedAtMs));

  return filterLocalSessions(results, query);
}

/// On-demand bounded reader for a single local session file when the user
/// opens the preview modal. Returns a fuller list of cleaned conversation
/// snippets without persisting or uploading anything.
List<AiLocalSessionMessage> loadLocalSessionPreview(
  AiLocalSessionEntry entry, {
  int maxMessages = 18,
}) {
  final file = File(entry.filePath);
  if (!file.existsSync()) return entry.previewMessages;
  final stat = file.statSync();
  if (stat.size <= 0) return entry.previewMessages;
  final parsed = _parseSessionFile(
    file: file,
    client: entry.client,
    fileTimeMs: entry.updatedAtMs,
    fileSize: stat.size,
    codexTitles: const {},
    branchCache: {},
    untitled: entry.title,
    maxPreviewMessages: maxMessages,
    previewMaxChars: 360,
  );
  if (parsed == null || parsed.previewMessages.isEmpty) {
    return entry.previewMessages;
  }
  return parsed.previewMessages;
}

({String id, String project})? _cursorTranscript(File file) {
  final parts = file.path.replaceAll('\\', '/').split('/');
  final pos = parts.lastIndexOf('agent-transcripts');
  if (pos < 2 || parts[pos - 2] != 'projects') return null;
  final id = parts.last.replaceFirst(RegExp(r'\.jsonl$'), '');
  final key = switch (parts.sublist(pos + 1)) {
    [_] => id,
    [final folder, _] when folder == id => id,
    [final parent, 'subagents', _] => '$parent/$id',
    _ => '',
  };
  return key.isEmpty ? null : (id: key, project: parts[pos - 1]);
}

final _cursorQuery = RegExp(r'<user_query>(.*?)</user_query>', dotAll: true);
final _cursorContext = RegExp(
  r'<(user_info|rules|project_layout|agent_skills|agent_transcripts|attached_files|git_status|system_reminder|open_and_recently_viewed_files)\b[^>]*>.*?</\1>',
  dotAll: true,
);

AiLocalSessionEntry? _parseSessionFile({
  required File file,
  required String client,
  required int fileTimeMs,
  required int fileSize,
  required Map<String, String> codexTitles,
  required Map<String, String> branchCache,
  required String untitled,
  required int maxPreviewMessages,
  int previewMaxChars = 180,
}) {
  var updated = fileTimeMs;
  var started = 0;
  var cwd = '';
  var gitBranch = '';
  var id = _baseName(file.path).replaceFirst(RegExp(r'\.jsonl?$'), '');
  final stem = id;
  final cursor = client == 'cursor-ide' ? _cursorTranscript(file) : null;
  if (id.length >= 36 && _idOnly.hasMatch(id)) {
    id = id.substring(id.length - 36);
  }
  var title = '';
  var first = '';
  final models = <String>{};
  var lastModel = '';
  final tokens = _TokenAccumulator();
  final usage = <AiLocalSessionEntry>[];
  var reportedCache = false;
  var turns = 0;
  var toolCalls = 0;
  final preview = <AiLocalSessionMessage>[];
  final recent = <int>[];
  var window = 0, peak = 0, compactions = 0;
  void sample(int n) {
    if (n <= 0) return;
    if (n > peak) peak = n;
    recent.add(n);
    if (recent.length > 5) recent.removeAt(0);
  }

  void compact() {
    compactions++;
    window = 0;
    recent.clear();
  }

  void recordModel(Object? raw) {
    if (raw is! String) return;
    final m = raw.trim();
    if (m.isEmpty || m.startsWith('<')) return;
    if (lastModel.isNotEmpty && m != lastModel) {
      window = 0;
      recent.clear();
    }
    lastModel = m;
    models.add(m);
  }

  if (client == 'grok') {
    // Bounded fallback for unpackaged builds. Same layout as the desktop
    // index reader. Adapted from yetone/magpie 2fbf85d, internal/sessions/grok.go
    // (MIT, © 2026 yetone, backend/internal/ai/gateway/AI-Gateway-LICENSE.txt).
    Map object(Object? v) => v is Map ? v : const {};
    String string(Object? v) => v is String ? v : '';
    final sidecar = File('${file.parent.path}/summary.json');
    Map summary = const {};
    if (FileSystemEntity.typeSync(sidecar.path, followLinks: false) ==
        FileSystemEntityType.file) {
      try {
        summary = object(
          jsonDecode(_readBoundedHead(sidecar, maxBytes: 1 << 20)),
        );
      } on FormatException {
        // A title may still be in progress.
      }
    }
    final info = object(summary['info']);
    id = string(info['id']);
    if (id.isEmpty) id = _baseName(file.parent.path);
    cwd = string(info['cwd']);
    if (cwd.isEmpty) {
      try {
        cwd = Uri.decodeComponent(_baseName(file.parent.parent.path));
      } on ArgumentError {
        cwd = '';
      } on FormatException {
        cwd = '';
      }
    }
    recordModel(summary['current_model_id']);
    title = _cleanSnippet(summary['generated_title']);
    if (title.isEmpty) title = _cleanSnippet(summary['session_summary']);
    started = _parseTimestampMs(summary['created_at']);
    final since = string(summary['parent_session_id']).isEmpty
        ? 0
        : started ~/ 1000 * 1000;
    updated = 0;
    void point(
      int time,
      String name, {
      int input = 0,
      int output = 0,
      int read = 0,
      int write = 0,
      int prompts = 0,
      int tools = 0,
    }) {
      usage.add(
        AiLocalSessionEntry(
          client: client,
          sessionId: id,
          title: '',
          filePath: file.path,
          projectName: _baseName(cwd),
          projectPath: cwd,
          updatedAtMs: time,
          model: name,
          inputTokens: input,
          outputTokens: output,
          cacheReadTokens: read,
          cacheWriteTokens: write,
          turns: prompts,
          toolCalls: tools,
        ),
      );
    }

    var role = '';
    var promptAt = 0;
    final chunk = StringBuffer();
    void flush() {
      final text = _cleanSnippet(chunk.toString(), maxChars: previewMaxChars);
      if (role == 'user' && text.isNotEmpty) {
        turns++;
        point(promptAt, lastModel, prompts: 1);
        if (first.isEmpty) first = _cleanSnippet(text);
      }
      _appendPreview(preview, role, text, maxCount: maxPreviewMessages);
      role = '';
      chunk.clear();
    }

    final raw = _readBoundedHead(file, maxBytes: 2 << 20);
    for (final line in const LineSplitter().convert(raw)) {
      Map row;
      try {
        row = object(jsonDecode(line));
      } on FormatException {
        continue;
      }
      final at = _parseTimestampMs(row['timestamp']);
      final event = object(object(row['params'])['update']);
      final kind = event['sessionUpdate'];
      if (at < since || kind == null || kind == 'hook_execution') continue;
      if (at > updated) updated = at;
      if (at > 0 && (started == 0 || at < started)) started = at;
      final meta = object(event['_meta']);
      final next = switch (kind) {
        'user_message_chunk' when meta['hostTurn'] != true => 'user',
        'agent_message_chunk' => 'assistant',
        _ => '',
      };
      if (role.isNotEmpty && next != role) flush();
      if (next.isNotEmpty) {
        if (next == 'user') {
          recordModel(meta['modelId']);
          promptAt = at;
        }
        final content = object(event['content']);
        if (content['type'] == 'text' && chunk.length < previewMaxChars) {
          role = next;
          chunk.write(string(content['text']));
        }
      } else if (kind == 'tool_call') {
        toolCalls++;
        point(at, lastModel, tools: 1);
      } else if (kind == 'usage_update' &&
          _intField(event['size']) > 0 &&
          event['used'] is num) {
        final size = _intField(event['size']);
        final used = _intField(event['used']);
        if (size != window || used == 0) recent.clear();
        window = size;
        sample(used);
      } else if (kind == 'turn_completed' && event['usage'] is Map) {
        final total = object(event['usage']);
        final byModel = object(total['modelUsage']);
        final rows = byModel.isEmpty
            ? {lastModel.isEmpty ? 'grok' : lastModel: total}
            : byModel;
        for (final entry in rows.entries) {
          final model = string(entry.key);
          if (rows.length == 1) lastModel = model;
          models.add(model);
          final count = object(entry.value);
          final read = _intField(count['cachedReadTokens']);
          final write = _intField(count['cacheCreationTokens']);
          final input = _intField(
            _intField(count['inputTokens']) - read - write,
          );
          final output = _intField(count['outputTokens']);
          reportedCache |=
              count.containsKey('cachedReadTokens') ||
              count.containsKey('cacheCreationTokens');
          tokens.input += input;
          tokens.output += output;
          tokens.cacheRead += read;
          tokens.cacheWrite += write;
          point(
            at,
            model,
            input: input,
            output: output,
            read: read,
            write: write,
          );
        }
      }
    }
    flush();
    if (turns == 0 && toolCalls == 0 && usage.isEmpty && preview.isEmpty) {
      return null;
    }
    if (updated == 0) updated = fileTimeMs;
  } else if (client == 'agy') {
    // brain/<conversation-id>/.system_generated/logs/transcript.jsonl
    final segs = file.path.replaceAll('\\', '/').split('/');
    final brainIdx = segs.lastIndexOf('brain');
    if (brainIdx >= 0 && brainIdx + 1 < segs.length) {
      id = segs[brainIdx + 1];
    }
    final raw = _readBoundedHead(file, maxBytes: 2 << 20);
    if (raw.isEmpty) return null;
    final steps = <int, Map>{};
    for (final line in const LineSplitter().convert(raw)) {
      if (line.trim().isEmpty) continue;
      try {
        final row = jsonDecode(line);
        if (row is! Map) continue;
        final index = row['step_index'];
        steps[index is int ? index : -steps.length - 1] = row;
      } on FormatException {
        continue;
      }
    }
    for (final row in steps.values) {
      final ts = _parseTimestampMs(row['created_at'] ?? row['timestamp']);
      if (ts > 0) {
        if (started == 0 || ts < started) started = ts;
        if (ts > updated) updated = ts;
      }
      if (cwd.isEmpty && row['cwd'] is String) cwd = row['cwd'] as String;
      final role = switch ((row['type'], row['source'])) {
        ('USER_INPUT', 'USER_EXPLICIT') => 'user',
        ('PLANNER_RESPONSE', 'MODEL') => 'assistant',
        ('CHECKPOINT', 'SYSTEM') => 'checkpoint',
        (null, _) => row['role'],
        _ => null,
      };
      var txt = _extractText(row['text'] ?? row['content']);
      if (role == 'user') {
        turns++;
        if (txt.contains('<USER_REQUEST>')) {
          txt = txt.split('<USER_REQUEST>')[1].split('</USER_REQUEST>').first;
        }
        final short = _cleanSnippet(txt);
        if (short.isNotEmpty) {
          if (first.isEmpty) first = short;
          _appendPreview(
            preview,
            'user',
            _cleanSnippet(txt, maxChars: previewMaxChars),
            maxCount: maxPreviewMessages,
          );
        }
      } else if (role == 'assistant' ||
          role == 'model' ||
          role == 'checkpoint') {
        recordModel(row['model']);
        tokens.input += _intField(row['input_tokens']);
        tokens.cacheRead += _intField(row['cache_read_tokens']);
        tokens.output += _intField(row['output_tokens']);
        if (role == 'checkpoint') {
          compact();
          continue;
        }
        sample(
          _intField(row['input_tokens']) + _intField(row['cache_read_tokens']),
        );
        if (row['tool_calls'] case final List tools) toolCalls += tools.length;
        _appendPreview(
          preview,
          'assistant',
          _cleanSnippet(txt, maxChars: previewMaxChars),
          maxCount: maxPreviewMessages,
        );
      }
    }
  } else if (client == 'gemini-cli') {
    try {
      final obj = jsonDecode(_readBoundedHead(file, maxBytes: 1 << 20));
      if (obj is! Map) return null;
      if (obj['sessionId'] is String &&
          (obj['sessionId'] as String).isNotEmpty) {
        id = obj['sessionId'] as String;
      }
      if (obj['cwd'] is String) cwd = obj['cwd'] as String;
      if (obj['gitBranch'] is String) {
        gitBranch = (obj['gitBranch'] as String).trim();
      }
      final sTs = _parseTimestampMs(obj['startTime']);
      final uTs = _parseTimestampMs(obj['lastUpdated']);
      if (sTs > 0) started = sTs;
      if (uTs > 0) updated = uTs;
      final msgs = obj['messages'];
      if (msgs is List) {
        for (final rawMsg in msgs) {
          if (rawMsg is! Map) continue;
          final type = (rawMsg['type'] ?? rawMsg['role'] ?? '').toString();
          recordModel(rawMsg['model']);
          final text = _extractText(rawMsg['content']);
          final cleaned = _cleanSnippet(text, maxChars: previewMaxChars);
          if (type == 'user') {
            turns++;
            if (first.isEmpty && cleaned.isNotEmpty) {
              first = _cleanSnippet(text);
            }
            _appendPreview(
              preview,
              'user',
              cleaned,
              maxCount: maxPreviewMessages,
            );
          } else if (type == 'gemini' ||
              type == 'assistant' ||
              type == 'model') {
            _appendPreview(
              preview,
              'assistant',
              cleaned,
              maxCount: maxPreviewMessages,
            );
          }
          if (rawMsg['toolCalls'] is List) {
            toolCalls += (rawMsg['toolCalls'] as List).length;
          }
          if (rawMsg['tokens'] case final Map t) {
            final rawIn = _intField(t['input']);
            final cached = _intField(t['cached']);
            tokens.input += rawIn >= cached ? rawIn - cached : rawIn;
            tokens.cacheRead += cached;
            tokens.output += _intField(t['output']);
            tokens.reasoning += _intField(t['thoughts']);
          }
        }
      }
    } on FormatException {
      return null;
    }
  } else {
    final codexClient = client == 'codex';
    if (!codexClient) updated = 0;
    var hasSessionId = false;
    var codexHasTotalUsage = false;
    var codexLastTotalIn = 0;
    var codexLastTotalOut = 0;
    var codexLastTotalCache = 0;
    var codexLastTotalWrite = 0;
    var codexLastTotalReasoning = 0;
    var codexDeltaIn = 0;
    var codexDeltaOut = 0;
    var codexDeltaCache = 0;
    var codexDeltaWrite = 0;
    var codexDeltaReasoning = 0;
    final byMessage = <String, _MessageUsage>{};
    var contextStart = 0;
    final toolIDs = <String>{};
    var anonymous = 0;
    var autoTitle = '', summary = '';
    var forkHead = false, hasMessage = false;

    void scan(String raw) {
      for (final line in const LineSplitter().convert(raw)) {
        if (line.isEmpty) continue;
        try {
          final row = jsonDecode(line);
          if (row is! Map) continue;
          final ts = _parseTimestampMs(row['timestamp']);
          if (ts > 0) {
            if (started == 0 || ts < started) started = ts;
            if (ts > updated) updated = ts;
          }
          final payload = row['payload'];
          if (row['type'] == 'session_meta' &&
              payload is Map &&
              !hasSessionId) {
            if (payload['id'] is String &&
                (payload['id'] as String).isNotEmpty) {
              id = payload['id'] as String;
              hasSessionId = true;
            }
            if (payload['cwd'] is String) cwd = payload['cwd'] as String;
            if (payload['git'] case {'branch': final String b}
                when b.trim().isNotEmpty) {
              gitBranch = b.trim();
            }
            recordModel(payload['model']);
          }
          if (row['type'] == 'turn_context' && payload is Map) {
            if (cwd.isEmpty && payload['cwd'] is String) {
              cwd = payload['cwd'] as String;
            }
            recordModel(payload['model']);
          }
          if (row['sessionId'] is String &&
              (row['sessionId'] as String).isNotEmpty) {
            id = row['sessionId'] as String;
          }
          if (cwd.isEmpty && row['cwd'] is String) cwd = row['cwd'] as String;
          if (gitBranch.isEmpty &&
              row['gitBranch'] is String &&
              (row['gitBranch'] as String).trim().isNotEmpty) {
            gitBranch = (row['gitBranch'] as String).trim();
          }

          if (codexClient) {
            if (row['type'] == 'compacted' ||
                (row['type'] == 'event_msg' &&
                    payload is Map &&
                    payload['type'] == 'context_compacted')) {
              compact();
            }
            if (title.isEmpty) {
              title = codexTitles[id.toLowerCase()] ?? '';
            }
            if (row['type'] == 'event_msg' && payload is Map) {
              final pType = payload['type'];
              if (pType == 'token_count' && payload['info'] is Map) {
                final info = payload['info'] as Map;
                if (info['model_context_window'] case final int capacity) {
                  window = capacity;
                }
                if (info['last_token_usage'] case final Map last) {
                  sample(_intField(last['input_tokens']));
                }
                if (info['total_token_usage'] case final Map u) {
                  codexHasTotalUsage = true;
                  final rawIn = _intField(u['input_tokens']);
                  final cached = _intField(u['cached_input_tokens']);
                  final written = _intField(u['cache_write_input_tokens']);
                  codexLastTotalIn = _intField(rawIn - cached - written);
                  codexLastTotalCache = cached;
                  codexLastTotalWrite = written;
                  codexLastTotalOut = _intField(u['output_tokens']);
                  codexLastTotalReasoning = _intField(
                    u['reasoning_output_tokens'],
                  );
                } else if (info['last_token_usage'] case final Map u) {
                  final rawIn = _intField(u['input_tokens']);
                  final cached = _intField(u['cached_input_tokens']);
                  final written = _intField(u['cache_write_input_tokens']);
                  codexDeltaIn += _intField(rawIn - cached - written);
                  codexDeltaCache += cached;
                  codexDeltaWrite += written;
                  codexDeltaOut += _intField(u['output_tokens']);
                  codexDeltaReasoning += _intField(
                    u['reasoning_output_tokens'],
                  );
                }
              } else if (pType == 'user_message') {
                final txt = _extractText(payload['message']);
                final short = _cleanSnippet(txt);
                if (first.isEmpty && short.isNotEmpty) first = short;
                if (short.isNotEmpty) {
                  turns++;
                  _appendPreview(
                    preview,
                    'user',
                    _cleanSnippet(txt, maxChars: previewMaxChars),
                    maxCount: maxPreviewMessages,
                  );
                }
              } else if (pType == 'agent_message') {
                final txt = _extractText(payload['message']);
                _appendPreview(
                  preview,
                  'assistant',
                  _cleanSnippet(txt, maxChars: previewMaxChars),
                  maxCount: maxPreviewMessages,
                );
              }
            } else if (row['type'] == 'response_item' && payload is Map) {
              final pType = payload['type'];
              if (pType == 'function_call' || pType == 'custom_tool_call') {
                toolCalls++;
              } else if (payload['role'] == 'user') {
                final txt = _extractText(payload['content']);
                final short = _cleanSnippet(txt);
                if (first.isEmpty && short.isNotEmpty) first = short;
                if (short.isNotEmpty) {
                  if (turns == 0) turns++;
                  _appendPreview(
                    preview,
                    'user',
                    _cleanSnippet(txt, maxChars: previewMaxChars),
                    maxCount: maxPreviewMessages,
                  );
                }
              } else if (payload['role'] == 'assistant') {
                final txt = _extractText(payload['content']);
                _appendPreview(
                  preview,
                  'assistant',
                  _cleanSnippet(txt, maxChars: previewMaxChars),
                  maxCount: maxPreviewMessages,
                );
              }
            }
          } else {
            // Cursor transcripts wrap the same text blocks with a top-level
            // role. Only count explicit assistant usage, never tokenCount.
            final msg = row['message'] is Map ? row['message'] as Map : row;
            final role = cursor == null
                ? row['type']
                : row['role'] ?? msg['role'];
            if (row['type'] == 'system' &&
                row['subtype'] == 'compact_boundary') {
              compact();
              contextStart = byMessage.length;
            }
            if (row['type'] == 'fork-context-ref' && !hasMessage) {
              forkHead = true;
            }
            if (row['type'] == 'ai-title') {
              final name = _cleanSnippet(row['aiTitle']);
              if (name.isNotEmpty) autoTitle = name;
            }
            if (row['type'] == 'summary') {
              final name = _cleanSnippet(row['summary']);
              if (name.isNotEmpty) summary = name;
            }
            if (row['type'] == 'custom-title') {
              final name = _cleanSnippet(row['customTitle']);
              if (name.isNotEmpty) title = name;
            }
            if (role == 'assistant') {
              if (forkHead) continue;
              hasMessage = true;
              recordModel(msg['model']);
              final content = msg['content'];
              if (content is List) {
                for (final block in content) {
                  if (block is Map &&
                      (block['type'] == 'tool_use' ||
                          block['type'] == 'tool-call') &&
                      (block['id'] == null || toolIDs.add('${block['id']}'))) {
                    toolCalls++;
                  }
                }
              }
              final txt = _extractText(content);
              _appendPreview(
                preview,
                'assistant',
                _cleanSnippet(txt, maxChars: previewMaxChars),
                maxCount: maxPreviewMessages,
              );
              if (msg['usage'] case final Map u) {
                final msgId = (msg['id'] ?? row['requestId'] ?? '')
                    .toString()
                    .trim();
                final slotKey = msgId.isNotEmpty
                    ? msgId
                    : 'anon_${anonymous++}';
                final rec = _MessageUsage()
                  ..input = _intField(u['input_tokens'])
                  ..output = _intField(u['output_tokens'])
                  ..cacheRead = _intField(u['cache_read_input_tokens'])
                  ..cacheWrite = _intField(u['cache_creation_input_tokens'])
                  ..model = (msg['model'] as String? ?? '').trim();
                byMessage[slotKey] = rec;
              }
            } else if (row['isMeta'] != true &&
                row['isCompactSummary'] != true &&
                row['toolUseResult'] == null) {
              final userContent = role == 'user' || row['role'] == 'user'
                  ? msg['content']
                  : null;
              if (userContent != null) {
                forkHead = false;
                hasMessage = true;
                var txt = _extractText(userContent);
                if (cursor != null) {
                  txt =
                      _cursorQuery.firstMatch(txt)?.group(1) ??
                      txt.replaceAll(_cursorContext, ' ');
                }
                final short = _cleanSnippet(txt);
                if (short.isNotEmpty) {
                  turns++;
                  if (first.isEmpty) first = short;
                  _appendPreview(
                    preview,
                    'user',
                    _cleanSnippet(txt, maxChars: previewMaxChars),
                    maxCount: maxPreviewMessages,
                  );
                }
              }
            }
          }
        } on FormatException {
          continue;
        }
      }
    }

    const fullReadLimit = 2 << 20; // 2 MiB bounded full scan for accurate usage
    if (fileSize <= fullReadLimit) {
      final raw = _readBoundedHead(file, maxBytes: fullReadLimit);
      if (raw.isEmpty) return null;
      scan(raw);
    } else {
      final head = _readBoundedHead(file, maxBytes: 256 << 10);
      if (head.isEmpty) return null;
      scan(head);
      scan(_readBoundedHead(file, maxBytes: 256 << 10, tail: true));
    }

    if (codexClient) {
      if (codexHasTotalUsage) {
        tokens.input = codexLastTotalIn;
        tokens.output = codexLastTotalOut;
        tokens.cacheRead = codexLastTotalCache;
        tokens.cacheWrite = codexLastTotalWrite;
        tokens.reasoning = codexLastTotalReasoning;
      } else {
        tokens.input = codexDeltaIn;
        tokens.output = codexDeltaOut;
        tokens.cacheRead = codexDeltaCache;
        tokens.cacheWrite = codexDeltaWrite;
        tokens.reasoning = codexDeltaReasoning;
      }
    } else {
      if (!hasMessage) return null;
      if (updated == 0) updated = fileTimeMs;
      if (cursor != null) {
        id = cursor.id;
        if (turns == 0 && byMessage.isEmpty && toolCalls == 0) return null;
      } else {
        if (id != stem &&
            (_baseName(file.parent.path) == 'subagents' ||
                stem.startsWith('agent-'))) {
          id = '$id/$stem';
        }
        if (title.isEmpty || title == id) {
          title = autoTitle.isNotEmpty ? autoTitle : summary;
        }
      }
      var perMsgCost = 0.0;
      var anyPriced = false;
      var previous = '';
      for (final (index, rec) in byMessage.values.indexed) {
        if (previous != rec.model) recent.clear();
        previous = rec.model;
        sample(rec.input + rec.cacheRead + rec.cacheWrite);
        if (index + 1 == contextStart) recent.clear();
        tokens.input += rec.input;
        tokens.output += rec.output;
        tokens.cacheRead += rec.cacheRead;
        tokens.cacheWrite += rec.cacheWrite;
        final est = estimateLocalModelCostUsd(
          modelId: rec.model.isNotEmpty ? rec.model : lastModel,
          inputTokens: rec.input,
          outputTokens: rec.output,
          cacheReadTokens: rec.cacheRead,
          cacheWriteTokens: rec.cacheWrite,
        );
        if (est != null) {
          perMsgCost += est;
          anyPriced = true;
        }
      }
      if (anyPriced) {
        tokens.knownCost = perMsgCost;
        tokens.hasKnownCost = true;
      }
    }
  }

  if (id.isEmpty) return null;
  if (title.isEmpty || title == id) title = first;
  final hasTitle = title.isNotEmpty && title != id;
  if (!hasTitle) title = untitled;
  if (gitBranch.isEmpty && cwd.isNotEmpty) {
    gitBranch = _readGitBranchForDir(cwd, branchCache);
  }
  if (usage.isEmpty &&
      !tokens.hasKnownCost &&
      lastModel.isNotEmpty &&
      (tokens.input + tokens.output + tokens.cacheRead + tokens.cacheWrite) >
          0) {
    final est = estimateLocalModelCostUsd(
      modelId: lastModel,
      inputTokens: tokens.input,
      outputTokens: tokens.output,
      cacheReadTokens: tokens.cacheRead,
      cacheWriteTokens: tokens.cacheWrite,
    );
    if (est != null) {
      tokens.knownCost = est;
      tokens.hasKnownCost = true;
    }
  }

  final modelList = models.toList()..sort();
  return AiLocalSessionEntry(
    client: client,
    sessionId: id,
    title: title,
    hasTitle: hasTitle,
    projectName: cwd.isEmpty ? cursor?.project ?? '' : _baseName(cwd),
    projectPath: cwd,
    gitBranch: gitBranch,
    model: lastModel,
    models: modelList,
    updatedAtMs: updated,
    fileBytes: fileSize,
    contextWindow: window,
    compactions: compactions,
    lastInput: recent.lastOrNull ?? 0,
    peakInput: peak,
    recentInputs: recent,
    partial: fileSize > (2 << 20),
    startedAtMs: started > 0 ? started : updated,
    filePath: file.path,
    inputTokens: tokens.input,
    outputTokens: tokens.output,
    cacheReadTokens: tokens.cacheRead,
    cacheWriteTokens: tokens.cacheWrite,
    reasoningTokens: tokens.reasoning,
    estimatedCostUsd: tokens.knownCost,
    costKnown: tokens.hasKnownCost,
    turns: turns,
    toolCalls: toolCalls,
    previewMessages: preview,
    cacheReported: reportedCache,
    usage: usage,
  );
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
            e.projectPath.toLowerCase().contains(q) ||
            e.usage.any((v) => v.model.toLowerCase().contains(q)) ||
            e.usage.any(
              (v) =>
                  v.updatedAtMs > 0 &&
                  _dayKey(DateTime.fromMillisecondsSinceEpoch(v.updatedAtMs)) ==
                      q,
            ) ||
            (e.usage.isEmpty &&
                e.updatedAtMs > 0 &&
                _dayKey(DateTime.fromMillisecondsSinceEpoch(e.updatedAtMs)) ==
                    q) ||
            e.gitBranch.toLowerCase().contains(q) ||
            e.model.toLowerCase().contains(q) ||
            e.models.any((m) => m.toLowerCase().contains(q)) ||
            e.sessionId.toLowerCase().contains(q) ||
            e.client.toLowerCase().contains(q) ||
            e.client.replaceAll('-', ' ').toLowerCase().contains(q) ||
            (e.client == 'cursor' && 'cursor cli'.contains(q)) ||
            (e.client == 'grok' && 'grok build'.contains(q)),
      )
      .toList();
}

String _dayKey(DateTime dt) =>
    '${dt.year.toString().padLeft(4, '0')}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}';

class _MutableBucket {
  _MutableBucket({required this.key, required this.label, this.secondary = ''});

  final String key;
  final String label;
  final String secondary;
  final members = <AiLocalSessionEntry>{};
  int get sessions => members.length;
  int turns = 0;
  int toolCalls = 0;
  int inputTokens = 0;
  int outputTokens = 0;
  int cacheReadTokens = 0;
  int cacheWriteTokens = 0;
  int reasoningTokens = 0;
  double costUsd = 0;
  int lastUpdatedMs = 0;

  void add(AiLocalSessionEntry e, int at, AiLocalSessionEntry session) {
    members.add(session);
    turns += e.turns;
    toolCalls += e.toolCalls;
    inputTokens += e.inputTokens;
    outputTokens += e.outputTokens;
    cacheReadTokens += e.cacheReadTokens;
    cacheWriteTokens += e.cacheWriteTokens;
    reasoningTokens += e.reasoningTokens;
    if (e.costKnown) costUsd += e.estimatedCostUsd;
    if (at > lastUpdatedMs) lastUpdatedMs = at;
  }

  AiLocalUsageBucket freeze() => AiLocalUsageBucket(
    key: key,
    label: label,
    secondary: secondary,
    members: members,
    turns: turns,
    toolCalls: toolCalls,
    inputTokens: inputTokens,
    outputTokens: outputTokens,
    cacheReadTokens: cacheReadTokens,
    cacheWriteTokens: cacheWriteTokens,
    reasoningTokens: reasoningTokens,
    costUsd: costUsd,
    lastUpdatedMs: lastUpdatedMs,
  );
}

/// Aggregates local agent sessions across clients, projects, Git branches,
/// models and calendar days within the requested rolling window (`days <= 0`
/// includes all scanned sessions).
AiLocalUsageSummary summarizeLocalSessions(
  List<AiLocalSessionEntry> items, {
  int days = 30,
  DateTime? now,
}) {
  final clock = now ?? DateTime.now();
  final endMs = DateTime(
    clock.year,
    clock.month,
    clock.day + 1,
  ).millisecondsSinceEpoch;
  final cutoffMs = days <= 0
      ? 0
      : DateTime(
          clock.year,
          clock.month,
          clock.day - (days - 1),
        ).millisecondsSinceEpoch;

  final byClient = <String, _MutableBucket>{};
  final byProject = <String, _MutableBucket>{};
  final byBranch = <(String, String), _MutableBucket>{};
  final byModel = <String, _MutableBucket>{};
  final byDay = <String, _MutableBucket>{};

  var sessions = 0;
  var turns = 0;
  var toolCalls = 0;
  var inputTokens = 0;
  var outputTokens = 0;
  var cacheReadTokens = 0;
  var cacheWriteTokens = 0;
  var reasoningTokens = 0;
  var estimatedCostUsd = 0.0;
  var pricedSessions = 0;

  var undatedTokens = 0;
  for (final session in items) {
    final singleDay =
        session.startedAtMs <= 0 ||
        _dayKey(DateTime.fromMillisecondsSinceEpoch(session.startedAtMs)) ==
            _dayKey(DateTime.fromMillisecondsSinceEpoch(session.updatedAtMs));
    var counted = false;
    var priced = false;
    for (final e in session.usage.isEmpty ? [session] : session.usage) {
      // Cross-day store totals are useful for lifetime views but carry no
      // trustworthy daily timestamp. Do not charge them to the last day.
      final at =
          session.usage.isNotEmpty &&
              (e.updatedAtMs > 0 || session.client == 'opencode')
          ? e.updatedAtMs
          : singleDay
          ? session.updatedAtMs
          : 0;
      if (at <= 0) undatedTokens += e.totalTokens;
      if (days > 0 && (at < cutoffMs || at >= endMs)) continue;
      if (!counted) sessions++;
      counted = true;
      turns += e.turns;
      toolCalls += e.toolCalls;
      inputTokens += e.inputTokens;
      outputTokens += e.outputTokens;
      cacheReadTokens += e.cacheReadTokens;
      cacheWriteTokens += e.cacheWriteTokens;
      reasoningTokens += e.reasoningTokens;
      if (e.costKnown) {
        estimatedCostUsd += e.estimatedCostUsd;
        if (!priced) pricedSessions++;
        priced = true;
      }

      (byClient[e.client] ??= _MutableBucket(
        key: e.client,
        label: e.client,
      )).add(e, at, session);

      if (e.projectName.isNotEmpty) {
        final projectKey = e.projectPath.isNotEmpty
            ? e.projectPath
            : e.projectName;
        (byProject[projectKey] ??= _MutableBucket(
          key: e.projectName,
          label: e.projectName,
          secondary: e.projectPath,
        )).add(e, at, session);
      }

      if (e.gitBranch.isNotEmpty) {
        final bKey = (
          e.projectPath.isEmpty ? e.projectName : e.projectPath,
          e.gitBranch,
        );
        (byBranch[bKey] ??= _MutableBucket(
          key: e.gitBranch,
          label: e.gitBranch,
          secondary: e.projectName,
        )).add(e, at, session);
      }

      if (e.model.isNotEmpty) {
        (byModel[e.model] ??= _MutableBucket(
          key: e.model,
          label: e.model,
        )).add(e, at, session);
      }

      if (at <= 0) continue;
      final dayStr = _dayKey(DateTime.fromMillisecondsSinceEpoch(at));
      (byDay[dayStr] ??= _MutableBucket(
        key: dayStr,
        label: dayStr,
      )).add(e, at, session);
    }
  }

  List<AiLocalUsageBucket> sortedBuckets(Map<Object, _MutableBucket> map) {
    final list = [for (final b in map.values) b.freeze()];
    list.sort((a, b) {
      final tok = b.totalTokens.compareTo(a.totalTokens);
      if (tok != 0) return tok;
      final cost = b.costUsd.compareTo(a.costUsd);
      if (cost != 0) return cost;
      final sess = b.sessions.compareTo(a.sessions);
      if (sess != 0) return sess;
      return b.lastUpdatedMs.compareTo(a.lastUpdatedMs);
    });
    return list;
  }

  final dayList = [
    for (final b in byDay.values)
      AiLocalUsageDay(
        day: b.key,
        sessions: b.sessions,
        inputTokens: b.inputTokens,
        outputTokens: b.outputTokens,
        cacheReadTokens: b.cacheReadTokens,
        cacheWriteTokens: b.cacheWriteTokens,
        costUsd: b.costUsd,
      ),
  ]..sort((a, b) => a.day.compareTo(b.day));

  return AiLocalUsageSummary(
    sessions: sessions,
    activeProjects: byProject.length,
    activeBranches: byBranch.length,
    turns: turns,
    toolCalls: toolCalls,
    inputTokens: inputTokens,
    outputTokens: outputTokens,
    cacheReadTokens: cacheReadTokens,
    cacheWriteTokens: cacheWriteTokens,
    reasoningTokens: reasoningTokens,
    estimatedCostUsd: estimatedCostUsd,
    pricedSessions: pricedSessions,
    undatedTokens: undatedTokens,
    byClient: sortedBuckets(byClient),
    byProject: sortedBuckets(byProject),
    byBranch: sortedBuckets(byBranch),
    byModel: sortedBuckets(byModel),
    byDate: [for (final d in dayList.reversed) byDay[d.day]!.freeze()],
    days: dayList,
  );
}
