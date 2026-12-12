part of 'acktier_page.dart';

// Ackwrap returns a rolling text window. The SDK deduplicates entries but
// forgets its keys on clear, so skip the cleared batch until it rolls out.
class _AckTierLogWindow {
  static final _line = RegExp(r'^(\S+) \[(\w+)\] (.*)$');
  Set<String> _snapshot = {};
  Set<String> _cleared = {};

  void clear() => _cleared = _snapshot;

  Iterable<tier.Json> update(String text) sync* {
    _snapshot = const LineSplitter().convert(text).toSet();
    _cleared.retainAll(_snapshot);
    for (final line in _snapshot) {
      if (_cleared.contains(line) || line.trim().isEmpty) continue;
      final match = _line.firstMatch(line);
      yield {
        'time': match?[1] ?? '',
        'level': match?[2] ?? 'INFO',
        'source': 'core.acktier',
        'message': match?[3] ?? line,
      };
    }
  }
}

// The SDK log table reserves non-wrapping columns for time, level and tag.
tier.LogEntryRecord _compactLog(tier.LogEntryRecord entry) =>
    (time: entry.time, level: entry.level, tag: 'AT', message: entry.message);
