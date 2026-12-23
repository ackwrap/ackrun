import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'ai_local_sessions.dart';

/// Only run the executable paired with an installed panel. An executable on
/// PATH or in a project directory is never a local session reader.
String? localAgentProgram(String panel, String platform) {
  if (platform == 'windows') {
    final match = RegExp(
      r'^(.*)\\Panel\\[^\\]+\\ackwrap_desktop\.exe$',
      caseSensitive: false,
    ).firstMatch(panel);
    if (match != null) return '${match[1]}\\ackwrap.exe';
  }
  if (platform == 'macos' &&
      panel == '/Applications/Ackwrap.app/Contents/MacOS/Ackwrap') {
    return '/Library/Ackwrap/ackwrap';
  }
  if (platform == 'linux' &&
      panel == '/usr/lib/ackwrap/panel/ackwrap_desktop') {
    return '/usr/bin/ackwrap';
  }
  return null;
}

class AiLocalReport {
  AiLocalReport(this.program);
  factory AiLocalReport.installed() => AiLocalReport(
    localAgentProgram(Platform.resolvedExecutable, Platform.operatingSystem),
  );

  final String? program;
  final _running = <Process>{};
  Process? _preview;
  int _previewRevision = 0;
  int _generation = 0;

  void cancel() {
    _generation++;
    for (final process in _running) {
      process.kill();
    }
  }

  Future<TransferableTypedData> _read([AiLocalSessionEntry? preview]) async {
    final generation = _generation;
    final ticket = preview == null ? null : ++_previewRevision;
    if (preview != null) _preview?.kill();
    final process = await Process.start(program!, [
      preview == null ? 'local-agent-report' : 'local-agent-preview',
    ]);
    if (generation != _generation ||
        (ticket != null && ticket != _previewRevision)) {
      process.kill();
      throw const FormatException();
    }
    _running.add(process);
    if (preview != null) _preview = process;
    final timer = Timer(const Duration(minutes: 3), process.kill);
    try {
      // Never return a truncated report: it would undercount usage.
      final limit = preview == null ? 64 << 20 : 1 << 20;
      final chunks = <Uint8List>[];
      var size = 0;
      final output = process.stdout.forEach((bytes) {
        size += bytes.length;
        if (size > limit) throw const FormatException();
        chunks.add(bytes is Uint8List ? bytes : Uint8List.fromList(bytes));
      });
      final errors = process.stderr.drain<void>();
      if (preview != null) {
        process.stdin.add(
          utf8.encode(
            jsonEncode({'id': preview.sessionId, 'path': preview.filePath}),
          ),
        );
      }
      await Future.wait<void>([
        output,
        errors,
        process.stdin.close().then<void>((_) {}),
      ], eagerError: true);
      if (await process.exitCode != 0 ||
          generation != _generation ||
          (ticket != null && ticket != _previewRevision)) {
        throw const FormatException();
      }
      return TransferableTypedData.fromList(chunks);
    } catch (_) {
      process.kill();
      rethrow;
    } finally {
      _running.remove(process);
      if (identical(_preview, process)) _preview = null;
      timer.cancel();
    }
  }

  Future<List<AiLocalSessionEntry>> scan(String untitled) async {
    if (program == null) {
      return Isolate.run(
        () => scanLocalNativeSessions(untitled: untitled, maxFiles: 0x7fffffff),
      );
    }
    return parseReport(await _read(), untitled);
  }

  // Keep decoding and mapping a large history off the UI isolate.
  static Future<List<AiLocalSessionEntry>> parseReport(
    TransferableTypedData raw,
    String untitled,
  ) =>
      Isolate.run(() => parse(_decode(raw)['sessions'], untitled, local: true));

  static Map _decode(TransferableTypedData raw) =>
      utf8.decoder.fuse(json.decoder).convert(raw.materialize().asUint8List())
          as Map;

  static List<AiLocalSessionEntry> parse(
    Object? rows,
    String untitled, {
    bool local = false,
  }) {
    if (rows is! List) throw const FormatException();
    return [
      for (final row in rows)
        AiLocalSessionEntry.fromJson(
          row is Map<String, dynamic>
              ? row
              : Map<String, dynamic>.from(row as Map),
          untitled: untitled,
          localReport: local,
        ),
    ];
  }

  Future<List<AiLocalSessionMessage>> preview(AiLocalSessionEntry item) async {
    if (!item.localReport || program == null) throw const FormatException();
    final result = _decode(await _read(item));
    return AiLocalSessionEntry.fromJson({
      'preview_messages': result['local_agents_preview'],
    }).previewMessages;
  }
}
