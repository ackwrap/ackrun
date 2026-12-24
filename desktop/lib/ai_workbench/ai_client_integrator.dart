import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:toml/toml.dart';

import '../codex_toml.dart';
import '../mcp_client_installer.dart';
import 'ai_windows_cli.dart';
import 'jsonc_editor.dart';

part 'ai_resource_files.dart';

enum AiCliClient {
  codex('codex', 'Codex CLI', 'openai'),
  claudeCode('claude', 'Claude Code', 'anthropic'),
  antigravity('agy', 'Antigravity CLI', 'gemini'),
  openCode('opencode', 'OpenCode', 'openai'),
  claudeDesktop('claude-desktop', 'Claude Desktop', 'anthropic'),
  cursorCli('cursor', 'Cursor CLI', 'openai'),
  copilotCli('copilot', 'GitHub Copilot CLI', 'openai');

  const AiCliClient(this.id, this.displayName, this.protocol);
  final String id;
  final String displayName;
  final String protocol;

  /// All supported CLIs can use OpenAI-compatible, Anthropic, and Gemini
  /// gateways through native passthrough or 3x3 cross-protocol translation.
  bool supportsGatewayProtocol(String gatewayProtocol) =>
      gatewayProtocol == 'openai' ||
      gatewayProtocol == 'anthropic' ||
      gatewayProtocol == 'gemini';
}

enum AiClientMode {
  gateway('gateway'),
  direct('direct'),
  official('official');

  const AiClientMode(this.id);
  final String id;
}

enum AiClientDetectedMode {
  unconfigured,
  official,
  gateway,
  direct,
  legacy,
  invalid,
}

enum AiClientConflictKind {
  existingCustomConfig,
  legacyConfigDetected,
  oauthPreserved,
  protocolMismatch,
  missingGatewayKey,
  invalidExistingConfig,
}

enum AiClientConflictCode {
  changedSincePreview,
  modifiedExternally,
  backupCorrupted,
  symlinkRefused,
}

class AiClientConflictException implements Exception {
  const AiClientConflictException(this.code, [this.detail = '']);
  final AiClientConflictCode code;
  final String detail;

  @override
  String toString() =>
      'AiClientConflictException($code${detail.isEmpty ? '' : ': $detail'})';
}

class AiClientStatus {
  const AiClientStatus({
    required this.client,
    required this.configPath,
    required this.configExists,
    required this.parseError,
    required this.hasOfficialOAuth,
    required this.detectedMode,
    required this.activeBaseUrl,
    required this.activeModel,
    required this.managedByAckwrap,
    required this.hasBackup,
    required this.hasLegacyConfig,
    this.installed = false,
    this.version = '',
    this.executablePath = '',
    this.reasoningEffort = '',
    this.slotModels = const {},
  });

  final AiCliClient client;
  final String configPath;
  final bool configExists;
  final bool parseError;
  final bool hasOfficialOAuth;
  final AiClientDetectedMode detectedMode;
  final String activeBaseUrl;
  final String activeModel;
  final bool managedByAckwrap;
  final bool hasBackup;
  final bool hasLegacyConfig;
  final bool installed;
  final String version;
  final String executablePath;
  final String reasoningEffort;
  final Map<String, String> slotModels;

  AiClientStatus copyWith({
    bool? installed,
    String? version,
    String? executablePath,
  }) => AiClientStatus(
    client: client,
    configPath: configPath,
    configExists: configExists,
    parseError: parseError,
    hasOfficialOAuth: hasOfficialOAuth,
    detectedMode: detectedMode,
    activeBaseUrl: activeBaseUrl,
    activeModel: activeModel,
    managedByAckwrap: managedByAckwrap,
    hasBackup: hasBackup,
    hasLegacyConfig: hasLegacyConfig,
    installed: installed ?? this.installed,
    version: version ?? this.version,
    executablePath: executablePath ?? this.executablePath,
    reasoningEffort: reasoningEffort,
    slotModels: slotModels,
  );

  bool dependsOnGateway(int? port) {
    if (port == null || port <= 0 || activeBaseUrl.isEmpty) return false;
    final uri = Uri.tryParse(activeBaseUrl);
    if (uri == null || !AiClientIntegrator._isLoopbackHost(uri.host)) {
      return false;
    }
    final effectivePort = uri.hasPort
        ? uri.port
        : (uri.scheme == 'https' ? 443 : 80);
    return effectivePort == port;
  }
}

class AiClientFilePreview {
  const AiClientFilePreview({
    required this.filePath,
    required this.existed,
    required this.changed,
    required this.beforeRedacted,
    required this.afterRedacted,
  });

  final String filePath;
  final bool existed;
  final bool changed;
  final String beforeRedacted;
  final String afterRedacted;
}

class _PlannedWrite {
  const _PlannedWrite({
    required this.file,
    required this.existingContent,
    required this.nextContent,
    required this.baseFingerprint,
    required this.preview,
  });

  final File file;
  final String? existingContent;
  final String nextContent;
  final String? baseFingerprint;
  final AiClientFilePreview preview;
}

class AiClientApplyPlan {
  AiClientApplyPlan._(
    this._writes, {
    required this.client,
    required this.mode,
    required this.targetBaseUrl,
    required this.targetModel,
    required this.preservesOfficialOAuth,
    required this.conflicts,
    required this.blockingIssue,
    required this.files,
    this.isLegacyCleanup = false,
  });

  final AiCliClient client;
  final AiClientMode mode;
  final String targetBaseUrl;
  final String targetModel;
  final bool preservesOfficialOAuth;
  final List<AiClientConflictKind> conflicts;
  final AiClientConflictKind? blockingIssue;
  final List<AiClientFilePreview> files;
  final List<_PlannedWrite> _writes;
  final bool isLegacyCleanup;

  bool get canApply => blockingIssue == null;
  bool get hasChanges => files.any((f) => f.changed);
}

class AiClientApplyRequest {
  const AiClientApplyRequest({
    required this.client,
    required this.mode,
    this.baseUrl = '',
    this.apiKey = '',
    this.model = '',
    this.reasoningEffort = '',
    this.slotModels = const {},
    this.gatewayRunning = false,
    this.gatewayProtocol = '',
    this.gatewayPort,
    this.gatewayAccessKey,
  });

  final AiCliClient client;
  final AiClientMode mode;
  final String baseUrl;
  final String apiKey;
  final String model;
  final String reasoningEffort;
  final Map<String, String> slotModels;
  final bool gatewayRunning;
  final String gatewayProtocol;
  final int? gatewayPort;
  final String? gatewayAccessKey;
}

typedef AiClientBinaryProbe =
    Future<({bool installed, String version})> Function(AiCliClient client);

typedef AiClientBinary = ({bool installed, String version, String path});
typedef GrokDefaults = ({String model, String effort});

class AiClientIntegrator {
  const AiClientIntegrator({
    this.homeDirectoryOverride,
    this.binaryProbe,
    this.inspectBinary,
    this.windowsLoginPath,
    this.restrictPermissions,
    this.projectDirectory,
  });

  static const String managedCodexProvider = 'ackwrap_gateway';
  static const String legacyCodexProvider = 'ackwrap_profile';

  static final RegExp _controlChars = RegExp(r'[\x00-\x1F\x7F]');
  static final RegExp _whitespace = RegExp(r'\s');
  static final RegExp _urlCredentials = RegExp(
    r'([a-zA-Z][a-zA-Z0-9+.-]*://)([^/\s@"\x27]+):([^/\s@"\x27]+)@',
  );
  static final RegExp _bearerToken = RegExp(
    r'(Bearer\s+)(?:\\.|[^"\x27\r\n\s])+',
    caseSensitive: false,
  );
  static const List<String> _sensitiveKeyFragments = [
    'key',
    'token',
    'secret',
    'password',
    'auth',
    'cookie',
    'credential',
  ];

  static int _tempSeq = 0;

  final Directory? homeDirectoryOverride;
  final AiClientBinaryProbe? binaryProbe;
  final Future<AiClientBinary> Function(AiCliClient)? inspectBinary;
  final Future<String> Function()? windowsLoginPath;
  final void Function(File)? restrictPermissions;
  final Directory Function(String)? projectDirectory;

  Directory? resolveHomeDirectory() {
    if (homeDirectoryOverride != null) return homeDirectoryOverride;
    final env = Platform.environment;
    final candidate = Platform.isWindows
        ? (env['USERPROFILE'] ?? env['HOME'])
        : env['HOME'];
    if (candidate == null || candidate.trim().isEmpty) return null;
    return Directory(candidate.trim());
  }

  // Adapted from internal/library/skill_adopt.go
  // in yetone/magpie @ 757c20deefb6a63d4462174c5f91a192145c65c5. List
  // only immediate skill folders and read the selected document on demand.
  // (c) 2026 yetone, MIT. See backend/internal/ai/gateway/AI-Gateway-LICENSE.txt.
  Future<List<AiLocalSkill>> localSkills({
    String? directory,
    String? projectClient,
  }) async {
    final root = _resourceRoot(directory);
    if (await FileSystemEntity.type(root.path, followLinks: false) !=
        FileSystemEntityType.directory) {
      _resourceConflict();
    }
    final found = <AiLocalSkill>[];
    final seenDirs = <String>{};
    final sep = Platform.pathSeparator;
    for (final client in AiCliClient.values) {
      if (projectClient != null && client.id != projectClient) continue;
      final relative = _resourcePath(
        'skill',
        'sample',
        client,
        directory != null,
      );
      var folder = root;
      final parts = relative.split('/');
      var present = true;
      for (final component in parts.take(parts.length - 2)) {
        folder = Directory('${folder.path}$sep$component');
        if (await FileSystemEntity.type(folder.path, followLinks: false) !=
            FileSystemEntityType.directory) {
          present = false;
          break;
        }
      }
      if (!present || !seenDirs.add(folder.path)) continue;
      await for (final entity in folder.list(followLinks: false)) {
        if (entity is! Directory) continue;
        final name = entity.path.split(sep).last;
        if (name.startsWith('.')) continue;
        final file = File('${entity.path}${sep}SKILL.md');
        if (await FileSystemEntity.type(file.path, followLinks: false) ==
            FileSystemEntityType.file) {
          found.add(AiLocalSkill._(root, file, client, name));
        }
      }
    }
    found.sort((a, b) => a.name.compareTo(b.name));
    return found;
  }

  Future<WindowsCliSearch?> _windowsSearch() async {
    if (!Platform.isWindows ||
        homeDirectoryOverride != null ||
        inspectBinary != null ||
        binaryProbe != null) {
      return null;
    }
    // Read once per scan, including a manual rescan after a CLI was installed.
    final savedPath = await windowsLoginPath?.call() ?? '';
    return WindowsCliSearch(Platform.environment, savedPath);
  }

  Future<List<AiClientStatus>> inspectAll({int? gatewayPort}) async =>
      _inspectAll(gatewayPort, await _windowsSearch());

  Future<List<AiClientStatus>> _inspectAll(
    int? gatewayPort,
    WindowsCliSearch? windows,
  ) => Future.wait([
    for (final client in AiCliClient.values)
      _inspect(client, gatewayPort, windows),
  ]);

  Future<(List<AiClientStatus>, GrokDefaults?)> inspectWorkbench({
    int? gatewayPort,
    required bool native,
  }) async {
    final windows = await _windowsSearch();
    final grok = native ? _inspectGrok(windows) : null;
    return (await _inspectAll(gatewayPort, windows), await grok);
  }

  // Grok is a read-only analysis source. Keep it out of the registry of
  // clients that allow writing gateway configuration or managing secrets.
  Future<GrokDefaults?> _inspectGrok(WindowsCliSearch? search) async {
    final home = resolveHomeDirectory();
    if (home == null || inspectBinary != null || binaryProbe != null) {
      return null;
    }
    final override = homeDirectoryOverride == null
        ? Platform.environment['GROK_HOME']
        : null;
    final root = override != null && Directory(override).isAbsolute
        ? override
        : '${home.path}/.grok';
    var installed = false;
    try {
      installed = search != null && await search.find('grok') != null;
      final paths = [
        '${home.path}/.local/bin',
        '$root/bin',
        if (!Platform.isWindows && homeDirectoryOverride == null) ...[
          ...?Platform.environment['PATH']?.split(':'),
          '/usr/local/bin',
          if (Platform.isMacOS) '/opt/homebrew/bin',
        ],
      ];
      for (final dir in paths.toSet()) {
        if (installed) break;
        if (!Directory(dir).isAbsolute) continue;
        final file = File('$dir/${Platform.isWindows ? "grok.exe" : "grok"}');
        final stat = await file.stat();
        installed =
            stat.type == FileSystemEntityType.file &&
            (Platform.isWindows || stat.mode & 0x49 != 0);
      }
      if (!installed) return null;
      // yetone/magpie 2fbf85d, internal/agent/grok.go (MIT). Only the
      // [models] defaults are relevant, never any [model.*] credentials.
      final file = File('$root/config.toml');
      if (await file.exists() && await file.length() <= 1 << 20) {
        final raw = _readRegularOrNull(file);
        if (raw != null) {
          final models = CodexToml.parse(raw).values['models'];
          if (models is Map) {
            return (
              model: _str(models['default']),
              effort: _str(models['default_reasoning_effort']),
            );
          }
        }
      }
    } on Exception {
      // Malformed or missing configuration does not uninstall the binary.
    }
    return installed ? (model: '', effort: '') : null;
  }

  /// Resolve the native executable without reading accounts or project config.
  Future<String?> localExecutable(AiCliClient client) async {
    if (inspectBinary != null) return (await inspectBinary!(client)).path;
    if (homeDirectoryOverride != null || binaryProbe != null) return null;
    return _binaryPath(client, await _windowsSearch());
  }

  Future<AiClientBinary> _detectBinary(
    AiCliClient client,
    WindowsCliSearch? windows,
  ) async {
    if (inspectBinary != null) return inspectBinary!(client);
    if (binaryProbe != null) {
      final info = await binaryProbe!(client);
      return (installed: info.installed, version: info.version, path: '');
    }
    const absent = (installed: false, version: '', path: '');
    if (homeDirectoryOverride != null) return absent;
    try {
      final path = await _binaryPath(client, windows);
      if (path == null) return absent;
      if (client == AiCliClient.claudeDesktop) {
        return (installed: true, version: '', path: path);
      }
      final version = await _binaryVersion(path);
      if (windows != null && version.isEmpty && path.endsWith('.cmd')) {
        // The GUI can find a freshly installed npm shim via the registry
        // while the shim itself still cannot find node.exe on inherited PATH.
        final exe = await windows.npmExecutable(client.id, shim: path);
        if (exe != null) {
          final nativeVersion = await _binaryVersion(exe);
          if (nativeVersion.isNotEmpty) {
            return (installed: true, version: nativeVersion, path: exe);
          }
        }
      }
      return (installed: true, version: version, path: path);
    } on Exception {
      return absent;
    }
  }

  static Future<String> _binaryVersion(String path) async {
    try {
      final result = await Process.run(path, [
        '--version',
      ]).timeout(const Duration(seconds: 3));
      if (result.exitCode == 0) return versionLine(result.stdout as String);
    } on Exception {
      // A client without a usable --version command is still installed.
    }
    return '';
  }

  static Future<String?> _binaryPath(
    AiCliClient client,
    WindowsCliSearch? windows,
  ) async {
    final env = Platform.environment;
    final home = env['HOME'];
    if (client == AiCliClient.claudeDesktop) {
      for (final path in [
        if (Platform.isWindows && env['LOCALAPPDATA'] != null) ...[
          '${env["LOCALAPPDATA"]}/AnthropicClaude/Claude.exe',
          '${env["LOCALAPPDATA"]}/Programs/Claude/Claude.exe',
        ],
        if (Platform.isMacOS) '/Applications/Claude.app/Contents/MacOS/Claude',
      ]) {
        if (await File(path).exists()) return File(path).absolute.path;
      }
    }
    if (windows != null) return windows.find(client.id);
    final found = await Process.run('which', [
      client.id,
    ]).timeout(const Duration(seconds: 3));
    if (found.exitCode == 0) {
      for (final name in const LineSplitter().convert(found.stdout as String)) {
        final file = File(name.trim());
        if (file.isAbsolute && await file.exists()) return file.path;
      }
    }
    if (client == AiCliClient.claudeDesktop) return null;
    for (final dir in [
      if (home != null) '$home/.local/bin',
      if (home != null && client == AiCliClient.openCode) '$home/.opencode/bin',
      if (home != null && client == AiCliClient.antigravity)
        '$home/.gemini/antigravity-cli/bin',
      if (home != null) '$home/.bun/bin',
      if (home != null) '$home/.cargo/bin',
      if (home != null) '$home/.npm-global/bin',
      if (Platform.isMacOS) '/opt/homebrew/bin',
      '/usr/local/bin',
    ]) {
      final file = File('$dir/${client.id}');
      if (await file.exists() && (await file.stat()).mode & 0x49 != 0) {
        return file.absolute.path;
      }
    }
    return null;
  }

  static String versionLine(String output) {
    final line = const LineSplitter().convert(output.trim()).firstOrNull ?? '';
    return (line.length > 64 ? line.substring(0, 64) : line).replaceAll(
      _controlChars,
      '',
    );
  }

  Future<AiClientStatus> inspect(AiCliClient client, {int? gatewayPort}) async =>
      _inspect(client, gatewayPort, await _windowsSearch());

  Future<AiClientStatus> _inspect(
    AiCliClient client,
    int? gatewayPort,
    WindowsCliSearch? windows,
  ) async {
    final home = resolveHomeDirectory();
    if (home == null) {
      return AiClientStatus(
        client: client,
        configPath: '',
        configExists: false,
        parseError: false,
        hasOfficialOAuth: false,
        detectedMode: AiClientDetectedMode.unconfigured,
        activeBaseUrl: '',
        activeModel: '',
        managedByAckwrap: false,
        hasBackup: false,
        hasLegacyConfig: false,
      );
    }

    final status = switch (client) {
      AiCliClient.claudeCode => _inspectClaude(home, gatewayPort: gatewayPort),
      AiCliClient.codex => _inspectCodex(home, gatewayPort: gatewayPort),
      AiCliClient.antigravity => _inspectAntigravity(
        home,
        gatewayPort: gatewayPort,
      ),
      AiCliClient.openCode => _inspectOpenCode(home, gatewayPort: gatewayPort),
      AiCliClient.claudeDesktop => _inspectClaudeDesktop(
        home,
        gatewayPort: gatewayPort,
      ),
      AiCliClient.cursorCli => _inspectCursor(home, gatewayPort: gatewayPort),
      AiCliClient.copilotCli => _inspectCopilot(home, gatewayPort: gatewayPort),
    };
    final bin = await _detectBinary(client, windows);
    return status.copyWith(
      installed: bin.installed,
      version: bin.version,
      executablePath: bin.path,
    );
  }

  Future<List<AiCliClient>> dependentClients(int? gatewayPort) async {
    if (gatewayPort == null || gatewayPort <= 0) return const [];
    final statuses = await inspectAll(gatewayPort: gatewayPort);
    return [
      for (final status in statuses)
        if (status.dependsOnGateway(gatewayPort)) status.client,
    ];
  }

  AiClientStatus _inspectClaude(Directory home, {int? gatewayPort}) {
    final settingsFile = _claudeSettingsFile(home);
    final oauthFile = _claudeOAuthFile(home);
    final raw = _readRegularOrNull(settingsFile);
    final exists = raw != null;
    final hasOAuth = _hasClaudeOAuth(oauthFile);
    final hasBackup = _hasManagedBackup(settingsFile);
    final hasLegacy = _hasLegacyBackup(settingsFile);

    if (!exists) {
      return AiClientStatus(
        client: AiCliClient.claudeCode,
        configPath: settingsFile.path,
        configExists: false,
        parseError: false,
        hasOfficialOAuth: hasOAuth,
        detectedMode: hasOAuth
            ? AiClientDetectedMode.official
            : AiClientDetectedMode.unconfigured,
        activeBaseUrl: '',
        activeModel: '',
        managedByAckwrap: false,
        hasBackup: hasBackup,
        hasLegacyConfig: hasLegacy,
      );
    }

    try {
      final map = _decodeJsonObjectOrEmpty(raw);
      final env = map['env'] is Map
          ? Map<String, Object?>.from(map['env'] as Map)
          : const <String, Object?>{};
      final baseUrl = _str(env['ANTHROPIC_BASE_URL']);
      final authToken = _str(env['ANTHROPIC_AUTH_TOKEN']);
      final apiKey = _str(env['ANTHROPIC_API_KEY']);
      final model = _str(env['ANTHROPIC_MODEL']);
      final reasoningEffort = _str(env['CLAUDE_CODE_EFFORT_LEVEL']);
      final slotModels = <String, String>{
        if (_str(env['ANTHROPIC_DEFAULT_OPUS_MODEL']).isNotEmpty)
          'opus': _str(env['ANTHROPIC_DEFAULT_OPUS_MODEL']),
        if (_str(env['ANTHROPIC_DEFAULT_SONNET_MODEL']).isNotEmpty)
          'sonnet': _str(env['ANTHROPIC_DEFAULT_SONNET_MODEL']),
        if (_str(env['ANTHROPIC_DEFAULT_HAIKU_MODEL']).isNotEmpty)
          'haiku': _str(env['ANTHROPIC_DEFAULT_HAIKU_MODEL']),
      };
      final hasAnyOverride =
          baseUrl.isNotEmpty || authToken.isNotEmpty || apiKey.isNotEmpty;
      final pointsToGateway = _isLoopbackUrl(baseUrl, port: gatewayPort);
      final metaMode = _readMetaMode(settingsFile);
      final managed = metaMode != null && hasAnyOverride;

      final AiClientDetectedMode mode;
      if (!hasAnyOverride) {
        mode = hasOAuth
            ? AiClientDetectedMode.official
            : AiClientDetectedMode.unconfigured;
      } else if (pointsToGateway ||
          (metaMode == AiClientMode.gateway.id && _isLoopbackUrl(baseUrl))) {
        mode = AiClientDetectedMode.gateway;
      } else {
        mode = AiClientDetectedMode.direct;
      }

      return AiClientStatus(
        client: AiCliClient.claudeCode,
        configPath: settingsFile.path,
        configExists: true,
        parseError: false,
        hasOfficialOAuth: hasOAuth,
        detectedMode: mode,
        activeBaseUrl: baseUrl,
        activeModel: model,
        managedByAckwrap: managed,
        hasBackup: hasBackup,
        hasLegacyConfig: hasLegacy,
        reasoningEffort: reasoningEffort,
        slotModels: slotModels,
      );
    } catch (_) {
      return AiClientStatus(
        client: AiCliClient.claudeCode,
        configPath: settingsFile.path,
        configExists: true,
        parseError: true,
        hasOfficialOAuth: hasOAuth,
        detectedMode: AiClientDetectedMode.invalid,
        activeBaseUrl: '',
        activeModel: '',
        managedByAckwrap: false,
        hasBackup: hasBackup,
        hasLegacyConfig: hasLegacy,
      );
    }
  }

  AiClientStatus _inspectCodex(Directory home, {int? gatewayPort}) {
    final configFile = _codexConfigFile(home);
    final authFile = _codexAuthFile(home);
    final cfgRaw = _readRegularOrNull(configFile);
    final authRaw = _readRegularOrNull(authFile);
    final exists = cfgRaw != null;
    final hasBackup =
        _hasManagedBackup(configFile) || _hasManagedBackup(authFile);
    var hasLegacy = _hasLegacyBackup(configFile) || _hasLegacyBackup(authFile);

    var hasOAuth = false;
    var hasApiKey = false;
    var authParseError = false;
    if (authRaw != null) {
      try {
        final authMap = _decodeJsonObjectOrEmpty(authRaw);
        hasOAuth = authMap['tokens'] != null;
        hasApiKey = _str(authMap['OPENAI_API_KEY']).isNotEmpty;
      } catch (_) {
        authParseError = true;
      }
    }

    if (!exists) {
      final mode = authParseError
          ? AiClientDetectedMode.invalid
          : hasApiKey
          ? AiClientDetectedMode.direct
          : hasOAuth
          ? AiClientDetectedMode.official
          : AiClientDetectedMode.unconfigured;
      return AiClientStatus(
        client: AiCliClient.codex,
        configPath: configFile.path,
        configExists: false,
        parseError: authParseError,
        hasOfficialOAuth: hasOAuth,
        detectedMode: mode,
        activeBaseUrl: '',
        activeModel: '',
        managedByAckwrap: false,
        hasBackup: hasBackup,
        hasLegacyConfig: hasLegacy,
      );
    }

    try {
      final doc = CodexToml.parse(cfgRaw);
      final values = doc.values;
      if (doc.contains('model_providers', legacyCodexProvider)) {
        hasLegacy = true;
      }
      final providerName = _str(values['model_provider']);
      final providers = values['model_providers'];
      var baseUrl = '';
      if (providerName.isEmpty) {
        baseUrl = _str(values['base_url']);
      } else if (providers is Map && providers[providerName] is Map) {
        baseUrl = _str((providers[providerName] as Map)['base_url']);
      }
      final model = _str(values['model']);
      final reasoningEffort = _str(values['model_reasoning_effort']);
      final isManagedProvider = providerName == managedCodexProvider;
      final isLegacyProvider = providerName == legacyCodexProvider;

      final AiClientDetectedMode mode;
      if (authParseError) {
        mode = AiClientDetectedMode.invalid;
      } else if (isLegacyProvider) {
        mode = AiClientDetectedMode.legacy;
      } else if (isManagedProvider) {
        final metaMode = _readMetaMode(configFile);
        if (_isLoopbackUrl(baseUrl, port: gatewayPort) ||
            (metaMode == AiClientMode.gateway.id && _isLoopbackUrl(baseUrl))) {
          mode = AiClientDetectedMode.gateway;
        } else {
          mode = AiClientDetectedMode.direct;
        }
      } else if (providerName.isNotEmpty || baseUrl.isNotEmpty || hasApiKey) {
        mode = _isLoopbackUrl(baseUrl, port: gatewayPort)
            ? AiClientDetectedMode.gateway
            : AiClientDetectedMode.direct;
      } else {
        mode = hasOAuth
            ? AiClientDetectedMode.official
            : AiClientDetectedMode.unconfigured;
      }

      return AiClientStatus(
        client: AiCliClient.codex,
        configPath: configFile.path,
        configExists: true,
        parseError: authParseError,
        hasOfficialOAuth: hasOAuth,
        detectedMode: mode,
        activeBaseUrl: baseUrl,
        activeModel: model,
        managedByAckwrap: isManagedProvider,
        hasBackup: hasBackup,
        hasLegacyConfig: hasLegacy,
        reasoningEffort: reasoningEffort,
      );
    } catch (_) {
      return AiClientStatus(
        client: AiCliClient.codex,
        configPath: configFile.path,
        configExists: true,
        parseError: true,
        hasOfficialOAuth: hasOAuth,
        detectedMode: AiClientDetectedMode.invalid,
        activeBaseUrl: '',
        activeModel: '',
        managedByAckwrap: false,
        hasBackup: hasBackup,
        hasLegacyConfig: hasLegacy,
      );
    }
  }

  String _existingGatewayKey(Directory home, AiCliClient client, int port) {
    try {
      switch (client) {
        case AiCliClient.claudeCode:
          final raw = _readRegularOrNull(_claudeSettingsFile(home));
          if (raw == null) return '';
          final map = _decodeJsonObjectOrEmpty(raw);
          final env = map['env'] is Map ? map['env'] as Map : const {};
          if (!_isLoopbackUrl(_str(env['ANTHROPIC_BASE_URL']), port: port)) {
            return '';
          }
          final token = _str(env['ANTHROPIC_AUTH_TOKEN']);
          return token.isNotEmpty ? token : _str(env['ANTHROPIC_API_KEY']);
        case AiCliClient.codex:
          final cfgRaw = _readRegularOrNull(_codexConfigFile(home));
          final authRaw = _readRegularOrNull(_codexAuthFile(home));
          if (cfgRaw == null || authRaw == null) return '';
          final doc = CodexToml.parse(cfgRaw);
          final values = doc.values;
          final providerName = _str(values['model_provider']);
          final providers = values['model_providers'];
          final baseUrl = providerName.isEmpty
              ? _str(values['base_url'])
              : (providers is Map && providers[providerName] is Map
                    ? _str((providers[providerName] as Map)['base_url'])
                    : '');
          if (!_isLoopbackUrl(baseUrl, port: port)) return '';
          final auth = _decodeJsonObjectOrEmpty(authRaw);
          return _str(auth['OPENAI_API_KEY']);
        case AiCliClient.antigravity:
          final raw = _readRegularOrNull(_agyLaunchFile(home));
          if (raw == null) return '';
          final map = _parseDotEnv(raw);
          if (!_isLoopbackUrl(
            map['GOOGLE_GEMINI_BASE_URL'] ?? '',
            port: port,
          )) {
            return '';
          }
          return (map['GEMINI_API_KEY'] ?? '').trim();
        case AiCliClient.openCode:
          final raw = _readRegularOrNull(_openCodeConfigFile(home));
          if (raw == null) return '';
          final root = _decodeJsonObjectOrEmpty(raw);
          final providers = root['provider'] is Map
              ? root['provider'] as Map
              : const {};
          final managed = providers[managedCodexProvider] is Map
              ? providers[managedCodexProvider] as Map
              : null;
          final options = managed?['options'] is Map
              ? managed!['options'] as Map
              : const {};
          if (!_isLoopbackUrl(_str(options['baseURL']), port: port)) return '';
          return _str(options['apiKey']);
        case AiCliClient.claudeDesktop:
          final raw = _readRegularOrNull(_claudeDesktopConfigFile(home));
          if (raw == null) return '';
          final root = _decodeJsonObjectOrEmpty(raw);
          final managed = root[managedCodexProvider] is Map
              ? root[managedCodexProvider] as Map
              : null;
          if (managed == null ||
              !_isLoopbackUrl(_str(managed['baseUrl']), port: port)) {
            return '';
          }
          return _str(managed['apiKey']);
        case AiCliClient.cursorCli:
          final raw = _readRegularOrNull(_cursorConfigFile(home));
          if (raw == null) return '';
          final root = _decodeJsonObjectOrEmpty(raw);
          if (!_isLoopbackUrl(_str(root['apiBaseUrl']), port: port)) return '';
          return _str(root['apiKey']);
        case AiCliClient.copilotCli:
          final raw = _readRegularOrNull(_copilotConfigFile(home));
          if (raw == null) return '';
          final root = _decodeJsonObjectOrEmpty(raw);
          if (!_isLoopbackUrl(_str(root['baseUrl']), port: port)) return '';
          return _str(root['apiKey']);
      }
    } catch (_) {
      return '';
    }
  }

  Future<AiClientApplyPlan> preview(AiClientApplyRequest request) async {
    final home = resolveHomeDirectory();
    if (home == null) {
      throw const FileSystemException('Home directory unavailable');
    }

    final conflicts = <AiClientConflictKind>[];
    AiClientConflictKind? blocking;

    String resolvedBaseUrl = '';
    String resolvedKey = '';
    final resolvedModel = request.model.trim();
    if (resolvedModel.length > 256 || _controlChars.hasMatch(resolvedModel)) {
      throw const FormatException('Model name contains invalid characters');
    }

    if (request.mode == AiClientMode.gateway) {
      if (!request.gatewayRunning ||
          request.gatewayPort == null ||
          request.gatewayPort! < 1 ||
          request.gatewayPort! > 65535 ||
          !request.client.supportsGatewayProtocol(request.gatewayProtocol)) {
        blocking = AiClientConflictKind.protocolMismatch;
        conflicts.add(AiClientConflictKind.protocolMismatch);
      } else {
        final providedKey = (request.gatewayAccessKey ?? '').trim();
        final effectiveKey = providedKey.isNotEmpty
            ? providedKey
            : _existingGatewayKey(home, request.client, request.gatewayPort!);
        if (effectiveKey.isEmpty) {
          blocking = AiClientConflictKind.missingGatewayKey;
          conflicts.add(AiClientConflictKind.missingGatewayKey);
        } else {
          resolvedBaseUrl = switch (request.client) {
            AiCliClient.codex ||
            AiCliClient.openCode ||
            AiCliClient.cursorCli ||
            AiCliClient.copilotCli =>
              'http://127.0.0.1:${request.gatewayPort}/v1',
            AiCliClient.claudeCode ||
            AiCliClient.claudeDesktop =>
              'http://127.0.0.1:${request.gatewayPort}',
            AiCliClient.antigravity =>
              'http://127.0.0.1:${request.gatewayPort}/agy',
          };
          resolvedKey = effectiveKey;
        }
      }
    } else if (request.mode == AiClientMode.direct) {
      resolvedBaseUrl = _validateAndNormalizeBaseUrl(
        request.baseUrl,
        client: request.client,
      );
      resolvedKey = request.apiKey.trim();
      if (_controlChars.hasMatch(resolvedKey) ||
          _whitespace.hasMatch(resolvedKey)) {
        throw const FormatException('API key contains invalid characters');
      }
      if (!_isLoopbackUrl(resolvedBaseUrl) && resolvedKey.isEmpty) {
        throw const FormatException('API key is required for remote endpoints');
      }
    }

    if (blocking != null) {
      final status = await inspect(
        request.client,
        gatewayPort: request.gatewayPort,
      );
      if (status.hasOfficialOAuth) {
        conflicts.add(AiClientConflictKind.oauthPreserved);
      }
      return AiClientApplyPlan._(
        const [],
        client: request.client,
        mode: request.mode,
        targetBaseUrl: resolvedBaseUrl,
        targetModel: resolvedModel,
        preservesOfficialOAuth: status.hasOfficialOAuth,
        conflicts: conflicts,
        blockingIssue: blocking,
        files: const [],
      );
    }

    final normalizedEffort = _normalizeEffort(request.reasoningEffort);
    final sanitizedSlots = <String, String>{};
    for (final entry in request.slotModels.entries) {
      final v = entry.value.trim();
      if (v.length > 256 || _controlChars.hasMatch(v)) {
        throw const FormatException('Slot model contains invalid characters');
      }
      if (v.isNotEmpty) sanitizedSlots[entry.key] = v;
    }

    return switch (request.client) {
      AiCliClient.claudeCode => _previewClaude(
        home,
        mode: request.mode,
        baseUrl: resolvedBaseUrl,
        apiKey: resolvedKey,
        model: resolvedModel,
        reasoningEffort: normalizedEffort,
        slotModels: sanitizedSlots,
        conflicts: conflicts,
      ),
      AiCliClient.codex => _previewCodex(
        home,
        mode: request.mode,
        baseUrl: resolvedBaseUrl,
        apiKey: resolvedKey,
        model: resolvedModel,
        reasoningEffort: normalizedEffort,
        conflicts: conflicts,
      ),
      AiCliClient.antigravity => _previewAntigravity(
        home,
        mode: request.mode,
        baseUrl: resolvedBaseUrl,
        apiKey: resolvedKey,
        model: resolvedModel,
        conflicts: conflicts,
      ),
      AiCliClient.openCode => _previewOpenCode(
        home,
        mode: request.mode,
        baseUrl: resolvedBaseUrl,
        apiKey: resolvedKey,
        model: resolvedModel,
        conflicts: conflicts,
      ),
      AiCliClient.claudeDesktop => _previewClaudeDesktop(
        home,
        mode: request.mode,
        baseUrl: resolvedBaseUrl,
        apiKey: resolvedKey,
        model: resolvedModel,
        conflicts: conflicts,
      ),
      AiCliClient.cursorCli => _previewCursor(
        home,
        mode: request.mode,
        baseUrl: resolvedBaseUrl,
        apiKey: resolvedKey,
        model: resolvedModel,
        conflicts: conflicts,
      ),
      AiCliClient.copilotCli => _previewCopilot(
        home,
        mode: request.mode,
        baseUrl: resolvedBaseUrl,
        apiKey: resolvedKey,
        model: resolvedModel,
        conflicts: conflicts,
      ),
    };
  }

  static String _normalizeEffort(String raw) {
    final v = raw.trim().toLowerCase();
    return switch (v) {
      'low' || 'medium' || 'high' || 'xhigh' => v,
      _ => '',
    };
  }

  AiClientApplyPlan _previewClaude(
    Directory home, {
    required AiClientMode mode,
    required String baseUrl,
    required String apiKey,
    required String model,
    required String reasoningEffort,
    required Map<String, String> slotModels,
    required List<AiClientConflictKind> conflicts,
  }) {
    final settingsFile = _claudeSettingsFile(home);
    final oauthFile = _claudeOAuthFile(home);
    _rejectSymlink(settingsFile);
    final hasOAuth = _hasClaudeOAuth(oauthFile);
    if (hasOAuth) conflicts.add(AiClientConflictKind.oauthPreserved);
    if (_hasLegacyBackup(settingsFile)) {
      conflicts.add(AiClientConflictKind.legacyConfigDetected);
    }

    final existing = _readRegularOrNull(settingsFile);
    final Map<String, Object?> beforeMap;
    try {
      beforeMap = _decodeJsonObjectOrEmpty(existing ?? '');
    } catch (_) {
      conflicts.add(AiClientConflictKind.invalidExistingConfig);
      return AiClientApplyPlan._(
        const [],
        client: AiCliClient.claudeCode,
        mode: mode,
        targetBaseUrl: baseUrl,
        targetModel: model,
        preservesOfficialOAuth: hasOAuth,
        conflicts: conflicts,
        blockingIssue: AiClientConflictKind.invalidExistingConfig,
        files: const [],
      );
    }

    final beforeEnv = beforeMap['env'] is Map
        ? Map<String, Object?>.from(beforeMap['env'] as Map)
        : <String, Object?>{};
    final existingBase = _str(beforeEnv['ANTHROPIC_BASE_URL']);
    final existingManaged = _readMetaMode(settingsFile) != null;
    if (existingBase.isNotEmpty && !existingManaged) {
      conflicts.add(AiClientConflictKind.existingCustomConfig);
    }

    final afterMap = Map<String, Object?>.from(beforeMap);
    final nextEnv = Map<String, Object?>.from(beforeEnv);
    if (mode == AiClientMode.official) {
      nextEnv
        ..remove('ANTHROPIC_BASE_URL')
        ..remove('ANTHROPIC_AUTH_TOKEN')
        ..remove('ANTHROPIC_API_KEY')
        ..remove('ANTHROPIC_MODEL')
        ..remove('ANTHROPIC_DEFAULT_OPUS_MODEL')
        ..remove('ANTHROPIC_DEFAULT_SONNET_MODEL')
        ..remove('ANTHROPIC_DEFAULT_HAIKU_MODEL')
        ..remove('CLAUDE_CODE_EFFORT_LEVEL');
    } else {
      nextEnv['ANTHROPIC_BASE_URL'] = baseUrl;
      nextEnv.remove('ANTHROPIC_API_KEY');
      if (apiKey.isNotEmpty) {
        nextEnv['ANTHROPIC_AUTH_TOKEN'] = apiKey;
      } else {
        nextEnv.remove('ANTHROPIC_AUTH_TOKEN');
      }
      if (model.isNotEmpty) {
        nextEnv['ANTHROPIC_MODEL'] = model;
      } else {
        nextEnv.remove('ANTHROPIC_MODEL');
      }
      void setOrClear(String envKey, String? value) {
        if (value != null && value.isNotEmpty) {
          nextEnv[envKey] = value;
        } else {
          nextEnv.remove(envKey);
        }
      }

      setOrClear('ANTHROPIC_DEFAULT_OPUS_MODEL', slotModels['opus']);
      setOrClear('ANTHROPIC_DEFAULT_SONNET_MODEL', slotModels['sonnet']);
      setOrClear('ANTHROPIC_DEFAULT_HAIKU_MODEL', slotModels['haiku']);
      setOrClear('CLAUDE_CODE_EFFORT_LEVEL', reasoningEffort);
    }

    if (nextEnv.isEmpty) {
      afterMap.remove('env');
    } else {
      afterMap['env'] = nextEnv;
    }

    const encoder = JsonEncoder.withIndent('  ');
    if (mode == AiClientMode.official && existing == null) {
      final preview = AiClientFilePreview(
        filePath: settingsFile.path,
        existed: false,
        changed: false,
        beforeRedacted: '',
        afterRedacted: '',
      );
      return AiClientApplyPlan._(
        const [],
        client: AiCliClient.claudeCode,
        mode: mode,
        targetBaseUrl: baseUrl,
        targetModel: model,
        preservesOfficialOAuth: hasOAuth,
        conflicts: conflicts,
        blockingIssue: null,
        files: [preview],
      );
    }

    final nextContent = existing != null && JsoncEditor.hasComments(existing)
        ? JsoncEditor.patchTopLevel(
            existing,
            {if (afterMap.containsKey('env')) 'env': afterMap['env']},
            removeKeys: {if (!afterMap.containsKey('env')) 'env'},
          )
        : '${encoder.convert(afterMap)}\n';
    final beforeRedacted = existing == null
        ? ''
        : '${encoder.convert(_redactJsonValue(beforeMap))}\n';
    final afterRedacted = '${encoder.convert(_redactJsonValue(afterMap))}\n';
    final preview = AiClientFilePreview(
      filePath: settingsFile.path,
      existed: existing != null,
      changed: existing != nextContent,
      beforeRedacted: beforeRedacted,
      afterRedacted: afterRedacted,
    );

    return AiClientApplyPlan._(
      [
        _PlannedWrite(
          file: settingsFile,
          existingContent: existing,
          nextContent: nextContent,
          baseFingerprint: existing == null ? null : _sha256(existing),
          preview: preview,
        ),
      ],
      client: AiCliClient.claudeCode,
      mode: mode,
      targetBaseUrl: baseUrl,
      targetModel: model,
      preservesOfficialOAuth: hasOAuth,
      conflicts: conflicts,
      blockingIssue: null,
      files: [preview],
    );
  }

  AiClientApplyPlan _previewCodex(
    Directory home, {
    required AiClientMode mode,
    required String baseUrl,
    required String apiKey,
    required String model,
    required String reasoningEffort,
    required List<AiClientConflictKind> conflicts,
  }) {
    final configFile = _codexConfigFile(home);
    final authFile = _codexAuthFile(home);
    _rejectSymlink(configFile);
    _rejectSymlink(authFile);

    final cfgExisting = _readRegularOrNull(configFile);
    final authExisting = _readRegularOrNull(authFile);

    final CodexToml beforeToml;
    final Map<String, Object?> authBefore;
    try {
      beforeToml = CodexToml.parse(cfgExisting ?? '');
      authBefore = _decodeJsonObjectOrEmpty(authExisting ?? '');
    } catch (_) {
      conflicts.add(AiClientConflictKind.invalidExistingConfig);
      return AiClientApplyPlan._(
        const [],
        client: AiCliClient.codex,
        mode: mode,
        targetBaseUrl: baseUrl,
        targetModel: model,
        preservesOfficialOAuth: false,
        conflicts: conflicts,
        blockingIssue: AiClientConflictKind.invalidExistingConfig,
        files: const [],
      );
    }

    final hasOAuth = authBefore['tokens'] != null;
    if (hasOAuth) conflicts.add(AiClientConflictKind.oauthPreserved);

    final hasLegacy =
        beforeToml.contains('model_providers', legacyCodexProvider) ||
        _hasLegacyBackup(configFile) ||
        _hasLegacyBackup(authFile);
    if (hasLegacy) conflicts.add(AiClientConflictKind.legacyConfigDetected);

    final existingProvider = _str(beforeToml.values['model_provider']);
    final existingBase = _str(beforeToml.values['base_url']);
    if ((existingProvider.isNotEmpty &&
            existingProvider != managedCodexProvider) ||
        existingBase.isNotEmpty) {
      conflicts.add(AiClientConflictKind.existingCustomConfig);
    }

    final String cfgNext;
    final authAfter = Map<String, Object?>.from(authBefore);
    if (mode == AiClientMode.official) {
      cfgNext = beforeToml.replaceSection(
        'model_providers',
        managedCodexProvider,
        topLevel: {
          if (beforeToml.values.containsKey('model_provider'))
            'model_provider': null,
          if (beforeToml.values.containsKey('base_url')) 'base_url': null,
          if (beforeToml.values.containsKey('model_reasoning_effort'))
            'model_reasoning_effort': null,
        },
      );
      authAfter.remove('OPENAI_API_KEY');
    } else {
      final label = mode == AiClientMode.gateway
          ? 'Ackwrap Gateway'
          : 'Ackwrap Direct';
      final section = [
        '[model_providers.$managedCodexProvider]',
        'name = ${jsonEncode(label)}',
        'base_url = ${jsonEncode(baseUrl)}',
        'wire_api = "responses"',
        'requires_openai_auth = true',
      ].join('\n');
      cfgNext = beforeToml.replaceSection(
        'model_providers',
        managedCodexProvider,
        topLevel: {
          'model_provider': jsonEncode(managedCodexProvider),
          if (model.isNotEmpty) 'model': jsonEncode(model),
          if (reasoningEffort.isNotEmpty)
            'model_reasoning_effort': jsonEncode(reasoningEffort)
          else if (beforeToml.values.containsKey('model_reasoning_effort'))
            'model_reasoning_effort': null,
        },
        section: section,
      );
      if (apiKey.isNotEmpty) {
        authAfter['OPENAI_API_KEY'] = apiKey;
      } else {
        authAfter.remove('OPENAI_API_KEY');
      }
    }

    const encoder = JsonEncoder.withIndent('  ');
    final authNext = mode == AiClientMode.official && authExisting == null
        ? null
        : '${encoder.convert(authAfter)}\n';
    final cfgChanged = mode == AiClientMode.official && cfgExisting == null
        ? false
        : cfgExisting != cfgNext;
    final cfgPreview = AiClientFilePreview(
      filePath: configFile.path,
      existed: cfgExisting != null,
      changed: cfgChanged,
      beforeRedacted: cfgExisting == null ? '' : _redactToml(beforeToml),
      afterRedacted: cfgNext.trim().isEmpty
          ? ''
          : _redactToml(CodexToml.parse(cfgNext)),
    );
    final authPreview = AiClientFilePreview(
      filePath: authFile.path,
      existed: authExisting != null,
      changed: authNext != null && authExisting != authNext,
      beforeRedacted: authExisting == null
          ? ''
          : '${encoder.convert(_redactCodexAuth(authBefore))}\n',
      afterRedacted: authNext == null
          ? ''
          : '${encoder.convert(_redactCodexAuth(authAfter))}\n',
    );

    return AiClientApplyPlan._(
      [
        if (cfgChanged)
          _PlannedWrite(
            file: configFile,
            existingContent: cfgExisting,
            nextContent: cfgNext,
            baseFingerprint: cfgExisting == null ? null : _sha256(cfgExisting),
            preview: cfgPreview,
          ),
        if (authNext != null &&
            (authExisting != authNext || mode == AiClientMode.gateway))
          _PlannedWrite(
            file: authFile,
            existingContent: authExisting,
            nextContent: authNext,
            baseFingerprint: authExisting == null
                ? null
                : _sha256(authExisting),
            preview: authPreview,
          ),
      ],
      client: AiCliClient.codex,
      mode: mode,
      targetBaseUrl: baseUrl,
      targetModel: model,
      preservesOfficialOAuth: hasOAuth,
      conflicts: conflicts,
      blockingIssue: null,
      files: [cfgPreview, authPreview],
    );
  }

  /// Explicitly initiated by the user to remove the deprecated
  /// `[model_providers.ackwrap_profile]` section from Codex config.
  Future<AiClientApplyPlan> previewLegacyCodexCleanup() async {
    final home = resolveHomeDirectory();
    if (home == null) {
      throw const FileSystemException('Home directory unavailable');
    }
    final configFile = _codexConfigFile(home);
    _rejectSymlink(configFile);
    final cfgExisting = _readRegularOrNull(configFile);
    final conflicts = <AiClientConflictKind>[
      AiClientConflictKind.legacyConfigDetected,
    ];
    if (cfgExisting == null) {
      return AiClientApplyPlan._(
        const [],
        client: AiCliClient.codex,
        mode: AiClientMode.official,
        targetBaseUrl: '',
        targetModel: '',
        preservesOfficialOAuth: false,
        conflicts: conflicts,
        blockingIssue: null,
        files: const [],
        isLegacyCleanup: true,
      );
    }
    final CodexToml beforeToml;
    try {
      beforeToml = CodexToml.parse(cfgExisting);
    } catch (_) {
      conflicts.add(AiClientConflictKind.invalidExistingConfig);
      return AiClientApplyPlan._(
        const [],
        client: AiCliClient.codex,
        mode: AiClientMode.official,
        targetBaseUrl: '',
        targetModel: '',
        preservesOfficialOAuth: false,
        conflicts: conflicts,
        blockingIssue: AiClientConflictKind.invalidExistingConfig,
        files: const [],
        isLegacyCleanup: true,
      );
    }

    final cfgNext = beforeToml.replaceSection(
      'model_providers',
      legacyCodexProvider,
      topLevel: {
        if (beforeToml.values['model_provider'] == legacyCodexProvider)
          'model_provider': null,
      },
    );
    final preview = AiClientFilePreview(
      filePath: configFile.path,
      existed: true,
      changed: cfgExisting != cfgNext,
      beforeRedacted: _redactToml(beforeToml),
      afterRedacted: cfgNext.trim().isEmpty
          ? ''
          : _redactToml(CodexToml.parse(cfgNext)),
    );
    return AiClientApplyPlan._(
      [
        _PlannedWrite(
          file: configFile,
          existingContent: cfgExisting,
          nextContent: cfgNext,
          baseFingerprint: _sha256(cfgExisting),
          preview: preview,
        ),
      ],
      client: AiCliClient.codex,
      mode: AiClientMode.official,
      targetBaseUrl: '',
      targetModel: '',
      preservesOfficialOAuth: false,
      conflicts: conflicts,
      blockingIssue: null,
      files: [preview],
      isLegacyCleanup: true,
    );
  }

  Future<void> apply(AiClientApplyPlan plan) => applyTogether([plan]);

  // One backup/write set for all confirmed CLI previews. If the local service
  // rejects the corresponding workspace change, restore only our own writes.
  Future<void> applyTogether(
    List<AiClientApplyPlan> plans, {
    Future<void> Function()? commitWorkspace,
    String? gatewayInstance,
  }) async {
    final mutations = [
      for (final plan in plans) ..._mutations(plan, gatewayInstance),
    ];
    await _commitWithWorkspace(mutations, commitWorkspace);
  }

  Future<void> _commitWithWorkspace(
    List<_FileMutation> mutations,
    Future<void> Function()? commitWorkspace,
  ) async {
    if (mutations.map((m) => m.file.path).toSet().length != mutations.length) {
      throw const AiClientConflictException(
        AiClientConflictCode.changedSincePreview,
      );
    }
    _commitAtomically(mutations);
    try {
      await commitWorkspace?.call();
    } catch (_) {
      final rollback = <_FileMutation>[];
      for (final m in mutations.reversed) {
        _rejectSymlink(m.file);
        if (_readRegularOrNull(m.file) != m.after) {
          throw AiClientConflictException(
            AiClientConflictCode.modifiedExternally,
            m.file.path,
          );
        }
        rollback.add(
          _FileMutation(file: m.file, before: m.after, after: m.before),
        );
      }
      _commitAtomically(rollback);
      rethrow;
    }
  }

  List<_FileMutation> _mutations(
    AiClientApplyPlan plan,
    String? gatewayInstance,
  ) {
    if (!plan.canApply) {
      throw StateError('Cannot apply a plan with blocking issues');
    }
    if (plan._writes.isEmpty) return const [];

    final home = resolveHomeDirectory();
    final targets = home == null
        ? <String>{}
        : _targets(home, plan.client).map((file) => file.absolute.path).toSet();
    if (plan._writes.any(
      (write) => !targets.contains(write.file.absolute.path),
    )) {
      throw const AiClientConflictException(
        AiClientConflictCode.changedSincePreview,
      );
    }

    // Optimistic concurrency check: refuse to overwrite if any target changed
    // between preview() and apply().
    for (final w in plan._writes) {
      _rejectSymlink(w.file);
      final current = _readRegularOrNull(w.file);
      final currentFp = current == null ? null : _sha256(current);
      if (currentFp != w.baseFingerprint) {
        throw AiClientConflictException(
          AiClientConflictCode.changedSincePreview,
          w.file.path,
        );
      }
    }

    final changes = <_FileMutation>[];
    for (final w in plan._writes) {
      final file = w.file;
      final stampInstance =
          plan.mode == AiClientMode.gateway &&
          gatewayInstance != null &&
          gatewayInstance.isNotEmpty &&
          file.path == _credentialFile(home!, plan.client).path;
      if (!w.preview.changed && !(stampInstance && _hasManagedBackup(file))) {
        continue;
      }
      final origFile = _origBackupFile(file);
      final absentFile = _absentBackupFile(file);
      final metaFile = _metaFile(file);
      _rejectSymlink(origFile);
      _rejectSymlink(absentFile);
      _rejectSymlink(metaFile);

      String? origHash;
      if (!origFile.existsSync() && !absentFile.existsSync()) {
        if (w.existingContent == null) {
          changes.add(
            _FileMutation(file: absentFile, before: null, after: 'absent\n'),
          );
          origHash = null;
        } else {
          changes.add(
            _FileMutation(
              file: origFile,
              before: null,
              after: w.existingContent,
            ),
          );
          origHash = _sha256(w.existingContent!);
        }
      } else {
        origHash = _readOriginalHash(file);
      }

      // Store only the public generation of the verified gateway. Codex may
      // rotate auth.json without changing config.toml when a port is reused.
      final metaPayload =
          '${const JsonEncoder.withIndent('  ').convert({'orig_sha256': origHash, 'written_sha256': _sha256(w.nextContent), if (stampInstance) 'gateway_instance': gatewayInstance, 'mode': plan.isLegacyCleanup ? 'legacy_cleanup' : plan.mode.id})}\n';
      changes.add(
        _FileMutation(
          file: metaFile,
          before: _readRegularOrNull(metaFile),
          after: metaPayload,
        ),
      );
      if (!w.preview.changed) continue;
      changes.add(
        _FileMutation(
          file: file,
          before: w.existingContent,
          after: w.nextContent,
        ),
      );
    }

    return changes;
  }

  File _credentialFile(Directory home, AiCliClient client) =>
      client == AiCliClient.codex
      ? _codexAuthFile(home)
      : _targets(home, client).single;

  bool matchesGateway(AiCliClient client, String? instance) {
    final home = resolveHomeDirectory();
    if (home == null ||
        instance == null ||
        instance.isEmpty ||
        matchesManagedFiles(client) != true) {
      return false;
    }
    try {
      final file = _credentialFile(home, client);
      final meta = _readRegularOrNull(_metaFile(file));
      if (meta == null || !_hasManagedBackup(file)) return false;
      final data = jsonDecode(meta);
      return data['mode'] == AiClientMode.gateway.id &&
          data['gateway_instance'] == instance;
    } catch (_) {
      return false;
    }
  }

  // Compare managed files only. Disk consistency cannot prove a running
  // CLI has already reloaded them.
  bool? matchesManagedFiles(AiCliClient client) {
    final home = resolveHomeDirectory();
    if (home == null) return null;
    try {
      var found = false;
      for (final file in _targets(home, client)) {
        if (!_hasManagedBackup(file)) continue;
        found = true;
        final meta = _readRegularOrNull(_metaFile(file));
        final content = _readRegularOrNull(file);
        if (meta == null ||
            content == null ||
            jsonDecode(meta)['written_sha256'] != _sha256(content)) {
          return false;
        }
      }
      return found ? true : null;
    } catch (_) {
      return false;
    }
  }

  List<File> _targets(Directory home, AiCliClient client) => switch (client) {
    AiCliClient.claudeCode => [_claudeSettingsFile(home)],
    AiCliClient.codex => [_codexConfigFile(home), _codexAuthFile(home)],
    AiCliClient.antigravity => [_agyLaunchFile(home)],
    AiCliClient.openCode => [_openCodeConfigFile(home)],
    AiCliClient.claudeDesktop => [_claudeDesktopConfigFile(home)],
    AiCliClient.cursorCli => [_cursorConfigFile(home)],
    AiCliClient.copilotCli => [_copilotConfigFile(home)],
  };

  Future<bool> restore(AiCliClient client, {bool force = false}) async {
    final home = resolveHomeDirectory();
    if (home == null) return false;
    final targets = _targets(home, client);
    if (!targets.any(_hasManagedBackup)) return false;

    final changes = <_FileMutation>[];
    for (final file in targets) {
      if (!_hasManagedBackup(file)) continue;
      _rejectSymlink(file);
      final origFile = _origBackupFile(file);
      final absentFile = _absentBackupFile(file);
      final metaFile = _metaFile(file);
      _rejectSymlink(origFile);
      _rejectSymlink(absentFile);
      _rejectSymlink(metaFile);

      if (origFile.existsSync() && absentFile.existsSync()) {
        throw AiClientConflictException(
          AiClientConflictCode.backupCorrupted,
          file.path,
        );
      }

      final current = _readRegularOrNull(file);
      final metaRaw = _readRegularOrNull(metaFile);
      if (!force) {
        if (metaRaw == null) {
          throw AiClientConflictException(
            AiClientConflictCode.modifiedExternally,
            file.path,
          );
        }
        String? expectedWritten;
        try {
          final decoded = jsonDecode(metaRaw);
          if (decoded is Map && decoded['written_sha256'] is String) {
            expectedWritten = decoded['written_sha256'] as String;
          }
        } catch (_) {
          throw AiClientConflictException(
            AiClientConflictCode.backupCorrupted,
            file.path,
          );
        }
        final currentHash = current == null ? null : _sha256(current);
        if (expectedWritten == null || currentHash != expectedWritten) {
          throw AiClientConflictException(
            AiClientConflictCode.modifiedExternally,
            file.path,
          );
        }
      }

      final String? restoreContent = absentFile.existsSync()
          ? null
          : _readRegularOrNull(origFile);
      if (!absentFile.existsSync() && restoreContent == null) {
        throw AiClientConflictException(
          AiClientConflictCode.backupCorrupted,
          file.path,
        );
      }

      changes.add(
        _FileMutation(file: file, before: current, after: restoreContent),
      );
      if (origFile.existsSync()) {
        changes.add(
          _FileMutation(
            file: origFile,
            before: _readRegularOrNull(origFile),
            after: null,
          ),
        );
      }
      if (absentFile.existsSync()) {
        changes.add(
          _FileMutation(
            file: absentFile,
            before: _readRegularOrNull(absentFile),
            after: null,
          ),
        );
      }
      if (metaFile.existsSync()) {
        changes.add(
          _FileMutation(file: metaFile, before: metaRaw, after: null),
        );
      }
    }

    _commitAtomically(changes);
    return true;
  }

  static File _claudeSettingsFile(Directory home) {
    final sep = Platform.pathSeparator;
    return File('${home.path}$sep.claude${sep}settings.json');
  }

  static File _claudeOAuthFile(Directory home) {
    final sep = Platform.pathSeparator;
    return File('${home.path}$sep.claude.json');
  }

  static File _codexConfigFile(Directory home) {
    final sep = Platform.pathSeparator;
    return File('${home.path}$sep.codex${sep}config.toml');
  }

  static File _codexAuthFile(Directory home) {
    final sep = Platform.pathSeparator;
    return File('${home.path}$sep.codex${sep}auth.json');
  }

  // Only a workbench launch reads this private file. agy does not load .env.
  // See yetone/magpie internal/agent/agy.go @ 3b79fa0 (MIT).
  static File _agyFile(Directory home, String name) {
    final sep = Platform.pathSeparator;
    return File('${home.path}$sep.gemini${sep}antigravity-cli$sep$name');
  }

  static File _agyLaunchFile(Directory home) =>
      _agyFile(home, 'ackwrap-launch.env');

  static File _openCodeConfigFile(Directory home) {
    final sep = Platform.pathSeparator;
    final jsonc = File(
      '${home.path}$sep.config${sep}opencode${sep}opencode.jsonc',
    );
    if (jsonc.existsSync()) return jsonc;
    return File('${home.path}$sep.config${sep}opencode${sep}opencode.json');
  }

  static File _claudeDesktopConfigFile(Directory home) {
    final sep = Platform.pathSeparator;
    if (Platform.isWindows) {
      return File(
        '${home.path}${sep}AppData${sep}Roaming${sep}Claude${sep}claude_desktop_config.json',
      );
    }
    if (Platform.isMacOS) {
      return File(
        '${home.path}${sep}Library${sep}Application Support${sep}Claude${sep}claude_desktop_config.json',
      );
    }
    return File(
      '${home.path}$sep.config${sep}Claude${sep}claude_desktop_config.json',
    );
  }

  static File _cursorConfigFile(Directory home) {
    final sep = Platform.pathSeparator;
    return File('${home.path}$sep.cursor${sep}cli-config.json');
  }

  static File _copilotConfigFile(Directory home) {
    final sep = Platform.pathSeparator;
    return File('${home.path}$sep.copilot${sep}config.json');
  }

  AiClientStatus _inspectAntigravity(Directory home, {int? gatewayPort}) {
    final settings = _agyFile(home, 'settings.json');
    final launch = _agyLaunchFile(home);
    final raw = _readRegularOrNull(launch);
    final config = _readRegularOrNull(settings);
    final env = _parseDotEnv(raw ?? '');
    final base = env['GOOGLE_GEMINI_BASE_URL'] ?? '';
    final enabled = base.isNotEmpty;
    var model = env['ACKWRAP_MODEL'] ?? '';
    var mode = AiClientDetectedMode.unconfigured;
    if (enabled) {
      mode =
          _isLoopbackUrl(base, port: gatewayPort) ||
              (_readMetaMode(launch) == AiClientMode.gateway.id &&
                  _isLoopbackUrl(base))
          ? AiClientDetectedMode.gateway
          : AiClientDetectedMode.direct;
      if ((env['GEMINI_API_KEY'] ?? '').isEmpty) {
        mode = AiClientDetectedMode.invalid;
      }
    } else if (config != null) {
      try {
        final value = jsonDecode(_stripBom(config));
        if (value is! Map) throw const FormatException();
        if (value['model'] is String) model = value['model'];
        mode = value['modelProvider'] == 'gemini'
            ? AiClientDetectedMode.direct
            : AiClientDetectedMode.official;
      } on FormatException {
        mode = AiClientDetectedMode.invalid;
      }
    }
    return AiClientStatus(
      client: AiCliClient.antigravity,
      configPath: enabled ? launch.path : settings.path,
      configExists: enabled || config != null,
      parseError: mode == AiClientDetectedMode.invalid,
      hasOfficialOAuth: false,
      detectedMode: mode,
      activeBaseUrl: base,
      activeModel: model,
      managedByAckwrap: enabled && _readMetaMode(launch) != null,
      hasBackup: _hasManagedBackup(launch),
      hasLegacyConfig: false,
    );
  }

  static bool validAgyModel(String value) =>
      RegExp(r'^[a-zA-Z0-9_][a-zA-Z0-9_./:+@-]{0,255}$').hasMatch(value);

  AiClientApplyPlan _previewAntigravity(
    Directory home, {
    required AiClientMode mode,
    required String baseUrl,
    required String apiKey,
    required String model,
    required List<AiClientConflictKind> conflicts,
  }) {
    final envFile = _agyLaunchFile(home);
    _rejectSymlink(envFile);
    if (mode != AiClientMode.official &&
        (apiKey.isEmpty || (model.isNotEmpty && !validAgyModel(model)))) {
      throw const FormatException('Invalid Antigravity key or model');
    }
    const hasOAuth = false;

    final existing = _readRegularOrNull(envFile);
    if (mode == AiClientMode.official && existing == null) {
      final preview = AiClientFilePreview(
        filePath: envFile.path,
        existed: false,
        changed: false,
        beforeRedacted: '',
        afterRedacted: '',
      );
      return AiClientApplyPlan._(
        const [],
        client: AiCliClient.antigravity,
        mode: mode,
        targetBaseUrl: baseUrl,
        targetModel: model,
        preservesOfficialOAuth: hasOAuth,
        conflicts: conflicts,
        blockingIssue: null,
        files: [preview],
      );
    }

    final beforeMap = _parseDotEnv(existing ?? '');
    if ((beforeMap['GOOGLE_GEMINI_BASE_URL'] ?? '').isNotEmpty &&
        _readMetaMode(envFile) == null) {
      conflicts.add(AiClientConflictKind.existingCustomConfig);
    }

    final updates = <String, String?>{
      'GOOGLE_GEMINI_BASE_URL': mode == AiClientMode.official ? null : baseUrl,
      'GEMINI_API_KEY': mode == AiClientMode.official || apiKey.isEmpty
          ? null
          : apiKey,
      'ACKWRAP_MODEL': mode == AiClientMode.official || model.isEmpty
          ? null
          : model,
    };
    final nextContent = _updateDotEnv(existing ?? '', updates);
    final preview = AiClientFilePreview(
      filePath: envFile.path,
      existed: existing != null,
      changed: existing != nextContent,
      beforeRedacted: existing == null ? '' : _redactDotEnv(existing),
      afterRedacted: _redactDotEnv(nextContent),
    );
    return AiClientApplyPlan._(
      [
        _PlannedWrite(
          file: envFile,
          existingContent: existing,
          nextContent: nextContent,
          baseFingerprint: existing == null ? null : _sha256(existing),
          preview: preview,
        ),
      ],
      client: AiCliClient.antigravity,
      mode: mode,
      targetBaseUrl: baseUrl,
      targetModel: model,
      preservesOfficialOAuth: hasOAuth,
      conflicts: conflicts,
      blockingIssue: null,
      files: [preview],
    );
  }

  AiClientStatus _inspectOpenCode(Directory home, {int? gatewayPort}) {
    final cfgFile = _openCodeConfigFile(home);
    final raw = _readRegularOrNull(cfgFile);
    final hasBackup = _hasManagedBackup(cfgFile);
    if (raw == null) {
      return AiClientStatus(
        client: AiCliClient.openCode,
        configPath: cfgFile.path,
        configExists: false,
        parseError: false,
        hasOfficialOAuth: false,
        detectedMode: AiClientDetectedMode.unconfigured,
        activeBaseUrl: '',
        activeModel: '',
        managedByAckwrap: false,
        hasBackup: hasBackup,
        hasLegacyConfig: false,
      );
    }
    try {
      final root = _decodeJsonObjectOrEmpty(raw);
      final providers = root['provider'] is Map
          ? root['provider'] as Map
          : const <Object?, Object?>{};
      final managed = providers[managedCodexProvider] is Map
          ? providers[managedCodexProvider] as Map
          : null;
      final options = managed?['options'] is Map
          ? managed!['options'] as Map
          : const <Object?, Object?>{};
      final baseUrl = _str(options['baseURL']);
      final model = _str(root['model']);
      final metaMode = _readMetaMode(cfgFile);

      final AiClientDetectedMode mode;
      if (managed == null || baseUrl.isEmpty) {
        mode = providers.isNotEmpty
            ? AiClientDetectedMode.direct
            : AiClientDetectedMode.unconfigured;
      } else if (_isLoopbackUrl(baseUrl, port: gatewayPort) ||
          (metaMode == AiClientMode.gateway.id && _isLoopbackUrl(baseUrl))) {
        mode = AiClientDetectedMode.gateway;
      } else {
        mode = AiClientDetectedMode.direct;
      }

      return AiClientStatus(
        client: AiCliClient.openCode,
        configPath: cfgFile.path,
        configExists: true,
        parseError: false,
        hasOfficialOAuth: false,
        detectedMode: mode,
        activeBaseUrl: baseUrl,
        activeModel: model,
        managedByAckwrap: managed != null,
        hasBackup: hasBackup,
        hasLegacyConfig: false,
      );
    } catch (_) {
      return AiClientStatus(
        client: AiCliClient.openCode,
        configPath: cfgFile.path,
        configExists: true,
        parseError: true,
        hasOfficialOAuth: false,
        detectedMode: AiClientDetectedMode.invalid,
        activeBaseUrl: '',
        activeModel: '',
        managedByAckwrap: false,
        hasBackup: hasBackup,
        hasLegacyConfig: false,
      );
    }
  }

  AiClientApplyPlan _previewOpenCode(
    Directory home, {
    required AiClientMode mode,
    required String baseUrl,
    required String apiKey,
    required String model,
    required List<AiClientConflictKind> conflicts,
  }) {
    final cfgFile = _openCodeConfigFile(home);
    _rejectSymlink(cfgFile);
    final existing = _readRegularOrNull(cfgFile);
    if (mode == AiClientMode.official && existing == null) {
      final preview = AiClientFilePreview(
        filePath: cfgFile.path,
        existed: false,
        changed: false,
        beforeRedacted: '',
        afterRedacted: '',
      );
      return AiClientApplyPlan._(
        const [],
        client: AiCliClient.openCode,
        mode: mode,
        targetBaseUrl: baseUrl,
        targetModel: model,
        preservesOfficialOAuth: false,
        conflicts: conflicts,
        blockingIssue: null,
        files: [preview],
      );
    }
    final Map<String, Object?> beforeMap;
    try {
      beforeMap = _decodeJsonObjectOrEmpty(existing ?? '');
    } catch (_) {
      conflicts.add(AiClientConflictKind.invalidExistingConfig);
      return AiClientApplyPlan._(
        const [],
        client: AiCliClient.openCode,
        mode: mode,
        targetBaseUrl: baseUrl,
        targetModel: model,
        preservesOfficialOAuth: false,
        conflicts: conflicts,
        blockingIssue: AiClientConflictKind.invalidExistingConfig,
        files: const [],
      );
    }

    final afterMap = Map<String, Object?>.from(beforeMap);
    final providers = beforeMap['provider'] is Map
        ? Map<String, Object?>.from(beforeMap['provider'] as Map)
        : <String, Object?>{};
    final existingModel = _str(beforeMap['model']);
    if (existingModel.isNotEmpty &&
        !existingModel.startsWith('$managedCodexProvider/')) {
      conflicts.add(AiClientConflictKind.existingCustomConfig);
    }

    if (mode == AiClientMode.official) {
      providers.remove(managedCodexProvider);
      if (providers.isEmpty) {
        afterMap.remove('provider');
      } else {
        afterMap['provider'] = providers;
      }
      if (existingModel.startsWith('$managedCodexProvider/')) {
        afterMap.remove('model');
      }
    } else {
      final effectiveModel = model.isEmpty ? 'default' : model;
      providers[managedCodexProvider] = {
        'npm': '@ai-sdk/openai-compatible',
        'name': mode == AiClientMode.gateway
            ? 'Ackwrap Gateway'
            : 'Ackwrap Direct',
        'options': {
          'baseURL': baseUrl,
          if (apiKey.isNotEmpty) 'apiKey': apiKey,
        },
        'models': {
          effectiveModel: {'name': effectiveModel},
        },
      };
      afterMap['provider'] = providers;
      if (model.isNotEmpty) {
        afterMap['model'] = '$managedCodexProvider/$model';
      }
    }

    const encoder = JsonEncoder.withIndent('  ');
    final nextContent = existing != null && JsoncEditor.hasComments(existing)
        ? JsoncEditor.patchTopLevel(
            existing,
            {
              if (afterMap.containsKey('provider'))
                'provider': afterMap['provider'],
              if (afterMap.containsKey('model')) 'model': afterMap['model'],
            },
            removeKeys: {
              if (!afterMap.containsKey('provider')) 'provider',
              if (!afterMap.containsKey('model')) 'model',
            },
          )
        : '${encoder.convert(afterMap)}\n';
    final preview = AiClientFilePreview(
      filePath: cfgFile.path,
      existed: existing != null,
      changed: existing != nextContent,
      beforeRedacted: existing == null
          ? ''
          : '${encoder.convert(_redactJsonValue(beforeMap))}\n',
      afterRedacted: '${encoder.convert(_redactJsonValue(afterMap))}\n',
    );
    return AiClientApplyPlan._(
      [
        _PlannedWrite(
          file: cfgFile,
          existingContent: existing,
          nextContent: nextContent,
          baseFingerprint: existing == null ? null : _sha256(existing),
          preview: preview,
        ),
      ],
      client: AiCliClient.openCode,
      mode: mode,
      targetBaseUrl: baseUrl,
      targetModel: model,
      preservesOfficialOAuth: false,
      conflicts: conflicts,
      blockingIssue: null,
      files: [preview],
    );
  }

  AiClientStatus _inspectClaudeDesktop(Directory home, {int? gatewayPort}) {
    final cfgFile = _claudeDesktopConfigFile(home);
    final raw = _readRegularOrNull(cfgFile);
    final hasBackup = _hasManagedBackup(cfgFile);
    if (raw == null) {
      return AiClientStatus(
        client: AiCliClient.claudeDesktop,
        configPath: cfgFile.path,
        configExists: false,
        parseError: false,
        hasOfficialOAuth: false,
        detectedMode: AiClientDetectedMode.unconfigured,
        activeBaseUrl: '',
        activeModel: '',
        managedByAckwrap: false,
        hasBackup: hasBackup,
        hasLegacyConfig: false,
      );
    }
    try {
      final root = _decodeJsonObjectOrEmpty(raw);
      final managed = root[managedCodexProvider] is Map
          ? root[managedCodexProvider] as Map
          : null;
      final baseUrl = _str(managed?['baseUrl']);
      final model = _str(managed?['model']);
      final metaMode = _readMetaMode(cfgFile);
      final AiClientDetectedMode mode;
      if (managed == null || baseUrl.isEmpty) {
        mode = AiClientDetectedMode.official;
      } else if (_isLoopbackUrl(baseUrl, port: gatewayPort) ||
          (metaMode == AiClientMode.gateway.id && _isLoopbackUrl(baseUrl))) {
        mode = AiClientDetectedMode.gateway;
      } else {
        mode = AiClientDetectedMode.direct;
      }
      return AiClientStatus(
        client: AiCliClient.claudeDesktop,
        configPath: cfgFile.path,
        configExists: true,
        parseError: false,
        hasOfficialOAuth: false,
        detectedMode: mode,
        activeBaseUrl: baseUrl,
        activeModel: model,
        managedByAckwrap: managed != null,
        hasBackup: hasBackup,
        hasLegacyConfig: false,
      );
    } catch (_) {
      return AiClientStatus(
        client: AiCliClient.claudeDesktop,
        configPath: cfgFile.path,
        configExists: true,
        parseError: true,
        hasOfficialOAuth: false,
        detectedMode: AiClientDetectedMode.invalid,
        activeBaseUrl: '',
        activeModel: '',
        managedByAckwrap: false,
        hasBackup: hasBackup,
        hasLegacyConfig: false,
      );
    }
  }

  AiClientApplyPlan _previewClaudeDesktop(
    Directory home, {
    required AiClientMode mode,
    required String baseUrl,
    required String apiKey,
    required String model,
    required List<AiClientConflictKind> conflicts,
  }) => _previewJsonGatewaySection(
    client: AiCliClient.claudeDesktop,
    cfgFile: _claudeDesktopConfigFile(home),
    mode: mode,
    baseUrl: baseUrl,
    apiKey: apiKey,
    model: model,
    conflicts: conflicts,
    sectionKey: managedCodexProvider,
  );

  AiClientStatus _inspectCursor(Directory home, {int? gatewayPort}) =>
      _inspectJsonSimpleGateway(
        client: AiCliClient.cursorCli,
        cfgFile: _cursorConfigFile(home),
        gatewayPort: gatewayPort,
        urlKey: 'apiBaseUrl',
        keyKey: 'apiKey',
        modelKey: 'model',
      );

  AiClientApplyPlan _previewCursor(
    Directory home, {
    required AiClientMode mode,
    required String baseUrl,
    required String apiKey,
    required String model,
    required List<AiClientConflictKind> conflicts,
  }) => _previewJsonSimpleGateway(
    client: AiCliClient.cursorCli,
    cfgFile: _cursorConfigFile(home),
    mode: mode,
    baseUrl: baseUrl,
    apiKey: apiKey,
    model: model,
    conflicts: conflicts,
    urlKey: 'apiBaseUrl',
    keyKey: 'apiKey',
    modelKey: 'model',
  );

  AiClientStatus _inspectCopilot(Directory home, {int? gatewayPort}) =>
      _inspectJsonSimpleGateway(
        client: AiCliClient.copilotCli,
        cfgFile: _copilotConfigFile(home),
        gatewayPort: gatewayPort,
        urlKey: 'baseUrl',
        keyKey: 'apiKey',
        modelKey: 'model',
      );

  AiClientApplyPlan _previewCopilot(
    Directory home, {
    required AiClientMode mode,
    required String baseUrl,
    required String apiKey,
    required String model,
    required List<AiClientConflictKind> conflicts,
  }) => _previewJsonSimpleGateway(
    client: AiCliClient.copilotCli,
    cfgFile: _copilotConfigFile(home),
    mode: mode,
    baseUrl: baseUrl,
    apiKey: apiKey,
    model: model,
    conflicts: conflicts,
    urlKey: 'baseUrl',
    keyKey: 'apiKey',
    modelKey: 'model',
  );

  AiClientStatus _inspectJsonSimpleGateway({
    required AiCliClient client,
    required File cfgFile,
    required int? gatewayPort,
    required String urlKey,
    required String keyKey,
    required String modelKey,
  }) {
    final raw = _readRegularOrNull(cfgFile);
    final hasBackup = _hasManagedBackup(cfgFile);
    if (raw == null) {
      return AiClientStatus(
        client: client,
        configPath: cfgFile.path,
        configExists: false,
        parseError: false,
        hasOfficialOAuth: false,
        detectedMode: AiClientDetectedMode.unconfigured,
        activeBaseUrl: '',
        activeModel: '',
        managedByAckwrap: false,
        hasBackup: hasBackup,
        hasLegacyConfig: false,
      );
    }
    try {
      final root = _decodeJsonObjectOrEmpty(raw);
      final baseUrl = _str(root[urlKey]);
      final apiKey = _str(root[keyKey]);
      final model = _str(root[modelKey]);
      final metaMode = _readMetaMode(cfgFile);
      final hasOverride = baseUrl.isNotEmpty || apiKey.isNotEmpty;
      final AiClientDetectedMode mode;
      if (!hasOverride) {
        mode = AiClientDetectedMode.official;
      } else if (_isLoopbackUrl(baseUrl, port: gatewayPort) ||
          (metaMode == AiClientMode.gateway.id && _isLoopbackUrl(baseUrl))) {
        mode = AiClientDetectedMode.gateway;
      } else {
        mode = AiClientDetectedMode.direct;
      }
      return AiClientStatus(
        client: client,
        configPath: cfgFile.path,
        configExists: true,
        parseError: false,
        hasOfficialOAuth: false,
        detectedMode: mode,
        activeBaseUrl: baseUrl,
        activeModel: model,
        managedByAckwrap: metaMode != null && hasOverride,
        hasBackup: hasBackup,
        hasLegacyConfig: false,
      );
    } catch (_) {
      return AiClientStatus(
        client: client,
        configPath: cfgFile.path,
        configExists: true,
        parseError: true,
        hasOfficialOAuth: false,
        detectedMode: AiClientDetectedMode.invalid,
        activeBaseUrl: '',
        activeModel: '',
        managedByAckwrap: false,
        hasBackup: hasBackup,
        hasLegacyConfig: false,
      );
    }
  }

  AiClientApplyPlan _previewJsonSimpleGateway({
    required AiCliClient client,
    required File cfgFile,
    required AiClientMode mode,
    required String baseUrl,
    required String apiKey,
    required String model,
    required List<AiClientConflictKind> conflicts,
    required String urlKey,
    required String keyKey,
    required String modelKey,
  }) {
    _rejectSymlink(cfgFile);
    final existing = _readRegularOrNull(cfgFile);
    if (mode == AiClientMode.official && existing == null) {
      final preview = AiClientFilePreview(
        filePath: cfgFile.path,
        existed: false,
        changed: false,
        beforeRedacted: '',
        afterRedacted: '',
      );
      return AiClientApplyPlan._(
        const [],
        client: client,
        mode: mode,
        targetBaseUrl: baseUrl,
        targetModel: model,
        preservesOfficialOAuth: false,
        conflicts: conflicts,
        blockingIssue: null,
        files: [preview],
      );
    }
    final Map<String, Object?> beforeMap;
    try {
      beforeMap = _decodeJsonObjectOrEmpty(existing ?? '');
    } catch (_) {
      conflicts.add(AiClientConflictKind.invalidExistingConfig);
      return AiClientApplyPlan._(
        const [],
        client: client,
        mode: mode,
        targetBaseUrl: baseUrl,
        targetModel: model,
        preservesOfficialOAuth: false,
        conflicts: conflicts,
        blockingIssue: AiClientConflictKind.invalidExistingConfig,
        files: const [],
      );
    }
    final updates = <String, Object?>{};
    final remove = <String>{};
    if (mode == AiClientMode.official) {
      remove.addAll([urlKey, keyKey, modelKey]);
    } else {
      updates[urlKey] = baseUrl;
      if (apiKey.isNotEmpty) {
        updates[keyKey] = apiKey;
      } else {
        remove.add(keyKey);
      }
      if (model.isNotEmpty) {
        updates[modelKey] = model;
      } else {
        remove.add(modelKey);
      }
    }
    final afterMap = Map<String, Object?>.from(beforeMap)
      ..removeWhere((k, _) => remove.contains(k))
      ..addAll(updates);
    final nextContent = JsoncEditor.patchTopLevel(
      existing,
      updates,
      removeKeys: remove,
    );
    const encoder = JsonEncoder.withIndent('  ');
    final preview = AiClientFilePreview(
      filePath: cfgFile.path,
      existed: existing != null,
      changed: existing != nextContent,
      beforeRedacted: existing == null
          ? ''
          : '${encoder.convert(_redactJsonValue(beforeMap))}\n',
      afterRedacted: '${encoder.convert(_redactJsonValue(afterMap))}\n',
    );
    return AiClientApplyPlan._(
      [
        _PlannedWrite(
          file: cfgFile,
          existingContent: existing,
          nextContent: nextContent,
          baseFingerprint: existing == null ? null : _sha256(existing),
          preview: preview,
        ),
      ],
      client: client,
      mode: mode,
      targetBaseUrl: baseUrl,
      targetModel: model,
      preservesOfficialOAuth: false,
      conflicts: conflicts,
      blockingIssue: null,
      files: [preview],
    );
  }

  AiClientApplyPlan _previewJsonGatewaySection({
    required AiCliClient client,
    required File cfgFile,
    required AiClientMode mode,
    required String baseUrl,
    required String apiKey,
    required String model,
    required List<AiClientConflictKind> conflicts,
    required String sectionKey,
  }) {
    _rejectSymlink(cfgFile);
    final existing = _readRegularOrNull(cfgFile);
    if (mode == AiClientMode.official && existing == null) {
      final preview = AiClientFilePreview(
        filePath: cfgFile.path,
        existed: false,
        changed: false,
        beforeRedacted: '',
        afterRedacted: '',
      );
      return AiClientApplyPlan._(
        const [],
        client: client,
        mode: mode,
        targetBaseUrl: baseUrl,
        targetModel: model,
        preservesOfficialOAuth: false,
        conflicts: conflicts,
        blockingIssue: null,
        files: [preview],
      );
    }
    final Map<String, Object?> beforeMap;
    try {
      beforeMap = _decodeJsonObjectOrEmpty(existing ?? '');
    } catch (_) {
      conflicts.add(AiClientConflictKind.invalidExistingConfig);
      return AiClientApplyPlan._(
        const [],
        client: client,
        mode: mode,
        targetBaseUrl: baseUrl,
        targetModel: model,
        preservesOfficialOAuth: false,
        conflicts: conflicts,
        blockingIssue: AiClientConflictKind.invalidExistingConfig,
        files: const [],
      );
    }
    final updates = <String, Object?>{};
    final remove = <String>{};
    if (mode == AiClientMode.official) {
      remove.add(sectionKey);
    } else {
      updates[sectionKey] = {
        'mode': mode.id,
        'baseUrl': baseUrl,
        if (apiKey.isNotEmpty) 'apiKey': apiKey,
        if (model.isNotEmpty) 'model': model,
      };
    }
    final afterMap = Map<String, Object?>.from(beforeMap)
      ..removeWhere((k, _) => remove.contains(k))
      ..addAll(updates);
    final nextContent = JsoncEditor.patchTopLevel(
      existing,
      updates,
      removeKeys: remove,
    );
    const encoder = JsonEncoder.withIndent('  ');
    final preview = AiClientFilePreview(
      filePath: cfgFile.path,
      existed: existing != null,
      changed: existing != nextContent,
      beforeRedacted: existing == null
          ? ''
          : '${encoder.convert(_redactJsonValue(beforeMap))}\n',
      afterRedacted: '${encoder.convert(_redactJsonValue(afterMap))}\n',
    );
    return AiClientApplyPlan._(
      [
        _PlannedWrite(
          file: cfgFile,
          existingContent: existing,
          nextContent: nextContent,
          baseFingerprint: existing == null ? null : _sha256(existing),
          preview: preview,
        ),
      ],
      client: client,
      mode: mode,
      targetBaseUrl: baseUrl,
      targetModel: model,
      preservesOfficialOAuth: false,
      conflicts: conflicts,
      blockingIssue: null,
      files: [preview],
    );
  }

  static Map<String, String> _parseDotEnv(String raw) {
    final result = <String, String>{};
    for (final line in _stripBom(raw).split(RegExp(r'\r?\n'))) {
      final trimmed = line.trim();
      if (trimmed.isEmpty || trimmed.startsWith('#')) continue;
      final eq = trimmed.indexOf('=');
      if (eq <= 0) continue;
      final key = trimmed.substring(0, eq).trim();
      var value = trimmed.substring(eq + 1).trim();
      if ((value.startsWith('"') && value.endsWith('"')) ||
          (value.startsWith("'") && value.endsWith("'"))) {
        if (value.length >= 2) value = value.substring(1, value.length - 1);
      }
      result[key] = value;
    }
    return result;
  }

  static String _updateDotEnv(String raw, Map<String, String?> updates) {
    final newline = raw.contains('\r\n') ? '\r\n' : '\n';
    final remaining = Map<String, String?>.from(updates);
    final lines = <String>[];
    if (raw.isNotEmpty) {
      for (final line in _stripBom(raw).split(RegExp(r'\r?\n'))) {
        final trimmed = line.trim();
        final eq = trimmed.indexOf('=');
        if (trimmed.isNotEmpty && !trimmed.startsWith('#') && eq > 0) {
          final key = trimmed.substring(0, eq).trim();
          if (remaining.containsKey(key)) {
            final next = remaining.remove(key);
            if (next != null) {
              lines.add('$key=$next');
            }
            continue;
          }
        }
        lines.add(line);
      }
    }
    while (lines.isNotEmpty && lines.last.isEmpty) {
      lines.removeLast();
    }
    for (final entry in remaining.entries) {
      if (entry.value != null) {
        lines.add('${entry.key}=${entry.value}');
      }
    }
    if (lines.isEmpty) return '';
    return '${lines.join(newline)}$newline';
  }

  static String _redactDotEnv(String raw) {
    final lines = <String>[];
    for (final line in _stripBom(raw).split(RegExp(r'\r?\n'))) {
      final trimmed = line.trim();
      final eq = trimmed.indexOf('=');
      if (trimmed.isNotEmpty && !trimmed.startsWith('#') && eq > 0) {
        final key = trimmed.substring(0, eq).trim();
        final value = trimmed.substring(eq + 1).trim();
        if (_isSensitiveKey(key)) {
          lines.add('$key=${_maskSecret(value)}');
          continue;
        }
      }
      lines.add(_redactInlineSecrets(line));
    }
    return lines.join('\n');
  }

  static File _origBackupFile(File target) =>
      File('${target.path}.ackwrap.client.orig');

  static File _absentBackupFile(File target) =>
      File('${target.path}.ackwrap.client.absent');

  static File _metaFile(File target) =>
      File('${target.path}.ackwrap.client.meta');

  static bool _hasManagedBackup(File target) =>
      _origBackupFile(target).existsSync() ||
      _absentBackupFile(target).existsSync();

  static bool _hasLegacyBackup(File target) =>
      File('${target.path}.ackwrap.baseline.bak').existsSync() ||
      File('${target.path}.ackwrap.baseline.absent').existsSync();

  static String? _readMetaMode(File target) {
    final raw = _readRegularOrNull(_metaFile(target));
    if (raw == null) return null;
    try {
      final decoded = jsonDecode(raw);
      return decoded is Map && decoded['mode'] is String
          ? decoded['mode'] as String
          : null;
    } catch (_) {
      return null;
    }
  }

  static String? _readOriginalHash(File target) {
    final absent = _absentBackupFile(target);
    if (absent.existsSync()) return null;
    final orig = _readRegularOrNull(_origBackupFile(target));
    return orig == null ? null : _sha256(orig);
  }

  static bool _hasClaudeOAuth(File oauthFile) {
    final raw = _readRegularOrNull(oauthFile);
    if (raw == null) return false;
    try {
      final decoded = jsonDecode(_stripBom(raw));
      if (decoded is! Map) return false;
      return decoded['oauthAccount'] != null ||
          decoded['claudeAiOauth'] != null;
    } catch (_) {
      return false;
    }
  }

  static String _validateAndNormalizeBaseUrl(
    String raw, {
    required AiCliClient client,
  }) {
    final trimmed = raw.trim().replaceAll(RegExp(r'/+$'), '');
    if (trimmed.isEmpty) {
      return switch (client) {
        AiCliClient.codex ||
        AiCliClient.openCode ||
        AiCliClient.cursorCli ||
        AiCliClient.copilotCli => 'https://api.openai.com/v1',
        AiCliClient.claudeCode ||
        AiCliClient.claudeDesktop => 'https://api.anthropic.com',
        AiCliClient.antigravity => 'https://generativelanguage.googleapis.com',
      };
    }
    if (trimmed.length > 2048 || _controlChars.hasMatch(trimmed)) {
      throw const FormatException('Base URL contains invalid characters');
    }
    final uri = Uri.tryParse(trimmed);
    if (uri == null ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        (uri.scheme != 'http' && uri.scheme != 'https')) {
      throw const FormatException('Invalid Base URL');
    }
    if (uri.scheme != 'https' && !_isLoopbackHost(uri.host)) {
      throw const FormatException(
        'Plaintext HTTP is only allowed for loopback addresses',
      );
    }
    if (client == AiCliClient.antigravity && trimmed.endsWith('/v1beta')) {
      return trimmed.substring(0, trimmed.length - 7);
    }
    return trimmed;
  }

  static bool _isLoopbackHost(String host) {
    final lower = host.toLowerCase();
    if (lower == 'localhost' || lower == '127.0.0.1' || lower == '::1') {
      return true;
    }
    final addr = InternetAddress.tryParse(host);
    return addr != null && addr.isLoopback;
  }

  static bool _isLoopbackUrl(String raw, {int? port}) {
    if (raw.isEmpty) return false;
    final uri = Uri.tryParse(raw);
    if (uri == null || !_isLoopbackHost(uri.host)) return false;
    if (port == null || port <= 0) return true;
    final effective = uri.hasPort
        ? uri.port
        : (uri.scheme == 'https' ? 443 : 80);
    return effective == port;
  }

  static void _rejectSymlink(File file) {
    final type = FileSystemEntity.typeSync(file.path, followLinks: false);
    if (type == FileSystemEntityType.link) {
      throw AiClientConflictException(
        AiClientConflictCode.symlinkRefused,
        file.path,
      );
    }
  }

  static String? _readRegularOrNull(File file) {
    final type = FileSystemEntity.typeSync(file.path, followLinks: false);
    if (type != FileSystemEntityType.file) return null;
    try {
      return file.readAsStringSync();
    } catch (_) {
      return null;
    }
  }

  static Map<String, Object?> _decodeJsonObjectOrEmpty(String raw) =>
      JsoncEditor.parseObjectOrEmpty(raw);

  static String _stripBom(String raw) =>
      raw.startsWith('\uFEFF') ? raw.substring(1) : raw;

  static String _str(Object? value) => value is String ? value.trim() : '';

  static String _sha256(String content) =>
      sha256.convert(utf8.encode(content)).toString();

  static String _maskSecret(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    if (trimmed.length <= 8) return '****';
    return '${trimmed.substring(0, 4)}****${trimmed.substring(trimmed.length - 4)}';
  }

  static bool _isSensitiveKey(String key) {
    final lower = key.toLowerCase();
    for (final fragment in _sensitiveKeyFragments) {
      if (lower.contains(fragment)) return true;
    }
    return false;
  }

  static String _redactInlineSecrets(String input) => input
      .replaceAllMapped(_urlCredentials, (m) => '${m.group(1)}****@')
      .replaceAllMapped(_bearerToken, (m) => '${m.group(1)}****');

  static Object? _redactJsonValue(
    Object? value, {
    bool forceMask = false,
    bool preserveTopLevelOAuthTokens = false,
  }) {
    if (value is Map) {
      final result = <String, Object?>{};
      for (final entry in value.entries) {
        final key = entry.key.toString();
        final child = entry.value;
        if (preserveTopLevelOAuthTokens && key == 'tokens' && child != null) {
          result[key] = '<preserved-oauth-tokens>';
          continue;
        }
        final sensitive = forceMask || _isSensitiveKey(key);
        if (sensitive) {
          if (child is String) {
            result[key] = _maskSecret(child);
          } else if (child is Map || child is List) {
            result[key] = _redactJsonValue(child, forceMask: true);
          } else {
            result[key] = child;
          }
        } else {
          result[key] = _redactJsonValue(child);
        }
      }
      return result;
    }
    if (value is List) {
      return [
        for (final item in value) _redactJsonValue(item, forceMask: forceMask),
      ];
    }
    if (value is String) {
      return forceMask ? _maskSecret(value) : _redactInlineSecrets(value);
    }
    return value;
  }

  static Map<String, Object?> _redactCodexAuth(Map<String, Object?> map) =>
      _redactJsonValue(map, preserveTopLevelOAuthTokens: true)
          as Map<String, Object?>;

  static String _redactToml(CodexToml doc) =>
      TomlDocument.fromMap(_redactJsonValue(doc.values) as Map).toString();

  void _commitAtomically(List<_FileMutation> mutations) {
    final applied = <_FileMutation>[];
    try {
      for (final m in mutations) {
        if (m.after == null) {
          if (m.file.existsSync()) {
            m.file.deleteSync();
          }
        } else {
          m.file.parent.createSync(recursive: true);
          _writeRestrictedAtomicSync(m.file, m.after!);
        }
        applied.add(m);
      }
    } catch (_) {
      for (final m in applied.reversed) {
        try {
          if (m.before == null) {
            if (m.file.existsSync()) m.file.deleteSync();
          } else {
            m.file.parent.createSync(recursive: true);
            _writeRestrictedAtomicSync(m.file, m.before!);
          }
        } catch (_) {}
      }
      rethrow;
    }
  }

  static File _uniqueSibling(File target, String suffix) => File(
    '${target.path}.ackwrap.$pid.${DateTime.now().microsecondsSinceEpoch}.${_tempSeq++}.$suffix',
  );

  void _writeRestrictedAtomicSync(File target, String content) {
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

  void _restrictPermissionsSync(File file) {
    if (restrictPermissions != null) return restrictPermissions!(file);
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

class _FileMutation {
  const _FileMutation({
    required this.file,
    required this.before,
    required this.after,
  });

  final File file;
  final String? before;
  final String? after;
}
