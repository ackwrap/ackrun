import 'dart:convert';
import 'dart:io';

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
      McpClientFormat.antigravity => _mergeJsonServer(
        existing,
        clientName,
        {
          'serverUrl': address,
          'headers': {'Authorization': 'Bearer $token'},
        },
      ),
      McpClientFormat.claudeCode => _mergeJsonServer(
        existing,
        clientName,
        {
          'type': 'http',
          'url': address,
          'headers': {'Authorization': 'Bearer $token'},
        },
      ),
      McpClientFormat.codex => _mergeCodexToml(
        existing,
        clientName,
        address,
        token,
      ),
      McpClientFormat.generic => existing,
    };

    await _atomicWriteWithBackup(file, existing: exists ? existing : null, content: updated);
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
        : _removeJsonServer(existing, clientName);
    if (updated == null) return false;
    await _atomicWriteWithBackup(file, existing: existing, content: updated);
    return true;
  }

  static bool _hasJsonServer(String raw, String clientName) {
    if (raw.trim().isEmpty) return false;
    final decoded = jsonDecode(raw);
    if (decoded is! Map) return false;
    final servers = decoded['mcpServers'];
    return servers is Map && servers.containsKey(clientName);
  }

  static String _mergeJsonServer(
    String raw,
    String clientName,
    Map<String, Object?> entry,
  ) {
    final Map<String, Object?> root;
    if (raw.trim().isEmpty) {
      root = <String, Object?>{};
    } else {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        throw const FormatException('Existing configuration root is not a JSON object');
      }
      root = Map<String, Object?>.from(decoded);
    }
    final existingServers = root['mcpServers'];
    final servers = existingServers is Map
        ? Map<String, Object?>.from(existingServers)
        : <String, Object?>{};
    servers[clientName] = entry;
    root['mcpServers'] = servers;
    return '${const JsonEncoder.withIndent('  ').convert(root)}\n';
  }

  static String? _removeJsonServer(String raw, String clientName) {
    if (raw.trim().isEmpty) return null;
    final decoded = jsonDecode(raw);
    if (decoded is! Map) {
      throw const FormatException('Existing configuration root is not a JSON object');
    }
    final root = Map<String, Object?>.from(decoded);
    final existingServers = root['mcpServers'];
    if (existingServers is! Map || !existingServers.containsKey(clientName)) {
      return null;
    }
    final servers = Map<String, Object?>.from(existingServers)..remove(clientName);
    root['mcpServers'] = servers;
    return '${const JsonEncoder.withIndent('  ').convert(root)}\n';
  }

  static bool _hasCodexSection(String raw, String clientName) {
    final header = '[mcp_servers.$clientName]';
    for (final line in const LineSplitter().convert(raw)) {
      if (line.trim() == header) return true;
    }
    return false;
  }

  static String _mergeCodexToml(
    String raw,
    String clientName,
    String address,
    String token,
  ) {
    final stripped = _removeCodexToml(raw, clientName) ?? raw;
    final block = formatMcpClientSnippet(
      format: McpClientFormat.codex,
      clientName: clientName,
      address: address,
      token: token,
    );
    final trimmed = stripped.trimRight();
    if (trimmed.isEmpty) return '$block\n';
    return '$trimmed\n\n$block\n';
  }

  static String? _removeCodexToml(String raw, String clientName) {
    if (raw.trim().isEmpty) return null;
    final targetPrefix = '[mcp_servers.$clientName';
    final lines = const LineSplitter().convert(raw);
    final kept = <String>[];
    var skipping = false;
    var removed = false;
    for (final line in lines) {
      final trimmed = line.trim();
      if (trimmed.startsWith('[') && trimmed.endsWith(']')) {
        final isTarget =
            trimmed == '[mcp_servers.$clientName]' ||
            trimmed.startsWith('$targetPrefix.');
        if (isTarget) {
          skipping = true;
          removed = true;
          continue;
        }
        skipping = false;
      }
      if (!skipping) kept.add(line);
    }
    if (!removed) return null;
    while (kept.isNotEmpty && kept.last.trim().isEmpty) {
      kept.removeLast();
    }
    return kept.isEmpty ? '' : '${kept.join('\n')}\n';
  }

  static Future<void> _atomicWriteWithBackup(
    File target, {
    required String? existing,
    required String content,
  }) async {
    if (existing != null) {
      final backup = File('${target.path}.ackwrap.bak');
      backup.writeAsStringSync(existing, flush: true);
      _restrictPermissionsSync(backup);
    }
    final temp = File(
      '${target.path}.ackwrap.${DateTime.now().microsecondsSinceEpoch}.tmp',
    );
    temp.writeAsStringSync(content, flush: true);
    _restrictPermissionsSync(temp);
    try {
      temp.renameSync(target.path);
    } on FileSystemException {
      if (target.existsSync()) {
        target.deleteSync();
      }
      temp.renameSync(target.path);
    }
    _restrictPermissionsSync(target);
  }

  static void _restrictPermissionsSync(File file) {
    if (Platform.isWindows) return;
    try {
      Process.runSync('chmod', ['600', file.path]);
    } catch (_) {}
  }
}
