import 'dart:convert';

/// Lightweight JSONC parser and surgical top-level key patcher that preserves
/// user comments (`//` and `/* ... */`), indentation, and line endings when
/// updating managed client configurations (OpenCode, Claude, Cursor, Copilot).
class JsoncEditor {
  const JsoncEditor._();

  static bool hasComments(String raw) {
    var inString = false;
    var escaped = false;
    for (var i = 0; i < raw.length; i++) {
      final ch = raw.codeUnitAt(i);
      if (inString) {
        if (escaped) {
          escaped = false;
        } else if (ch == 0x5C /* \ */) {
          escaped = true;
        } else if (ch == 0x22 /* " */) {
          inString = false;
        }
        continue;
      }
      if (ch == 0x22 /* " */) {
        inString = true;
        continue;
      }
      if (ch == 0x2F /* / */ && i + 1 < raw.length) {
        final next = raw.codeUnitAt(i + 1);
        if (next == 0x2F || next == 0x2A) return true;
      }
    }
    return false;
  }

  /// Strips `//` line comments, `/* ... */` block comments, and trailing
  /// commas before `}` or `]` outside JSON string literals.
  static String stripCommentsAndTrailingCommas(String raw) {
    final cleaned = raw.startsWith('\uFEFF') ? raw.substring(1) : raw;
    final noComments = StringBuffer();
    var inString = false;
    var escaped = false;
    var i = 0;
    while (i < cleaned.length) {
      final ch = cleaned.codeUnitAt(i);
      if (inString) {
        noComments.writeCharCode(ch);
        if (escaped) {
          escaped = false;
        } else if (ch == 0x5C) {
          escaped = true;
        } else if (ch == 0x22) {
          inString = false;
        }
        i++;
        continue;
      }
      if (ch == 0x22) {
        inString = true;
        noComments.writeCharCode(ch);
        i++;
        continue;
      }
      if (ch == 0x2F && i + 1 < cleaned.length) {
        final next = cleaned.codeUnitAt(i + 1);
        if (next == 0x2F) {
          i += 2;
          while (i < cleaned.length &&
              cleaned.codeUnitAt(i) != 0x0A &&
              cleaned.codeUnitAt(i) != 0x0D) {
            i++;
          }
          continue;
        }
        if (next == 0x2A) {
          i += 2;
          while (i + 1 < cleaned.length &&
              !(cleaned.codeUnitAt(i) == 0x2A &&
                  cleaned.codeUnitAt(i + 1) == 0x2F)) {
            if (cleaned.codeUnitAt(i) == 0x0A) noComments.writeCharCode(0x0A);
            i++;
          }
          i = i + 1 < cleaned.length ? i + 2 : cleaned.length;
          continue;
        }
      }
      noComments.writeCharCode(ch);
      i++;
    }

    // Remove trailing commas immediately before '}' or ']'.
    final s = noComments.toString();
    final out = StringBuffer();
    inString = false;
    escaped = false;
    for (var j = 0; j < s.length; j++) {
      final ch = s.codeUnitAt(j);
      if (inString) {
        out.writeCharCode(ch);
        if (escaped) {
          escaped = false;
        } else if (ch == 0x5C) {
          escaped = true;
        } else if (ch == 0x22) {
          inString = false;
        }
        continue;
      }
      if (ch == 0x22) {
        inString = true;
        out.writeCharCode(ch);
        continue;
      }
      if (ch == 0x2C /* , */) {
        var k = j + 1;
        while (k < s.length && _isWhitespace(s.codeUnitAt(k))) {
          k++;
        }
        if (k < s.length &&
            (s.codeUnitAt(k) == 0x7D /* } */ ||
                s.codeUnitAt(k) == 0x5D /* ] */)) {
          continue;
        }
      }
      out.writeCharCode(ch);
    }
    return out.toString();
  }

  static Map<String, Object?> parseObjectOrEmpty(String raw) {
    final stripped = stripCommentsAndTrailingCommas(raw);
    if (stripped.trim().isEmpty) return <String, Object?>{};
    final decoded = jsonDecode(stripped);
    if (decoded is! Map) {
      throw const FormatException('Configuration root must be a JSON object');
    }
    return Map<String, Object?>.from(decoded);
  }

  static String detectIndent(String raw) {
    for (final line in raw.split(RegExp(r'\r?\n'))) {
      if (line.trim().isEmpty) continue;
      if (line.startsWith('\t')) return '\t';
      final match = RegExp(r'^( +)"').firstMatch(line);
      if (match != null) {
        final spaces = match.group(1)!;
        if (spaces.length >= 4) return '    ';
        if (spaces.length >= 2) return '  ';
      }
    }
    return '  ';
  }

  static String _indentBlock(String encoded, String indent, String newline) {
    final lines = encoded.split('\n');
    if (lines.length <= 1) return encoded;
    final buf = StringBuffer(lines.first);
    for (var i = 1; i < lines.length; i++) {
      buf.write(newline);
      buf.write(indent);
      buf.write(lines[i]);
    }
    return buf.toString();
  }

  /// Surgically patches top-level keys of a JSON/JSONC object while preserving
  /// existing comments, blank lines, unrelated keys, indentation and newline
  /// style. Validates the result parses back cleanly before returning.
  static String patchTopLevel(
    String? existingRaw,
    Map<String, Object?> updates, {
    Set<String> removeKeys = const {},
  }) {
    final base = existingRaw == null
        ? ''
        : (existingRaw.startsWith('\uFEFF')
              ? existingRaw.substring(1)
              : existingRaw);
    final newline = base.contains('\r\n') ? '\r\n' : '\n';
    final indent = base.trim().isEmpty ? '  ' : detectIndent(base);
    final encoder = JsonEncoder.withIndent(indent);

    if (base.trim().isEmpty || !hasComments(base)) {
      final map = parseObjectOrEmpty(base);
      for (final k in removeKeys) {
        map.remove(k);
      }
      updates.forEach((k, v) => map[k] = v);
      return '${encoder.convert(map).replaceAll('\n', newline)}$newline';
    }

    // Locate the root '{' and matching '}' outside strings/comments.
    final rootOpen = _findNextToken(base, 0);
    if (rootOpen < 0 || base.codeUnitAt(rootOpen) != 0x7B /* { */) {
      throw const FormatException('Configuration root must be a JSON object');
    }
    final rootClose = _findMatchingBrace(base, rootOpen);
    if (rootClose < 0) {
      throw const FormatException('Unclosed JSONC root object');
    }

    final members = _scanTopLevelMembers(base, rootOpen + 1, rootClose);
    final handled = <String>{};
    final edits = <_TextEdit>[];

    // Process removals and in-place value replacements.
    for (var idx = 0; idx < members.length; idx++) {
      final m = members[idx];
      if (removeKeys.contains(m.key)) {
        handled.add(m.key);
        // Remove full line/span plus trailing comma if present, or preceding comma if last.
        var delStart = m.lineStart;
        var delEnd = m.commaIndex >= 0 ? _endOfLine(base, m.commaIndex + 1) : _endOfLine(base, m.valueEnd);
        if (m.commaIndex < 0 && idx > 0) {
          // Removing the final member: strip the previous kept member's trailing comma.
          for (var prev = idx - 1; prev >= 0; prev--) {
            if (!removeKeys.contains(members[prev].key)) {
              if (members[prev].commaIndex >= 0) {
                edits.add(_TextEdit(members[prev].commaIndex, members[prev].commaIndex + 1, ''));
              }
              break;
            }
          }
        }
        edits.add(_TextEdit(delStart, delEnd, ''));
      } else if (updates.containsKey(m.key)) {
        handled.add(m.key);
        final formatted = _indentBlock(
          encoder.convert(updates[m.key]),
          indent,
          newline,
        );
        edits.add(_TextEdit(m.valueStart, m.valueEnd, formatted));
      }
    }

    // Insert brand-new keys before rootClose.
    final additions = <MapEntry<String, Object?>>[
      for (final entry in updates.entries)
        if (!handled.contains(entry.key) && !removeKeys.contains(entry.key))
          entry,
    ];

    // Check if there is at least one remaining existing member needing a trailing comma.
    if (additions.isNotEmpty) {
      _MemberSpan? lastKept;
      for (final m in members) {
        if (!removeKeys.contains(m.key)) lastKept = m;
      }
      if (lastKept != null && lastKept.commaIndex < 0) {
        edits.add(_TextEdit(lastKept.valueEnd, lastKept.valueEnd, ','));
      }
      final insertBuf = StringBuffer();
      if (rootClose > 0 && base.codeUnitAt(rootClose - 1) != 0x0A) {
        insertBuf.write(newline);
      }
      for (var i = 0; i < additions.length; i++) {
        final entry = additions[i];
        final encodedKey = jsonEncode(entry.key);
        final encodedVal = _indentBlock(
          encoder.convert(entry.value),
          indent,
          newline,
        );
        insertBuf.write('$indent$encodedKey: $encodedVal');
        if (i + 1 < additions.length) insertBuf.write(',');
        insertBuf.write(newline);
      }
      edits.add(_TextEdit(rootClose, rootClose, insertBuf.toString()));
    }

    // Apply edits from back to front so offsets stay valid.
    edits.sort((a, b) => b.start.compareTo(a.start));
    var out = base;
    for (final e in edits) {
      out = out.replaceRange(e.start, e.end, e.replacement);
    }
    if (!out.endsWith('\n')) out = '$out$newline';

    // Validate the resulting JSONC parses cleanly.
    parseObjectOrEmpty(out);
    return out;
  }

  static bool _isWhitespace(int ch) =>
      ch == 0x20 || ch == 0x09 || ch == 0x0A || ch == 0x0D;

  static int _skipTrivia(String s, int i) {
    while (i < s.length) {
      final ch = s.codeUnitAt(i);
      if (_isWhitespace(ch)) {
        i++;
        continue;
      }
      if (ch == 0x2F && i + 1 < s.length) {
        final next = s.codeUnitAt(i + 1);
        if (next == 0x2F) {
          i += 2;
          while (i < s.length &&
              s.codeUnitAt(i) != 0x0A &&
              s.codeUnitAt(i) != 0x0D) {
            i++;
          }
          continue;
        }
        if (next == 0x2A) {
          i += 2;
          while (i + 1 < s.length &&
              !(s.codeUnitAt(i) == 0x2A && s.codeUnitAt(i + 1) == 0x2F)) {
            i++;
          }
          i = i + 1 < s.length ? i + 2 : s.length;
          continue;
        }
      }
      break;
    }
    return i;
  }

  static int _findNextToken(String s, int start) {
    final i = _skipTrivia(s, start);
    return i < s.length ? i : -1;
  }

  static int _scanStringEnd(String s, int quoteStart) {
    var i = quoteStart + 1;
    var escaped = false;
    while (i < s.length) {
      final ch = s.codeUnitAt(i);
      if (escaped) {
        escaped = false;
      } else if (ch == 0x5C) {
        escaped = true;
      } else if (ch == 0x22) {
        return i + 1;
      }
      i++;
    }
    return -1;
  }

  static int _findMatchingBrace(String s, int openIdx) {
    final openCh = s.codeUnitAt(openIdx);
    final closeCh = openCh == 0x7B ? 0x7D : 0x5D;
    var depth = 0;
    var i = openIdx;
    while (i < s.length) {
      i = _skipTrivia(s, i);
      if (i >= s.length) break;
      final ch = s.codeUnitAt(i);
      if (ch == 0x22) {
        final end = _scanStringEnd(s, i);
        if (end < 0) return -1;
        i = end;
        continue;
      }
      if (ch == openCh) {
        depth++;
      } else if (ch == closeCh) {
        depth--;
        if (depth == 0) return i;
      }
      i++;
    }
    return -1;
  }

  static int _scanValueEnd(String s, int start) {
    if (start >= s.length) return -1;
    final ch = s.codeUnitAt(start);
    if (ch == 0x22) return _scanStringEnd(s, start);
    if (ch == 0x7B || ch == 0x5B) {
      final close = _findMatchingBrace(s, start);
      return close < 0 ? -1 : close + 1;
    }
    var i = start;
    while (i < s.length) {
      final c = s.codeUnitAt(i);
      if (_isWhitespace(c) || c == 0x2C || c == 0x7D || c == 0x5D || c == 0x2F) {
        break;
      }
      i++;
    }
    return i;
  }

  static int _lineStartOf(String s, int idx) {
    var i = idx;
    while (i > 0 && s.codeUnitAt(i - 1) != 0x0A) {
      i--;
    }
    return i;
  }

  static int _endOfLine(String s, int idx) {
    var i = idx;
    while (i < s.length && s.codeUnitAt(i) != 0x0A) {
      if (s.codeUnitAt(i) == 0x7D /* } */) return i;
      i++;
    }
    if (i < s.length && s.codeUnitAt(i) == 0x0A) i++;
    return i;
  }

  static List<_MemberSpan> _scanTopLevelMembers(
    String s,
    int start,
    int rootClose,
  ) {
    final result = <_MemberSpan>[];
    var i = start;
    while (i < rootClose) {
      i = _skipTrivia(s, i);
      if (i >= rootClose) break;
      if (s.codeUnitAt(i) != 0x22) break;
      final keyStart = i;
      final keyEnd = _scanStringEnd(s, keyStart);
      if (keyEnd < 0 || keyEnd >= rootClose) break;
      final key = jsonDecode(s.substring(keyStart, keyEnd)) as String;
      final colon = _skipTrivia(s, keyEnd);
      if (colon >= rootClose || s.codeUnitAt(colon) != 0x3A /* : */) break;
      final valStart = _skipTrivia(s, colon + 1);
      final valEnd = _scanValueEnd(s, valStart);
      if (valEnd < 0 || valEnd > rootClose) break;
      final afterVal = _skipTrivia(s, valEnd);
      var commaIndex = -1;
      if (afterVal < rootClose && s.codeUnitAt(afterVal) == 0x2C) {
        commaIndex = afterVal;
        i = afterVal + 1;
      } else {
        i = afterVal;
      }
      result.add(
        _MemberSpan(
          key: key,
          lineStart: _lineStartOf(s, keyStart),
          valueStart: valStart,
          valueEnd: valEnd,
          commaIndex: commaIndex,
        ),
      );
    }
    return result;
  }
}

class _MemberSpan {
  const _MemberSpan({
    required this.key,
    required this.lineStart,
    required this.valueStart,
    required this.valueEnd,
    required this.commaIndex,
  });

  final String key;
  final int lineStart;
  final int valueStart;
  final int valueEnd;
  final int commaIndex;
}

class _TextEdit {
  const _TextEdit(this.start, this.end, this.replacement);
  final int start;
  final int end;
  final String replacement;
}
