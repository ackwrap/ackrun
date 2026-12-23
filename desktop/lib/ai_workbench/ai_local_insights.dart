import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import '../desktop_preferences.dart';
import 'ai_local_sessions.dart';

enum LocalSignal {
  context,
  growth,
  largeInput,
  tools,
  cache,
  empty,
  duplicate,
  largeFile,
  idle,
}

enum LocalView { all, attention, archived, snoozed, unarchived }

enum LocalOrder { latest, tokens, bytes }

class LocalPolicy {
  const LocalPolicy({
    this.contextPercent = 80,
    this.idleDays = 30,
    this.largeMiB = 10,
    this.inputLimit = 64000,
    this.toolLimit = 3,
  });

  final int contextPercent, idleDays, largeMiB, inputLimit, toolLimit;

  factory LocalPolicy.fromJson(Map map) {
    int read(String key, int fallback, int low, int high) {
      final v = map[key];
      return v is int && v >= low && v <= high ? v : fallback;
    }

    const defaults = LocalPolicy();
    return LocalPolicy(
      contextPercent: read('context', defaults.contextPercent, 50, 100),
      idleDays: read('days', defaults.idleDays, 1, 3650),
      largeMiB: read('size', defaults.largeMiB, 1, 4096),
      inputLimit: read('input', defaults.inputLimit, 1000, 10000000),
      toolLimit: read('tools', defaults.toolLimit, 2, 100),
    );
  }

  Map<String, int> toJson() => {
    'context': contextPercent,
    'days': idleDays,
    'size': largeMiB,
    'input': inputLimit,
    'tools': toolLimit,
  };
}

class MonitorOptions {
  const MonitorOptions({
    this.enabled = false,
    this.warning = 70,
    this.automatic = 90,
    this.cooldown = 15,
    this.codexPort = 0,
    this.openCodePort = 0,
    this.autoClients = const {},
  });

  final bool enabled;
  final int warning, automatic, cooldown, codexPort, openCodePort;
  final Set<String> autoClients;

  factory MonitorOptions.fromJson(Map data) {
    int number(String key, int min, int max, int fallback) {
      final v = data[key];
      return v is int && v >= min && v <= max ? v : fallback;
    }

    return MonitorOptions(
      enabled: data['enabled'] == true,
      warning: number('warning', 50, 100, 70),
      automatic: number('automatic', 80, 100, 90),
      cooldown: number('cooldown', 5, 120, 15),
      codexPort: number('codexPort', 0, 65535, 0),
      openCodePort: number('openCodePort', 0, 65535, 0),
      autoClients: {
        if (data['autoClients'] case final List clients)
          for (final c in ['codex', 'opencode'])
            if (clients.contains(c)) c,
      },
    );
  }

  Map<String, Object> toJson() => {
    'enabled': enabled,
    'warning': warning,
    'automatic': automatic,
    'cooldown': cooldown,
    'codexPort': codexPort,
    'openCodePort': openCodePort,
    'autoClients': autoClients.toList(),
  };
}

/// Local organization only. No titles, prompt text, paths, or session IDs in
/// preferences. A changed session automatically returns to the active list.
class LocalPreferences {
  const LocalPreferences({
    this.policy = const LocalPolicy(),
    this.marks = const {},
    this.monitor = const MonitorOptions(),
  });
  final LocalPolicy policy;
  final MonitorOptions monitor;
  // -1 is archived. A timestamp is the expiry of a snooze.
  final Map<String, int> marks;
  static String key(AiLocalSessionEntry e) => sha256
      .convert(
        utf8.encode(
          jsonEncode([
            e.identity,
            e.filePath,
            e.updatedAtMs,
            if (!e.sharedStore) e.fileBytes,
          ]),
        ),
      )
      .toString();

  factory LocalPreferences.read(File? file) {
    if (file == null || !file.existsSync()) return const LocalPreferences();
    final map = jsonDecode(file.readAsStringSync()) as Map;
    return LocalPreferences(
      policy: LocalPolicy.fromJson(map['policy'] as Map),
      marks: Map<String, int>.from(map['marks'] as Map),
      monitor: MonitorOptions.fromJson(map['monitor'] as Map? ?? const {}),
    );
  }

  Future<void> write(File? file) => writeDesktopPreference(
    file,
    jsonEncode({
      'policy': policy.toJson(),
      'marks': marks,
      'monitor': monitor.toJson(),
    }),
  );

  LocalPreferences mark(AiLocalSessionEntry e, LocalView view, DateTime now) {
    final next = Map.of(marks)
      ..removeWhere((_, v) => v != -1 && v <= now.millisecondsSinceEpoch);
    final id = key(e);
    if (view == LocalView.archived) {
      next[id] = -1;
    } else if (view == LocalView.snoozed) {
      next[id] = now.add(const Duration(days: 7)).millisecondsSinceEpoch;
    } else {
      next.remove(id);
    }
    return LocalPreferences(policy: policy, marks: next, monitor: monitor);
  }
}

int localIdleDays(AiLocalSessionEntry e, DateTime now) => e.updatedAtMs <= 0
    ? 0
    : now.difference(DateTime.fromMillisecondsSinceEpoch(e.updatedAtMs)).inDays;

int? localCacheRate(AiLocalSessionEntry e) {
  final base = e.inputTokens + e.cacheReadTokens + e.cacheWriteTokens;
  return base <= 0 ? null : (100 * e.cacheReadTokens) ~/ base;
}

class LocalFinding {
  const LocalFinding(this.item, this.signals, this.view, this.idleDays);
  final AiLocalSessionEntry item;
  final List<LocalSignal> signals;
  final LocalView view;
  final int idleDays;
}

class LocalInsights {
  const LocalInsights._(
    this.findings,
    this.bytes,
    this.unknownUsage,
    this.partial,
  );
  final Map<String, LocalFinding> findings;
  final int bytes, unknownUsage, partial;

  List<LocalFinding> get pending =>
      [
        for (final f in findings.values)
          if (f.view == LocalView.attention) f,
      ]..sort((a, b) {
        final rank = a.signals.first.index.compareTo(b.signals.first.index);
        if (rank != 0) return rank;
        if (a.signals.first == LocalSignal.largeFile) {
          return b.item.fileBytes.compareTo(a.item.fileBytes);
        }
        return b.item.updatedAtMs.compareTo(a.item.updatedAtMs);
      });

  factory LocalInsights.analyze(
    List<AiLocalSessionEntry> items,
    LocalPreferences preferences, {
    DateTime? now,
  }) {
    final time = now ?? DateTime.now();
    final p = preferences.policy;
    final paths = <String, int>{};
    final findings = <String, LocalFinding>{};
    final newest = <(String, String, String), int>{};
    var unknown = 0, partial = 0;
    (String, String, String) group(AiLocalSessionEntry e) =>
        (e.client, e.projectPath, e.title.trim().toLowerCase());
    for (final e in items) {
      if (e.partial) partial++;
      if (e.totalTokens == 0) unknown++;
      if (e.filePath.isNotEmpty && e.fileBytes > (paths[e.filePath] ?? 0)) {
        paths[e.filePath] = e.fileBytes;
      }
      if (e.partial ||
          e.sharedStore ||
          !e.hasTitle ||
          e.projectPath.isEmpty ||
          e.title.trim().length < 6 ||
          e.title == e.sessionId ||
          e.turns == 0 ||
          e.updatedAtMs <= 0 ||
          e.updatedAtMs > time.millisecondsSinceEpoch) {
        continue;
      }
      final key = group(e);
      if (e.updatedAtMs > (newest[key] ?? 0)) newest[key] = e.updatedAtMs;
    }

    for (final e in items) {
      final idleDays = localIdleDays(e, time);
      final stale = idleDays >= p.idleDays;
      final active = !stale && !e.partial && e.updatedAtMs > 0;
      final standalone =
          stale &&
          !e.partial &&
          !e.sharedStore &&
          e.fileBytes > 0 &&
          e.filePath.isNotEmpty;
      final prompts = e.recentInputs;
      final growth =
          prompts.length >= 3 &&
          prompts.last >= p.inputLimit ~/ 2 &&
          prompts.last > prompts[prompts.length - 2] &&
          prompts[prompts.length - 2] > prompts[prompts.length - 3] &&
          prompts.last >= 2 * prompts[prompts.length - 3];
      final signals = <LocalSignal>[
        if (active &&
            e.contextWindow > 0 &&
            e.lastInput * 100 >= p.contextPercent * e.contextWindow)
          LocalSignal.context,
        if (active && growth) LocalSignal.growth,
        if (active && e.lastInput >= p.inputLimit) LocalSignal.largeInput,
        if (active && e.repeatedTools >= p.toolLimit) LocalSignal.tools,
        if (active &&
            prompts.length >= 3 &&
            e.inputTokens >= p.inputLimit &&
            (e.cacheReported ||
                e.cacheReadTokens > 0 ||
                e.cacheWriteTokens > 0) &&
            (localCacheRate(e) ?? 100) < 10)
          LocalSignal.cache,
        if (standalone &&
            e.metadataOnly &&
            e.turns == 0 &&
            e.totalTokens == 0 &&
            e.toolCalls == 0)
          LocalSignal.empty,
        if (standalone &&
            e.hasTitle &&
            e.turns > 0 &&
            (newest[group(e)] ?? 0) > e.updatedAtMs)
          LocalSignal.duplicate,
        if (standalone && e.fileBytes >= p.largeMiB * 1024 * 1024)
          LocalSignal.largeFile,
        if (stale && !e.partial) LocalSignal.idle,
      ];
      final mark = preferences.marks.isEmpty || e.fromBackend
          ? null
          : preferences.marks[LocalPreferences.key(e)];
      final view = mark == -1
          ? LocalView.archived
          : mark != null && mark > time.millisecondsSinceEpoch
          ? LocalView.snoozed
          : signals.isNotEmpty
          ? LocalView.attention
          : LocalView.all;
      findings[e.identity] = LocalFinding(e, signals, view, idleDays);
    }
    return LocalInsights._(
      findings,
      paths.values.fold(0, (a, b) => a + b),
      unknown,
      partial,
    );
  }
}

String localSize(int bytes) {
  if (bytes <= 0) return '—';
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1 << 20) return '${(bytes / 1024).toStringAsFixed(1)} KiB';
  if (bytes < 1 << 30) return '${(bytes / (1 << 20)).toStringAsFixed(1)} MiB';
  return '${(bytes / (1 << 30)).toStringAsFixed(2)} GiB';
}
