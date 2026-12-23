import 'dart:convert';
import 'dart:io';

import 'codex_toml.dart';

enum McpClientFormat {
  generic('generic'),
  antigravity('antigravity'),
  claudeCode('claude'),
  codex('codex');

  const McpClientFormat(this.id);
  final String id;

  bool get supportsLocalInstall => this != generic;

  String get displayLabel => switch (this) {
    generic => 'JSON',
    antigravity => 'Antigravity',
    claudeCode => 'Claude Code',
    codex => 'Codex',
  };

  String? get relativePathHint => switch (this) {
    generic => null,
    antigravity => '~/.gemini/antigravity/mcp_config.json',
    claudeCode => '~/.claude.json',
    codex => '~/.codex/config.toml',
  };
}

typedef McpLocalClientStatus = ({
  McpClientFormat format,
  String filePath,
  bool fileExists,
  bool entryConfigured,
});

String formatMcpClientSnippet({
  required McpClientFormat format,
  required String clientName,
  required String address,
  required String token,
}) {
  switch (format) {
    case McpClientFormat.antigravity:
      return const JsonEncoder.withIndent('  ').convert({
        'mcpServers': {
          clientName: {
            'serverUrl': address,
            'headers': {'Authorization': 'Bearer $token'},
          },
        },
      });
    case McpClientFormat.claudeCode:
      return const JsonEncoder.withIndent('  ').convert({
        'mcpServers': {
          clientName: {
            'type': 'http',
            'url': address,
            'headers': {'Authorization': 'Bearer $token'},
          },
        },
      });
    case McpClientFormat.codex:
      final safeUrl = _escapeTomlString(address);
      final safeAuth = _escapeTomlString('Bearer $token');
      return [
        '[mcp_servers.$clientName]',
        'url = "$safeUrl"',
        'http_headers = { Authorization = "$safeAuth" }',
      ].join('\n');
    case McpClientFormat.generic:
      return const JsonEncoder.withIndent('  ').convert({
        'mcpServers': {
          clientName: {
            'url': address,
            'headers': {'Authorization': 'Bearer $token'},
          },
        },
      });
  }
}

String _escapeTomlString(String value) =>
    value.replaceAll(r'\', r'\\').replaceAll('"', r'\"');

class McpClientInstaller {
  const McpClientInstaller({this.homeDirectoryOverride});

  final Directory? homeDirectoryOverride;

  Directory? resolveHomeDirectory() {
    if (homeDirectoryOverride != null) return homeDirectoryOverride;
    final env = Platform.environment;
    final candidate = Platform.isWindows
        ? (env['USERPROFILE'] ?? env['HOME'])
        : env['HOME'];
    if (candidate == null || candidate.trim().isEmpty) return null;
    return Directory(candidate.trim());
  }

  File? resolveConfigFile(McpClientFormat format) {
    if (!format.supportsLocalInstall) return null;
    final home = resolveHomeDirectory();
    if (home == null) return null;
    final sep = Platform.pathSeparator;
    final path = switch (format) {
      McpClientFormat.antigravity =>
        '${home.path}$sep.gemini${sep}antigravity${sep}mcp_config.json',
      McpClientFormat.claudeCode => '${home.path}$sep.claude.json',
      McpClientFormat.codex => '${home.path}$sep.codex${sep}config.toml',
      McpClientFormat.generic => '',
    };
    return path.isEmpty ? null : File(path);
  }

  Future<List<McpLocalClientStatus>> inspectAll(String clientName) async {
    final results = <McpLocalClientStatus>[];
    for (final format in McpClientFormat.values) {
      if (!format.supportsLocalInstall) continue;
      final status = await inspect(format, clientName);
      if (status != null) results.add(status);
    }
    return results;
  }

  Future<McpLocalClientStatus?> inspect(
    McpClientFormat format,
    String clientName,
  ) async {
    final file = resolveConfigFile(format);
    if (file == null) return null;
    final exists = file.existsSync();
    if (!exists) {
      return (
        format: format,
        filePath: file.path,
        fileExists: false,
        entryConfigured: false,
      );
    }
    try {
      final content = file.readAsStringSync();
      final configured = format == McpClientFormat.codex
          ? _hasCodexSection(content, clientName)
          : _hasJsonServer(content, clientName);
      return (
        format: format,
        filePath: file.path,
        fileExists: true,
        entryConfigured: configured,
      );
    } catch (_) {
      return (
        format: format,
        filePath: file.path,
        fileExists: true,
        entryConfigured: false,
      );
    }
  }

  Future<void> install({
    required McpClientFormat format,
    required String clientName,
    required String address,
    required String token,
  }) async {
    if (!format.supportsLocalInstall) {
      throw const FormatException('Unsupported local install format');
    }
    if (token.trim().isEmpty || token == '<MCP_TOKEN>') {
      throw const FormatException('A live issued token is required to write');
    }
    final file = resolveConfigFile(format);
    if (file == null) {
      throw const FileSystemException('Home directory unavailable');
    }
    file.parent.createSync(recursive: true);
    final exists = file.existsSync();
    final existing = exists ? file.readAsStringSync() : '';

    final updated = switch (format) {
      McpClientFormat.antigravity => mergeJsonServer(existing, clientName, {
        'serverUrl': address,
        'headers': {'Authorization': 'Bearer $token'},
      }),
      McpClientFormat.claudeCode => mergeJsonServer(existing, clientName, {
        'type': 'http',
        'url': address,
        'headers': {'Authorization': 'Bearer $token'},
      }),
      McpClientFormat.codex => _mergeCodexToml(
        existing,
        clientName,
        address,
        token,
      ),
      McpClientFormat.generic => existing,
    };

    final backupContent = exists
        ? _redactBackupContent(format, existing, clientName)
        : null;
    await _atomicWriteWithBackup(
      file,
      existing: backupContent,
      content: updated,
    );
  }

  Future<bool> uninstall({
    required McpClientFormat format,
    required String clientName,
  }) async {
    final file = resolveConfigFile(format);
    if (file == null || !file.existsSync()) return false;
    final existing = file.readAsStringSync();
    final String? updated = format == McpClientFormat.codex
        ? _removeCodexToml(existing, clientName)
        : removeJsonServer(existing, clientName);
    if (updated == null) return false;
    final backupContent = _redactBackupContent(format, existing, clientName);
    await _atomicWriteWithBackup(
      file,
      existing: backupContent,
      content: updated,
    );
    return true;
  }

  static String _stripBom(String raw) =>
      raw.startsWith('\uFEFF') ? raw.substring(1) : raw;

  static bool _hasJsonServer(String raw, String clientName) {
    final normalized = _stripBom(raw);
    if (normalized.trim().isEmpty) return false;
    final decoded = jsonDecode(normalized);
    if (decoded is! Map) return false;
    final servers = decoded['mcpServers'];
    return servers is Map && servers.containsKey(clientName);
  }

  static String mergeJsonServer(
    String raw,
    String clientName,
    Map<String, Object?> entry, {
    String group = 'mcpServers',
  }) {
    final normalized = _stripBom(raw);
    final Map<String, Object?> root;
    if (normalized.trim().isEmpty) {
      root = <String, Object?>{};
    } else {
      final decoded = jsonDecode(normalized);
      if (decoded is! Map) {
        throw const FormatException(
          'Existing configuration root is not a JSON object',
        );
      }
      root = Map<String, Object?>.from(decoded);
    }
    final existingServers = root[group];
    if (root.containsKey(group) && existingServers is! Map) {
      throw const FormatException('Invalid MCP configuration');
    }
    final servers = existingServers is Map
        ? Map<String, Object?>.from(existingServers)
        : <String, Object?>{};
    servers[clientName] = entry;
    root[group] = servers;
    return '${const JsonEncoder.withIndent('  ').convert(root)}\n';
  }

  static String? removeJsonServer(
    String raw,
    String clientName, {
    String group = 'mcpServers',
  }) {
    final normalized = _stripBom(raw);
    if (normalized.trim().isEmpty) return null;
    final decoded = jsonDecode(normalized);
    if (decoded is! Map) {
      throw const FormatException(
        'Existing configuration root is not a JSON object',
      );
    }
    final root = Map<String, Object?>.from(decoded);
    final existingServers = root[group];
    if (existingServers is! Map || !existingServers.containsKey(clientName)) {
      return null;
    }
    final servers = Map<String, Object?>.from(existingServers)
      ..remove(clientName);
    root[group] = servers;
    return '${const JsonEncoder.withIndent('  ').convert(root)}\n';
  }

  static bool _hasCodexSection(String raw, String clientName) =>
      CodexToml.parse(raw).contains('mcp_servers', clientName);

  static String _mergeCodexToml(
    String raw,
    String clientName,
    String address,
    String token,
  ) {
    final block = formatMcpClientSnippet(
      format: McpClientFormat.codex,
      clientName: clientName,
      address: address,
      token: token,
    );
    return CodexToml.parse(raw)
        .replaceSection('mcp_servers', clientName, section: block);
  }

  static String? _removeCodexToml(String raw, String clientName) {
    final doc = CodexToml.parse(raw);
    if (!doc.contains('mcp_servers', clientName)) return null;
    return doc.replaceSection('mcp_servers', clientName);
  }

  static String _redactBackupContent(
    McpClientFormat format,
    String existing,
    String clientName,
  ) {
    if (format == McpClientFormat.codex) {
      final bearerPattern = RegExp(
        r'''Bearer\s+(?:\\.|[^"'\r\n])+''',
        caseSensitive: false,
      );
      return CodexToml.parse(existing).replaceSection(
        'mcp_servers',
        clientName,
        transformMember: (text) =>
            text.replaceAll(bearerPattern, 'Bearer <REDACTED>'),
      );
    }
    try {
      final normalized = _stripBom(existing);
      if (normalized.trim().isEmpty) return existing;
      final decoded = jsonDecode(normalized);
      if (decoded is! Map) return existing;
      final servers = decoded['mcpServers'];
      if (servers is! Map) return existing;
      final entry = servers[clientName];
      if (entry is! Map) return existing;
      final headers = entry['headers'];
      if (headers is! Map) return existing;

      var changed = false;
      final redactedHeaders = Map<String, Object?>.from(headers);
      for (final key in redactedHeaders.keys.toList()) {
        if (key.toLowerCase() == 'authorization' &&
            redactedHeaders[key] is String) {
          final current = (redactedHeaders[key] as String).trimLeft();
          redactedHeaders[key] = current.toLowerCase().startsWith('bearer ')
              ? 'Bearer <REDACTED>'
              : '<REDACTED>';
          changed = true;
        }
      }
      if (!changed) return existing;
      final root = Map<String, Object?>.from(decoded);
      final nextServers = Map<String, Object?>.from(servers);
      final nextEntry = Map<String, Object?>.from(entry)
        ..['headers'] = redactedHeaders;
      nextServers[clientName] = nextEntry;
      root['mcpServers'] = nextServers;
      return '${const JsonEncoder.withIndent('  ').convert(root)}\n';
    } catch (_) {
      return existing;
    }
  }

  static int _tempSeq = 0;

  static File _uniqueSibling(File target, String suffix) => File(
    '${target.path}.ackwrap.$pid.${DateTime.now().microsecondsSinceEpoch}.${_tempSeq++}.$suffix',
  );

  static Future<void> _atomicWriteWithBackup(
    File target, {
    required String? existing,
    required String content,
  }) async {
    if (existing != null) {
      final backup = File('${target.path}.ackwrap.bak');
      _writeRestrictedAtomicSync(backup, existing);
    }
    _writeRestrictedAtomicSync(target, content);
  }

  static void _writeRestrictedAtomicSync(File target, String content) {
    final temp = _uniqueSibling(target, 'tmp');
    var tempPlaced = false;
    try {
      temp.createSync(exclusive: true);
      _restrictPermissionsSync(temp);
      temp.writeAsStringSync(content, flush: true);

      try {
        temp.renameSync(target.path);
        tempPlaced = true;
      } on FileSystemException {
        if (!target.existsSync()) rethrow;
        final prev = _uniqueSibling(target, 'prev');
        target.renameSync(prev.path);
        try {
          temp.renameSync(target.path);
          tempPlaced = true;
        } catch (_) {
          if (prev.existsSync() && !target.existsSync()) {
            try {
              prev.renameSync(target.path);
            } catch (_) {}
          }
          rethrow;
        }
        try {
          if (prev.existsSync()) prev.deleteSync();
        } catch (_) {}
      }
      _restrictPermissionsSync(target);
    } finally {
      if (!tempPlaced && temp.existsSync()) {
        try {
          temp.deleteSync();
        } catch (_) {}
      }
    }
  }

  static void _restrictPermissionsSync(File file) {
    if (Platform.isWindows) return;
    final result = Process.runSync('chmod', ['600', file.path]);
    if (result.exitCode != 0) {
      throw FileSystemException(
        'Failed to restrict permissions on ${file.path}: ${result.stderr}',
        file.path,
      );
    }
  }
}
