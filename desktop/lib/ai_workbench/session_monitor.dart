import 'dart:async';
import 'dart:io';

import 'ai_local_insights.dart';
import 'ai_local_sessions.dart';
import 'ai_model_metadata.dart';
import 'native_compaction.dart';

enum MonitorOrder { pressure, recent, growth, tokens }

class ContextReading {
  ContextReading(this.item, {this.native, this.awaitingSample = false});
  final AiLocalSessionEntry item;
  final NativeWindow? native;
  final bool awaitingSample;
  int get used => awaitingSample ? 0 : native?.used ?? item.lastInput;
  bool get estimatedLimit => native == null && item.contextWindow <= 0;
  late final int limit =
      native?.limit ??
      (item.contextWindow > 0
          ? item.contextWindow
          : lookupKnownModelMetadata(item.model)?.contextWindow ?? 0);
  int? get percent =>
      !awaitingSample &&
          !item.partial &&
          limit > 0 &&
          (used > 0 || native != null)
      ? used * 100 ~/ limit
      : null;
  int get remaining => (limit - used).clamp(0, limit);
  int get growth {
    final samples = item.recentInputs;
    if (item.partial || samples.length < 3 || samples.last != used) return 0;
    for (var i = 1; i < samples.length; i++) {
      if (samples[i] <= samples[i - 1]) return 0;
    }
    return (samples.last - samples.first) ~/ (samples.length - 1);
  }

  int? get callsLeft =>
      limit > 0 && growth > 0 ? (remaining / growth).ceil() : null;
}

class CompactAttempt {
  CompactAttempt(this.before, this.started);
  final ContextReading before;
  final DateTime started;
  CompactState state = CompactState.checking;
  int? after;
  DateTime? finished;
  void observeBoundary(int used) {
    if (state == CompactState.pending || state == CompactState.timedOut) {
      state = CompactState.completed;
      finished = DateTime.now();
    }
    if (state == CompactState.completed && used > 0) after ??= used;
  }

  bool get working =>
      state == CompactState.checking ||
      state == CompactState.pending ||
      state == CompactState.waiting;
}

/// Owns only the signed-in user's workbench lifetime. The installed reader
/// remains the single writer of the snapshot. A watch never reads a prompt.
class SessionMonitor {
  SessionMonitor({
    required this.changed,
    required this.refresh,
    required this.alert,
    this.interval = const Duration(seconds: 10),
  });
  final Duration interval;
  final void Function() changed;
  final bool Function() refresh;
  final void Function(int) alert;
  final attempts = <String, CompactAttempt>{};
  final _native = <String, NativeWindow>{};
  final _alerts = <String>{};
  final _watch = <String, StreamSubscription<FileSystemEvent>>{};
  final _active = <String>{};
  Map<String, LocalFinding> _items = {};
  MonitorOptions _options = const MonitorOptions();
  NativeCompaction? _client;
  Timer? _timer;
  bool _dirty = false;
  int _generation = 0;
  int _sample = 0;
  DateTime _enabledAt = DateTime.now();

  ContextReading read(AiLocalSessionEntry item) {
    final attempt = attempts[item.identity];
    final native = _native[item.identity];
    return ContextReading(
      item,
      native: native,
      awaitingSample:
          attempt != null &&
          attempt.state == CompactState.completed &&
          attempt.after == null &&
          item.compactions <= attempt.before.item.compactions &&
          (native == null ||
              native.compactions <= (attempt.before.native?.compactions ?? 0)),
    );
  }

  static bool visible(LocalFinding f) =>
      !f.item.fromBackend &&
      f.view != LocalView.archived &&
      f.view != LocalView.snoozed;

  bool warning(LocalFinding f) {
    if (!visible(f) ||
        f.item.partial ||
        f.signals.contains(LocalSignal.idle) ||
        f.item.updatedAtMs <= 0 ||
        f.item.updatedAtMs > DateTime.now().millisecondsSinceEpoch) {
      return false;
    }
    final reading = read(f.item);
    if (reading.awaitingSample) return false;
    final pct = reading.percent;
    return pct == null
        ? f.signals.contains(LocalSignal.largeInput)
        : pct >= _options.warning;
  }

  void reset() {
    _generation++;
    _sample++;
    _timer?.cancel();
    _timer = null;
    for (final watch in _watch.values) {
      unawaited(watch.cancel());
    }
    _watch.clear();
    _alerts.clear();
    _native.clear();
    _items = {};
    _dirty = false;
    _client = null;
    attempts.clear();
    _options = const MonitorOptions();
  }

  /// A restored snapshot only establishes the baseline. Auto actions are
  /// considered after a *new* local request, never on startup or repricing.
  void update({
    required LocalInsights insights,
    required MonitorOptions options,
    required NativeCompaction client,
    required bool fresh,
    Directory? home,
  }) {
    final previous = _items;
    final configChanged =
        options.enabled != _options.enabled ||
        options.codexPort != _options.codexPort ||
        options.openCodePort != _options.openCodePort ||
        options.automatic != _options.automatic ||
        options.autoClients.length != _options.autoClients.length ||
        !options.autoClients.containsAll(_options.autoClients);
    if (configChanged) {
      reset();
      _enabledAt = DateTime.now();
    }
    _client = client;
    _options = options;
    _items = insights.findings;
    final sample = ++_sample;
    attempts.removeWhere((key, attempt) {
      if (attempt.state != CompactState.waiting) return false;
      final f = _items[key];
      return f == null ||
          !visible(f) ||
          f.item.partial ||
          f.item.updatedAtMs != attempt.before.item.updatedAtMs ||
          f.item.compactions != attempt.before.item.compactions ||
          f.item.filePath != attempt.before.item.filePath;
    });
    _alerts.removeWhere((key) => !_items.containsKey(key));
    _native.removeWhere(
      (k, _) => _items[k]?.item.updatedAtMs != previous[k]?.item.updatedAtMs,
    );
    if (fresh) {
      for (final entry in attempts.entries) {
        final item = _items[entry.key]?.item;
        final action = entry.value;
        if (item == null ||
            item.partial ||
            item.filePath != action.before.item.filePath ||
            item.compactions <= action.before.item.compactions) {
          continue;
        }
        action.observeBoundary(
          action.before.native == null ? item.lastInput : 0,
        );
      }
    }
    if (!options.enabled) return;
    _watchSources(home);
    _startTimer();
    if (fresh) unawaited(_evaluate(previous, sample));
  }

  void _watchSources(Directory? home) {
    final dirs = <String>{};
    final recursive = Platform.isWindows || Platform.isMacOS;
    void add(Directory dir) =>
        dirs.add(dir.absolute.uri.normalizePath().toFilePath());
    if (home != null) {
      final grok = Platform.environment['GROK_HOME'];
      add(
        Directory(
          grok != null && Directory(grok).isAbsolute
              ? '$grok/sessions'
              : '${home.path}/.grok/sessions',
        ),
      );
      for (final relative in [
        '.codex/sessions',
        '.claude/projects',
        '.cursor/projects',
        '.cursor/chats',
        '.gemini/antigravity-cli',
        '.local/share/opencode',
      ]) {
        add(Directory('${home.path}/$relative'));
      }
    }
    for (final f in _items.values) {
      if (f.item.filePath.isNotEmpty && !f.item.fromBackend) {
        add(File(f.item.filePath).parent);
      }
    }
    if (recursive) {
      // One recursive subscription covers all dated folders beneath a root.
      dirs.removeWhere((path) {
        var parent = Directory(path).parent;
        while (parent.parent.path != parent.path) {
          if (dirs.contains(parent.uri.toFilePath())) return true;
          parent = parent.parent;
        }
        return false;
      });
    }
    for (final old in _watch.keys.where((k) => !dirs.contains(k)).toList()) {
      unawaited(_watch.remove(old)!.cancel());
    }
    for (final path in dirs) {
      if (_watch.containsKey(path)) continue;
      try {
        final dir = Directory(path);
        if (!dir.existsSync()) continue;
        final generation = _generation;
        _watch[path] = dir
            .watch(recursive: recursive)
            .listen(
              (event) {
                if (generation != _generation) return;
                if (event.isDirectory ||
                    event.path.endsWith(
                      '${Platform.pathSeparator}summary.json',
                    ) ||
                    RegExp(r'\.(jsonl(\.zst)?|db|vscdb)(-wal)?$')
                        .hasMatch(event.path)) {
                  _dirty = true;
                }
              },
              onError: (Object _) {
                if (generation == _generation) _watch.remove(path);
              },
              onDone: () {
                if (generation == _generation) _watch.remove(path);
              },
              cancelOnError: true,
            );
      } on FileSystemException {
        // A project directory may have been moved since the last scan.
      }
    }
  }

  void _startTimer() {
    _timer ??= Timer.periodic(interval, (timer) {
      var pending = false;
      for (final a in attempts.values) {
        if (a.state == CompactState.waiting && !_dirty) {
          if (DateTime.now().difference(a.started) >=
              const Duration(minutes: 3)) {
            a.state = CompactState.busy;
            changed();
          } else {
            unawaited(compact(a.before.item, automatic: true, retry: true));
          }
        }
        if (a.state != CompactState.pending) continue;
        if (DateTime.now().difference(a.started) > const Duration(minutes: 3)) {
          a.state = CompactState.timedOut;
          changed();
        } else {
          pending = true;
        }
      }
      if ((_dirty || pending) && refresh()) _dirty = false;
      if (!_options.enabled && !pending && !_dirty) {
        timer.cancel();
        _timer = null;
      }
    });
  }

  Future<void> _evaluate(Map<String, LocalFinding> previous, int sample) async {
    final candidates =
        _items.values
            .where(
              (f) =>
                  visible(f) &&
                  !f.item.partial &&
                  !f.signals.contains(LocalSignal.idle) &&
                  f.item.updatedAtMs > 0 &&
                  f.item.updatedAtMs <= DateTime.now().millisecondsSinceEpoch,
            )
            .toList()
          ..sort((a, b) => b.item.updatedAtMs.compareTo(a.item.updatedAtMs));
    final client = _client!;
    final options = _options;
    var notices = 0;
    var probes = 0;
    for (final finding in candidates) {
      final e = finding.item;
      final key = e.identity;
      if (e.client == 'opencode' && probes++ < 10) {
        final usage = await client.window(e);
        if (sample != _sample) return;
        if (usage == null) {
          _native.remove(key);
        } else {
          _native[key] = usage;
          final action = attempts[key];
          final baseline = action?.before.native;
          if (action != null &&
              baseline != null &&
              usage.compactions > baseline.compactions) {
            action.observeBoundary(usage.used);
          }
        }
      }
      final reading = read(e);
      final pct = reading.percent ?? 0;
      if (warning(finding)) {
        if (_alerts.add(key)) notices++;
      } else {
        _alerts.remove(key);
      }
      final prior = previous[key]?.item;
      if (pct < options.automatic ||
          reading.estimatedLimit ||
          (e.client == 'opencode' && reading.native == null) ||
          (prior != null &&
              (prior.compactions != e.compactions ||
                  (prior.lastInput == e.lastInput &&
                      prior.totalTokens == e.totalTokens))) ||
          !options.autoClients.contains(e.client) ||
          e.updatedAtMs <= _enabledAt.millisecondsSinceEpoch ||
          e.updatedAtMs <= (prior?.updatedAtMs ?? 0) ||
          !NativeCompaction.supports(e)) {
        continue;
      }
      final last = attempts[key];
      if (last != null &&
          (last.working ||
              DateTime.now().difference(last.started).inMinutes <
                  options.cooldown)) {
        continue;
      }
      unawaited(compact(e, automatic: true));
    }
    if (notices > 0) alert(notices);
    if (probes > 0) changed();
  }

  // Usage drill-downs can still hold a snapshot from before a refresh.
  bool supportsCompaction(AiLocalSessionEntry e) {
    final f = _items[e.identity];
    return f != null &&
        visible(f) &&
        !f.item.partial &&
        !f.item.metadataOnly &&
        f.item.filePath == e.filePath &&
        f.item.updatedAtMs == e.updatedAtMs &&
        f.item.compactions == e.compactions &&
        NativeCompaction.supports(e);
  }

  Future<void> compact(
    AiLocalSessionEntry e, {
    bool automatic = false,
    bool retry = false,
  }) async {
    final key = e.identity;
    final client = _client;
    final generation = _generation;
    bool current() => generation == _generation && supportsCompaction(e);

    final last = attempts[key];
    if (client == null ||
        (automatic &&
            (!_options.enabled || !_options.autoClients.contains(e.client))) ||
        !current() ||
        (retry ? last?.state != CompactState.waiting : last?.working == true) ||
        !_active.add(key)) {
      return;
    }
    final attempt = retry ? last! : CompactAttempt(read(e), DateTime.now());
    if (!retry) {
      attempts[key] = attempt;
      changed();
    }
    try {
      final result = await client.compact(
        e,
        current: current,
        minimumPercent: automatic ? _options.automatic : null,
      );
      if (generation != _generation || attempts[key] != attempt) return;
      attempt.state = automatic && current() && result == CompactState.busy
          ? CompactState.waiting
          : result;
      if (result == CompactState.completed || result == CompactState.pending) {
        _dirty = !refresh();
        _startTimer();
      }
      if (!attempt.working) attempt.finished = DateTime.now();
    } finally {
      _active.remove(key);
      if (generation == _generation) changed();
    }
  }
}
