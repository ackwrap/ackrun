import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

enum AiClientKind {
  antigravity('antigravity', 'Antigravity'),
  claudeCode('claude', 'Claude Code'),
  codex('codex', 'Codex CLI');

  const AiClientKind(this.id, this.displayName);
  final String id;
  final String displayName;
}

enum AiUsageWindow {
  today(1),
  days7(7),
  days30(30);

  const AiUsageWindow(this.days);
  final int days;
}

enum AiContextAlertLevel { normal, warning, critical }

class AiModelRate {
  const AiModelRate({
    required this.inputPerMillion,
    required this.cacheReadPerMillion,
    required this.cacheWritePerMillion,
    required this.outputPerMillion,
  });

  final double inputPerMillion;
  final double cacheReadPerMillion;
  final double cacheWritePerMillion;
  final double outputPerMillion;

  double estimateUsd({
    required int uncachedInput,
    required int cacheRead,
    required int cacheWrite,
    required int output,
  }) =>
      (uncachedInput * inputPerMillion +
          cacheRead * cacheReadPerMillion +
          cacheWrite * cacheWritePerMillion +
          output * outputPerMillion) /
      1000000.0;
}

class AiTurnRecord {
  const AiTurnRecord({
    required this.client,
    required this.sessionId,
    required this.timestamp,
    required this.model,
    required this.uncachedInputTokens,
    required this.cacheReadTokens,
    required this.cacheWriteTokens,
    required this.outputTokens,
  });

  final AiClientKind client;
  final String sessionId;
  final DateTime timestamp;
  final String model;
  final int uncachedInputTokens;
  final int cacheReadTokens;
  final int cacheWriteTokens;
  final int outputTokens;

  int get contextTokens =>
      uncachedInputTokens + cacheReadTokens + cacheWriteTokens;
  int get totalTokens => contextTokens + outputTokens;

  double get officialCostUsd =>
      rateForAiModel(model).estimateUsd(
        uncachedInput: uncachedInputTokens,
        cacheRead: cacheReadTokens,
        cacheWrite: cacheWriteTokens,
        output: outputTokens,
      );
}

class AiUsageAggregate {
  const AiUsageAggregate({
    required this.key,
    required this.label,
    required this.turns,
    required this.uncachedInputTokens,
    required this.cacheReadTokens,
    required this.cacheWriteTokens,
    required this.outputTokens,
    required this.officialCostUsd,
  });

  final String key;
  final String label;
  final int turns;
  final int uncachedInputTokens;
  final int cacheReadTokens;
  final int cacheWriteTokens;
  final int outputTokens;
  final double officialCostUsd;

  int get totalInputTokens =>
      uncachedInputTokens + cacheReadTokens + cacheWriteTokens;
  int get totalTokens => totalInputTokens + outputTokens;

  double get cacheHitRatio =>
      totalInputTokens <= 0 ? 0 : cacheReadTokens / totalInputTokens;
}

class AiSessionContextAlert {
  const AiSessionContextAlert({
    required this.client,
    required this.sessionId,
    required this.primaryModel,
    required this.turns,
    required this.peakContextTokens,
    required this.latestTurnAt,
    required this.officialCostUsd,
  });

  final AiClientKind client;
  final String sessionId;
  final String primaryModel;
  final int turns;
  final int peakContextTokens;
  final DateTime latestTurnAt;
  final double officialCostUsd;

  AiContextAlertLevel get level {
    if (peakContextTokens >= 200000) return AiContextAlertLevel.critical;
    if (peakContextTokens >= 120000) return AiContextAlertLevel.warning;
    return AiContextAlertLevel.normal;
  }
}

class AiUsageSnapshot {
  const AiUsageSnapshot({
    required this.window,
    required this.scannedFiles,
    required this.totals,
    required this.byClient,
    required this.byModel,
    required this.highContextSessions,
    required this.scannedAt,
  });

  final AiUsageWindow window;
  final int scannedFiles;
  final AiUsageAggregate totals;
  final List<AiUsageAggregate> byClient;
  final List<AiUsageAggregate> byModel;
  final List<AiSessionContextAlert> highContextSessions;
  final DateTime scannedAt;
}

AiModelRate rateForAiModel(String rawModel) {
  final m = rawModel.toLowerCase();
  if (m.contains('opus')) {
    return const AiModelRate(
      inputPerMillion: 15.0,
      cacheReadPerMillion: 1.5,
      cacheWritePerMillion: 18.75,
      outputPerMillion: 75.0,
    );
  }
  if (m.contains('haiku')) {
    return const AiModelRate(
      inputPerMillion: 0.8,
      cacheReadPerMillion: 0.08,
      cacheWritePerMillion: 1.0,
      outputPerMillion: 4.0,
    );
  }
  if (m.contains('claude') || m.contains('sonnet')) {
    return const AiModelRate(
      inputPerMillion: 3.0,
      cacheReadPerMillion: 0.3,
      cacheWritePerMillion: 3.75,
      outputPerMillion: 15.0,
    );
  }
  if (m.contains('o4-mini') || m.contains('gpt-4.1-mini') || m.contains('mini')) {
    return const AiModelRate(
      inputPerMillion: 1.1,
      cacheReadPerMillion: 0.275,
      cacheWritePerMillion: 1.1,
      outputPerMillion: 4.4,
    );
  }
  if (m.contains('gpt') || m.contains('codex') || m.startsWith('o1') || m.startsWith('o3')) {
    return const AiModelRate(
      inputPerMillion: 2.0,
      cacheReadPerMillion: 0.5,
      cacheWritePerMillion: 2.0,
      outputPerMillion: 8.0,
    );
  }
  if (m.contains('flash')) {
    return const AiModelRate(
      inputPerMillion: 0.3,
      cacheReadPerMillion: 0.075,
      cacheWritePerMillion: 0.3,
      outputPerMillion: 2.5,
    );
  }
  if (m.contains('deepseek')) {
    return const AiModelRate(
      inputPerMillion: 0.27,
      cacheReadPerMillion: 0.07,
      cacheWritePerMillion: 0.27,
      outputPerMillion: 1.1,
    );
  }
  // Default reference tier (Gemini Pro / frontier coding tier).
  return const AiModelRate(
    inputPerMillion: 1.25,
    cacheReadPerMillion: 0.31,
    cacheWritePerMillion: 1.25,
    outputPerMillion: 10.0,
  );
}

class _CachedFileTurns {
  const _CachedFileTurns({
    required this.modified,
    required this.size,
    required this.turns,
  });

  final DateTime modified;
  final int size;
  final List<AiTurnRecord> turns;
}

/// Read-only local token usage ledger. Never extracts or persists prompt,
/// response, code, or credential text from local CLI session logs.
class AiUsageLedger {
  AiUsageLedger({this.homeDirectoryOverride, DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  final Directory? homeDirectoryOverride;
  final DateTime Function() _clock;
  final Map<String, _CachedFileTurns> _cache = {};

  static const int _maxFilesPerClient = 400;
  static const int _maxFileBytes = 32 * 1024 * 1024;

  Directory? resolveHomeDirectory() {
    if (homeDirectoryOverride != null) return homeDirectoryOverride;
    final env = Platform.environment;
    final candidate = Platform.isWindows
        ? (env['USERPROFILE'] ?? env['HOME'])
        : env['HOME'];
    if (candidate == null || candidate.trim().isEmpty) return null;
    return Directory(candidate.trim());
  }

  Future<AiUsageSnapshot> summarize({
    AiUsageWindow window = AiUsageWindow.days7,
  }) async {
    final now = _clock();
    final home = resolveHomeDirectory();
    final homePath = home?.path;
    final priorCache = Map<String, _CachedFileTurns>.from(_cache);

    final result = await Isolate.run(
      () => _summarizeInIsolate(
        homePath: homePath,
        nowMicros: now.microsecondsSinceEpoch,
        nowIsUtc: now.isUtc,
        window: window,
        priorCache: priorCache,
      ),
    );
    _cache
      ..clear()
      ..addAll(result.nextCache);
    return result.snapshot;
  }

  static ({AiUsageSnapshot snapshot, Map<String, _CachedFileTurns> nextCache})
  _summarizeInIsolate({
    required String? homePath,
    required int nowMicros,
    required bool nowIsUtc,
    required AiUsageWindow window,
    required Map<String, _CachedFileTurns> priorCache,
  }) {
    final now = DateTime.fromMicrosecondsSinceEpoch(nowMicros, isUtc: nowIsUtc);
    final cutoff = window == AiUsageWindow.today
        ? (nowIsUtc
              ? DateTime.utc(now.year, now.month, now.day)
              : DateTime(now.year, now.month, now.day))
        : now.subtract(Duration(days: window.days));
    final earliestFileCutoff = now.subtract(const Duration(days: 35));

    final allTurns = <AiTurnRecord>[];
    final nextCache = <String, _CachedFileTurns>{};
    var scannedFiles = 0;

    if (homePath != null && homePath.isNotEmpty) {
      final home = Directory(homePath);
      if (home.existsSync()) {
        final sep = Platform.pathSeparator;
        final sources = <(AiClientKind, Directory, bool Function(String))>[
          (
            AiClientKind.antigravity,
            Directory('${home.path}$sep.gemini${sep}antigravity${sep}brain'),
            (p) => p.endsWith('${sep}transcript.jsonl'),
          ),
          (
            AiClientKind.claudeCode,
            Directory('${home.path}$sep.claude${sep}projects'),
            (p) => p.endsWith('.jsonl'),
          ),
          (
            AiClientKind.codex,
            Directory('${home.path}$sep.codex${sep}sessions'),
            (p) => p.endsWith('.jsonl'),
          ),
        ];

        for (final (client, root, matcher) in sources) {
          if (!root.existsSync()) continue;
          final files = _collectCandidateFilesSync(
            root,
            matcher,
            earliestFileCutoff,
          );
          for (final (file, stat) in files) {
            scannedFiles++;
            final turns = _readTurnsCachedSync(
              client,
              file,
              stat,
              priorCache,
              nextCache,
            );
            for (final turn in turns) {
              if (!turn.timestamp.isBefore(cutoff)) {
                allTurns.add(turn);
              }
            }
          }
        }
      }
    }

    return (
      snapshot: _buildSnapshot(
        window: window,
        scannedFiles: scannedFiles,
        turns: allTurns,
        now: now,
      ),
      nextCache: nextCache,
    );
  }

  static List<(File, FileStat)> _collectCandidateFilesSync(
    Directory root,
    bool Function(String path) matcher,
    DateTime modifiedAfter,
  ) {
    final found = <(File, FileStat)>[];
    final pending = <Directory>[root];
    while (pending.isNotEmpty) {
      final dir = pending.removeLast();
      List<FileSystemEntity> entries;
      try {
        entries = dir.listSync(recursive: false, followLinks: false);
      } on FileSystemException {
        // Ignore unreadable subdirectories and continue scanning siblings.
        continue;
      }
      for (final entity in entries) {
        if (entity is Directory) {
          pending.add(entity);
          continue;
        }
        if (entity is! File || !matcher(entity.path)) continue;
        FileStat stat;
        try {
          stat = entity.statSync();
        } on FileSystemException {
          continue;
        }
        if (stat.type != FileSystemEntityType.file ||
            stat.size <= 0 ||
            stat.size > _maxFileBytes ||
            stat.modified.isBefore(modifiedAfter)) {
          continue;
        }
        found.add((entity, stat));
      }
    }
    found.sort((a, b) => b.$2.modified.compareTo(a.$2.modified));
    if (found.length > _maxFilesPerClient) {
      return found.sublist(0, _maxFilesPerClient);
    }
    return found;
  }

  static List<AiTurnRecord> _readTurnsCachedSync(
    AiClientKind client,
    File file,
    FileStat stat,
    Map<String, _CachedFileTurns> priorCache,
    Map<String, _CachedFileTurns> nextCache,
  ) {
    final cached = priorCache[file.path];
    if (cached != null &&
        cached.size == stat.size &&
        cached.modified == stat.modified) {
      nextCache[file.path] = cached;
      return cached.turns;
    }
    List<AiTurnRecord> parsed;
    try {
      parsed = switch (client) {
        AiClientKind.antigravity => _parseAntigravityFileSync(
          file,
          stat.modified,
        ),
        AiClientKind.claudeCode => _parseClaudeFileSync(file, stat.modified),
        AiClientKind.codex => _parseCodexFileSync(file, stat.modified),
      };
    } catch (_) {
      parsed = const [];
    }
    nextCache[file.path] = _CachedFileTurns(
      modified: stat.modified,
      size: stat.size,
      turns: parsed,
    );
    return parsed;
  }

  static Iterable<String> _readLinesTolerantSync(File file) sync* {
    final raf = file.openSync(mode: FileMode.read);
    try {
      const chunkSize = 64 * 1024;
      final buffer = Uint8List(chunkSize);
      final pending = BytesBuilder(copy: false);
      while (true) {
        final read = raf.readIntoSync(buffer);
        if (read <= 0) break;
        var start = 0;
        for (var i = 0; i < read; i++) {
          if (buffer[i] == 0x0A) {
            var end = i;
            if (end > start && buffer[end - 1] == 0x0D) end--;
            if (pending.isEmpty) {
              yield utf8.decode(
                Uint8List.sublistView(buffer, start, end),
                allowMalformed: true,
              );
            } else {
              pending.add(Uint8List.sublistView(buffer, start, i));
              final lineBytes = pending.takeBytes();
              final trimmed = lineBytes.isNotEmpty && lineBytes.last == 0x0D
                  ? Uint8List.sublistView(lineBytes, 0, lineBytes.length - 1)
                  : lineBytes;
              yield utf8.decode(trimmed, allowMalformed: true);
            }
            start = i + 1;
          }
        }
        if (start < read) {
          pending.add(buffer.sublist(start, read));
        }
      }
      if (pending.isNotEmpty) {
        final lineBytes = pending.takeBytes();
        final trimmed = lineBytes.isNotEmpty && lineBytes.last == 0x0D
            ? Uint8List.sublistView(lineBytes, 0, lineBytes.length - 1)
            : lineBytes;
        yield utf8.decode(trimmed, allowMalformed: true);
      }
    } finally {
      raf.closeSync();
    }
  }

  static List<AiTurnRecord> _parseAntigravityFileSync(
    File file,
    DateTime fallbackTime,
  ) {
    final sessionId = _extractAntigravitySessionId(file.path);
    final turns = <AiTurnRecord>[];
    final lines = _readLinesTolerantSync(file);
    for (final line in lines) {
      if (!line.contains('"input_tokens"') &&
          !line.contains('"output_tokens"')) {
        continue;
      }
      final obj = _tryDecodeMap(line);
      if (obj == null) continue;
      final input = _asInt(obj['input_tokens']);
      final cacheRead = _asInt(obj['cache_read_tokens']);
      final cacheWrite = _asInt(obj['cache_write_tokens']);
      final output = _asInt(obj['output_tokens']);
      if (input + cacheRead + cacheWrite + output <= 0) continue;
      final at = _parseTime(obj['created_at']) ?? fallbackTime;
      final model = _nonEmptyString(obj['model']) ?? 'gemini';
      turns.add(
        AiTurnRecord(
          client: AiClientKind.antigravity,
          sessionId: sessionId,
          timestamp: at,
          model: model,
          uncachedInputTokens: input,
          cacheReadTokens: cacheRead,
          cacheWriteTokens: cacheWrite,
          outputTokens: output,
        ),
      );
    }
    return turns;
  }

  static List<AiTurnRecord> _parseClaudeFileSync(
    File file,
    DateTime fallbackTime,
  ) {
    final fallbackSession = _basenameWithoutExtension(file.path);
    final byMessageId = <String, AiTurnRecord>{};
    final anonymous = <AiTurnRecord>[];
    final lines = _readLinesTolerantSync(file);
    for (final line in lines) {
      if (!line.contains('"usage"')) continue;
      final obj = _tryDecodeMap(line);
      if (obj == null) continue;
      final message = obj['message'];
      final msgMap = message is Map ? message : null;
      final usageRaw = msgMap?['usage'] ?? obj['usage'];
      if (usageRaw is! Map) continue;

      final input = _asInt(usageRaw['input_tokens']);
      final cacheRead = _asInt(usageRaw['cache_read_input_tokens']);
      final cacheWrite = _asInt(usageRaw['cache_creation_input_tokens']);
      final output = _asInt(usageRaw['output_tokens']);
      if (input + cacheRead + cacheWrite + output <= 0) continue;

      final sessionId = _nonEmptyString(obj['sessionId']) ?? fallbackSession;
      final model =
          _nonEmptyString(msgMap?['model']) ??
          _nonEmptyString(obj['model']) ??
          'claude';
      final at = _parseTime(obj['timestamp']) ?? fallbackTime;
      final record = AiTurnRecord(
        client: AiClientKind.claudeCode,
        sessionId: sessionId,
        timestamp: at,
        model: model,
        uncachedInputTokens: input,
        cacheReadTokens: cacheRead,
        cacheWriteTokens: cacheWrite,
        outputTokens: output,
      );
      final msgId = _nonEmptyString(msgMap?['id']);
      if (msgId == null) {
        anonymous.add(record);
      } else {
        final prev = byMessageId[msgId];
        if (prev == null || record.totalTokens >= prev.totalTokens) {
          byMessageId[msgId] = record;
        }
      }
    }
    return [...byMessageId.values, ...anonymous];
  }

  static List<AiTurnRecord> _parseCodexFileSync(
    File file,
    DateTime fallbackTime,
  ) {
    final sessionId = _basenameWithoutExtension(file.path);
    var currentModel = 'codex';
    final turns = <AiTurnRecord>[];
    final lines = _readLinesTolerantSync(file);
    for (final line in lines) {
      if (!line.contains('"model"') &&
          !line.contains('"token_count"') &&
          !line.contains('"usage"')) {
        continue;
      }
      final obj = _tryDecodeMap(line);
      if (obj == null) continue;
      final payload = obj['payload'];
      final payloadMap = payload is Map ? payload : null;
      if (_nonEmptyString(payloadMap?['model']) case final m?) {
        currentModel = m;
      } else if (_nonEmptyString(obj['model']) case final m?) {
        currentModel = m;
      }

      Map? usageMap;
      var inputIncludesCache = false;
      if (payloadMap?['type'] == 'token_count') {
        final info = payloadMap?['info'];
        if (info is Map && info['last_token_usage'] is Map) {
          usageMap = info['last_token_usage'] as Map;
          inputIncludesCache = true;
        }
      } else if (obj['usage'] is Map) {
        usageMap = obj['usage'] as Map;
        inputIncludesCache = true;
      } else if (payloadMap?['usage'] is Map) {
        usageMap = payloadMap!['usage'] as Map;
        inputIncludesCache = true;
      }
      if (usageMap == null) continue;

      final rawInput = _asInt(
        usageMap['input_tokens'] ?? usageMap['prompt_tokens'],
      );
      var cacheRead = _asInt(usageMap['cached_input_tokens']);
      if (cacheRead == 0 && usageMap['input_tokens_details'] is Map) {
        cacheRead = _asInt(
          (usageMap['input_tokens_details'] as Map)['cached_tokens'],
        );
      }
      final uncached = inputIncludesCache
          ? math.max(0, rawInput - cacheRead)
          : rawInput;
      final output = _asInt(
        usageMap['output_tokens'] ?? usageMap['completion_tokens'],
      );
      if (uncached + cacheRead + output <= 0) continue;

      final at = _parseTime(obj['timestamp']) ?? fallbackTime;
      turns.add(
        AiTurnRecord(
          client: AiClientKind.codex,
          sessionId: sessionId,
          timestamp: at,
          model: currentModel,
          uncachedInputTokens: uncached,
          cacheReadTokens: cacheRead,
          cacheWriteTokens: 0,
          outputTokens: output,
        ),
      );
    }
    return turns;
  }

  static AiUsageSnapshot _buildSnapshot({
    required AiUsageWindow window,
    required int scannedFiles,
    required List<AiTurnRecord> turns,
    required DateTime now,
  }) {
    final clientAcc = <AiClientKind, _Acc>{};
    final modelAcc = <String, _Acc>{};
    final sessionAcc = <String, _SessionAcc>{};
    final totalAcc = _Acc('all', 'All');

    for (final turn in turns) {
      final cost = turn.officialCostUsd;
      totalAcc.add(turn, cost);
      clientAcc
          .putIfAbsent(
            turn.client,
            () => _Acc(turn.client.id, turn.client.displayName),
          )
          .add(turn, cost);
      modelAcc
          .putIfAbsent(turn.model, () => _Acc(turn.model, turn.model))
          .add(turn, cost);
      sessionAcc
          .putIfAbsent(
            '${turn.client.id}:${turn.sessionId}',
            () => _SessionAcc(turn.client, turn.sessionId, turn.model),
          )
          .add(turn, cost);
    }

    final byClient = clientAcc.values.map((a) => a.build()).toList()
      ..sort((a, b) => b.totalTokens.compareTo(a.totalTokens));
    final byModel = modelAcc.values.map((a) => a.build()).toList()
      ..sort((a, b) => b.officialCostUsd.compareTo(a.officialCostUsd));
    final highSessions = sessionAcc.values
        .map((s) => s.build())
        .where((s) => s.peakContextTokens >= 120000)
        .toList()
      ..sort((a, b) => b.peakContextTokens.compareTo(a.peakContextTokens));

    return AiUsageSnapshot(
      window: window,
      scannedFiles: scannedFiles,
      totals: totalAcc.build(),
      byClient: byClient,
      byModel: byModel,
      highContextSessions: highSessions.take(15).toList(),
      scannedAt: now,
    );
  }

  static String _extractAntigravitySessionId(String fullPath) {
    final normalized = fullPath.replaceAll('\\', '/');
    final marker = '/brain/';
    final idx = normalized.indexOf(marker);
    if (idx >= 0) {
      final rest = normalized.substring(idx + marker.length);
      final slash = rest.indexOf('/');
      if (slash > 0) return rest.substring(0, slash);
    }
    return _basenameWithoutExtension(fullPath);
  }

  static String _basenameWithoutExtension(String fullPath) {
    final normalized = fullPath.replaceAll('\\', '/');
    final base = normalized.split('/').last;
    final dot = base.lastIndexOf('.');
    return dot > 0 ? base.substring(0, dot) : base;
  }

  static Map<String, Object?>? _tryDecodeMap(String line) {
    try {
      final decoded = jsonDecode(line);
      if (decoded is Map<String, Object?>) return decoded;
      if (decoded is Map) return Map<String, Object?>.from(decoded);
    } catch (_) {}
    return null;
  }

  static int _asInt(Object? raw) => switch (raw) {
    final int v => v >= 0 ? v : 0,
    final num v => v.isFinite && v >= 0 ? v.toInt() : 0,
    final String s => switch (int.tryParse(s.trim())) {
      final int parsed when parsed > 0 => parsed,
      _ => 0,
    },
    _ => 0,
  };

  static String? _nonEmptyString(Object? raw) {
    if (raw is! String) return null;
    final trimmed = raw.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  static DateTime? _parseTime(Object? raw) {
    if (raw is String && raw.isNotEmpty) {
      try {
        return DateTime.tryParse(raw)?.toLocal();
      } catch (_) {
        return null;
      }
    }
    if (raw is int && raw > 0) {
      final int ms;
      if (raw > 100000000000000000) {
        ms = raw ~/ 1000000;
      } else if (raw > 100000000000000) {
        ms = raw ~/ 1000;
      } else if (raw > 100000000000) {
        ms = raw;
      } else {
        ms = raw * 1000;
      }
      try {
        return DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true).toLocal();
      } catch (_) {
        return null;
      }
    }
    if (raw is double && raw.isFinite && raw > 0) {
      try {
        final int ms;
        if (raw > 1e17) {
          ms = (raw / 1000000).round();
        } else if (raw > 1e14) {
          ms = (raw / 1000).round();
        } else if (raw > 1e11) {
          ms = raw.round();
        } else {
          ms = (raw * 1000).round();
        }
        return DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true).toLocal();
      } catch (_) {
        return null;
      }
    }
    return null;
  }
}

class _Acc {
  _Acc(this.key, this.label);
  final String key;
  final String label;
  int turns = 0;
  int uncached = 0;
  int cacheRead = 0;
  int cacheWrite = 0;
  int output = 0;
  double cost = 0;

  void add(AiTurnRecord t, double turnCost) {
    turns++;
    uncached += t.uncachedInputTokens;
    cacheRead += t.cacheReadTokens;
    cacheWrite += t.cacheWriteTokens;
    output += t.outputTokens;
    cost += turnCost;
  }

  AiUsageAggregate build() => AiUsageAggregate(
    key: key,
    label: label,
    turns: turns,
    uncachedInputTokens: uncached,
    cacheReadTokens: cacheRead,
    cacheWriteTokens: cacheWrite,
    outputTokens: output,
    officialCostUsd: cost,
  );
}

class _SessionAcc {
  _SessionAcc(this.client, this.sessionId, this.primaryModel);
  final AiClientKind client;
  final String sessionId;
  String primaryModel;
  int turns = 0;
  int peakContext = 0;
  DateTime latest = DateTime.fromMillisecondsSinceEpoch(0);
  double cost = 0;

  void add(AiTurnRecord t, double turnCost) {
    turns++;
    if (t.contextTokens > peakContext) {
      peakContext = t.contextTokens;
      primaryModel = t.model;
    }
    if (t.timestamp.isAfter(latest)) latest = t.timestamp;
    cost += turnCost;
  }

  AiSessionContextAlert build() => AiSessionContextAlert(
    client: client,
    sessionId: sessionId,
    primaryModel: primaryModel,
    turns: turns,
    peakContextTokens: peakContext,
    latestTurnAt: latest,
    officialCostUsd: cost,
  );
}
